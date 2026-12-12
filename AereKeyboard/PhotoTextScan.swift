import UIKit
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import VisionKit
import CoreImage

// ••• › Scan Text (docs/research/capabilities/00-master-list.md A9, report 02 §2.3): the photo picker (out of process,
// no Photos permission) and VisionKit's ImageAnalyzer (out of process: +1.4 MB in the keyboard, where in-process
// Vision OCR cost +142 MB). The photo is shrunk with ImageIO before the analyzer sees it, so a 48 MP photo is never
// decoded at full size in the keyboard.

/// The lines found in a photo.
struct ScannedText: Equatable {
    var lines: [String]
    /// QR / barcode contents (links, Wi-Fi codes...), listed first.
    var codes: [String] = []

    var all: [String] { codes + lines }

    /// The analyzer's transcript, one entry per non-empty line.
    static func lines(fromTranscript transcript: String) -> [String] {
        transcript.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// What "Insert" types: the chosen lines in their order, joined with spaces (never a return, which would send
    /// in a chat field).
    static func insertion(_ lines: [String]) -> String {
        lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

enum PhotoTextScanError: Error, Equatable {
    case unsupported
    case unreadable
    case nothingFound
}

/// Presents the photo picker from the keyboard, then reads the picked photo.
@MainActor
final class PhotoTextScanner: NSObject, PHPickerViewControllerDelegate {
    /// The picker needs a taller keyboard (report 02: it presented at 402×420 inside a keyboard).
    nonisolated static let pickerHeight: CGFloat = 430
    /// Long side the photo is shrunk to before analysis (screenshots stay sharp; ~12 MB of pixels at most).
    nonisolated static let maxPixelSize: CGFloat = 2400

    /// Called when the picker is about to show (true) and after it went away (false), to raise / restore the height.
    var onPickerVisible: ((Bool) -> Void)?
    /// The result: the lines, or why there are none. Nil: the user cancelled.
    var onResult: ((Result<ScannedText, PhotoTextScanError>?) -> Void)?
    /// Starts once a photo is picked (the panel shows "Reading the photo…").
    var onReading: (() -> Void)?

    private weak var picker: PHPickerViewController?

    static var isSupported: Bool { ImageAnalyzer.isSupported }

    func present(from controller: UIViewController) {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        // Over, not full screen: the keyboard's own view must not "disappear" (that tears the keyboard down).
        picker.modalPresentationStyle = .overFullScreen
        self.picker = picker
        onPickerVisible?(true)
        // One run-loop turn for the taller keyboard to land before the picker sizes itself to it.
        DispatchQueue.main.async {
            controller.present(picker, animated: true)
        }
    }

    func dismissPicker() {
        guard let picker else { return }
        picker.dismiss(animated: false)
        self.picker = nil
        onPickerVisible?(false)
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        MainActor.assumeIsolated {
            picker.dismiss(animated: true)
            self.picker = nil
            onPickerVisible?(false)
            guard let provider = results.first?.itemProvider else {
                onResult?(nil)
                return
            }
            onReading?()
            read(provider)
        }
    }

    private func read(_ provider: NSItemProvider) {
        let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true } ?? UTType.image.identifier
        provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, _ in
            // The file is deleted when this returns: shrink it now (off the main thread).
            let image = url.flatMap { Self.downsampledImage(at: $0, maxPixelSize: Self.maxPixelSize) }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let image else {
                    self.onResult?(.failure(.unreadable))
                    return
                }
                let result = await Self.analyze(image)
                self.onResult?(result)
            }
        }
    }

    /// The photo at `url`, shrunk so its long side is at most `maxPixelSize`, upright. ImageIO decodes straight to
    /// the small size (the full photo is never in memory).
    nonisolated static func downsampledImage(at url: URL, maxPixelSize: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Text lines (VisionKit ImageAnalyzer, out of process) and QR codes (Core Image's detector, only when the
    /// analyzer saw a code).
    static func analyze(_ image: CGImage) async -> Result<ScannedText, PhotoTextScanError> {
        guard ImageAnalyzer.isSupported else { return .failure(.unsupported) }
        let before = PhotoScanMemory.footprintMB()
        do {
            let analyzer = ImageAnalyzer()
            let analysis = try await analyzer.analyze(image, orientation: .up,
                                                      configuration: ImageAnalyzer.Configuration([.text, .machineReadableCode]))
            var scanned = ScannedText(lines: ScannedText.lines(fromTranscript: analysis.transcript))
            if analysis.hasResults(for: .machineReadableCode) {
                scanned.codes = qrCodes(in: image)
                scanned.lines.removeAll { scanned.codes.contains($0) }
            }
            AppGroupConfig.appendLog("KeyboardExt", String(format: "Scan Text: %d lines, %d codes, %dx%d px, footprint %.1f → %.1f MB",
                                                           scanned.lines.count, scanned.codes.count, image.width, image.height,
                                                           before, PhotoScanMemory.footprintMB()))
            return scanned.all.isEmpty ? .failure(.nothingFound) : .success(scanned)
        } catch {
            AppGroupConfig.appendLog("KeyboardExt", "Scan Text failed: \(error.localizedDescription)")
            return .failure(.unreadable)
        }
    }

    private static func qrCodes(in image: CGImage) -> [String] {
        guard let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return [] }
        return detector.features(in: CIImage(cgImage: image)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }
}

enum PhotoScanMemory {
    /// The process's physical footprint (what jetsam counts), in MB.
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
