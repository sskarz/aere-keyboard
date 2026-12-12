import ActivityKit
import Foundation
import UIKit

/// The Lock Screen / Dynamic Island activity of a dictation made outside the keyboard (drawn by AereWidgets'
/// `AereDictationLiveActivity`). One at a time: starting or ending one also ends any a killed process left behind.
/// Each end runs under a background task, so a suspending app can't leave one up; the transcription holds one too,
/// since the microphone (which kept Aere running in the background) is already off by then.
///
/// After Hex's `ios/HEXMobile/LiveActivityCoordinator.swift` (github.com/anomalyco/hex, MIT).
@MainActor
final class OutsideDictationLiveActivity: OutsideDictationActivityPresenting {
    private var currentID: String?
    private var transcribingAssertion: BackgroundAssertion?

    func start(_ state: AereDictationActivityAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            AppGroupConfig.appendLog("Outside", "Live Activities are off for Aere")
            return
        }
        let leftovers = Self.activities().map(\.id)
        let content = ActivityContent(state: state, staleDate: state.startedAt.addingTimeInterval(OutsideDictationController.maxDuration + 30))
        do {
            let activity = try Activity.request(attributes: AereDictationActivityAttributes(sessionID: UUID().uuidString),
                                                content: content, pushType: nil)
            currentID = activity.id
        } catch {
            AppGroupConfig.appendLog("Outside", "Live Activity didn't start: \(error.localizedDescription)")
        }
        if !leftovers.isEmpty { runEnding { await Self.end(ids: leftovers, state: nil, dismissAfter: 0) } }
    }

    func update(_ state: AereDictationActivityAttributes.ContentState) {
        guard let id = currentID else { return }
        if state.stage == .transcribing, transcribingAssertion == nil {
            transcribingAssertion = BackgroundAssertion(name: "Aere transcription")
        }
        let stale = state.stage == .transcribing ? Date().addingTimeInterval(60) : nil
        Task {
            guard let activity = Self.activities().first(where: { $0.id == id }) else { return }
            await activity.update(ActivityContent(state: state, staleDate: stale))
        }
    }

    func end(_ state: AereDictationActivityAttributes.ContentState?, dismissAfter: TimeInterval) {
        let ids = Self.activities().map(\.id)
        currentID = nil
        guard !ids.isEmpty else {
            transcribingAssertion?.end()
            transcribingAssertion = nil
            return
        }
        runEnding { await Self.end(ids: ids, state: state, dismissAfter: dismissAfter) }
    }

    /// At launch: an activity a killed process left behind ends (no dictation is running in a new process).
    static func endLeftovers() {
        let ids = activities().map(\.id)
        guard !ids.isEmpty else { return }
        Task { await end(ids: ids, state: nil, dismissAfter: 0) }
    }

    private func runEnding(_ work: @escaping @Sendable () async -> Void) {
        let assertion = BackgroundAssertion(name: "Aere Live Activity end")
        let transcribing = transcribingAssertion
        transcribingAssertion = nil
        Task { @MainActor in
            await work()
            assertion.end()
            transcribing?.end()
        }
    }

    private nonisolated static func activities() -> [Activity<AereDictationActivityAttributes>] {
        Activity<AereDictationActivityAttributes>.activities
    }

    private nonisolated static func end(ids: [String], state: AereDictationActivityAttributes.ContentState?,
                                        dismissAfter: TimeInterval) async {
        for activity in activities() where ids.contains(activity.id) {
            let content = state.map { ActivityContent(state: $0, staleDate: nil) }
            let policy: ActivityUIDismissalPolicy = dismissAfter > 0 && state != nil
                ? .after(Date().addingTimeInterval(dismissAfter)) : .immediate
            await activity.end(content, dismissalPolicy: policy)
        }
    }
}

/// A UIKit background task, ended once (or by the system at expiry).
@MainActor
private final class BackgroundAssertion {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
