import CoreGraphics
import Foundation

/// Turns a swipe over a split keyboard (the unfolded iPhone Duo's) into the same swipe over a one-piece one, for
/// `SwipeDecoder`: the two halves are pushed together, and a letter drawn on both (English's G and V) is one key again.
///
/// Everything is read off the key centres, so it holds for every layout (QWERTY, AZERTY, QWERTZ, Spanish):
/// - A row's halves are found at its one wide step between neighbouring keys. No such step in every row: the keyboard is
///   in one piece, and the path, times and centres come back untouched.
/// - The left half stays where it is. The right half slides left as one piece, by as much as it can: until the two
///   copies of a letter lie on the same spot or, in a row without copies, the inner keys are one key pitch apart.
/// - In the gap, x runs evenly between the two inner keys of the row (rows blend into each other down the keyboard),
///   and time shrinks with the distance, so that crossing the gap doesn't look like a pause on the inner keys.
/// - A slanted stroke across the gap would get steeper there (only its width shrinks), which reads as two corners. So
///   each straight stroke across the gap is kept straight: its height follows its new width (`straighten`).
struct SwipePlane {
    /// A row's inner keys: the last centre of the left half and the first of the right, in view points.
    private struct Seam {
        var y: CGFloat
        var left: CGFloat
        var right: CGFloat
    }

    /// Top to bottom.
    private let seams: [Seam]
    /// How far left the right half slides.
    private let shift: CGFloat
    /// Letter key pitch (points).
    private let pitch: CGFloat

    /// Nil when the keys are in one piece.
    init?(positions: [Character: [CGPoint]]) {
        let rows = Self.rows(of: positions)
        guard rows.count >= 2, rows.allSatisfy({ $0.count >= 2 }) else { return nil }
        guard let pitch = Self.pitch(across: rows) else { return nil }

        var seams: [Seam] = []
        var shift = CGFloat.infinity
        for row in rows {
            let pairs = zip(row, row.dropFirst())
            guard let inner = pairs.max(by: { $0.1.point.x - $0.0.point.x < $1.1.point.x - $1.0.point.x }) else { return nil }
            let step = inner.1.point.x - inner.0.point.x
            guard step > 1.5 * pitch else { return nil }
            seams.append(Seam(y: inner.0.point.y, left: inner.0.point.x, right: inner.1.point.x))
            shift = min(shift, inner.0.letter == inner.1.letter ? step : step - pitch)
        }
        self.seams = seams
        self.shift = shift
        self.pitch = pitch
    }

    private typealias Key = (letter: Character, point: CGPoint)

    /// The keys row by row, top to bottom and left to right.
    private static func rows(of positions: [Character: [CGPoint]]) -> [[Key]] {
        var keys: [Key] = []
        for (letter, points) in positions { for point in points { keys.append((letter, point)) } }
        keys.sort { $0.point.y != $1.point.y ? $0.point.y < $1.point.y : $0.point.x < $1.point.x }
        var rows: [[Key]] = []
        for key in keys {
            if let y = rows.last?.first?.point.y, key.point.y - y < 4 {
                rows[rows.count - 1].append(key)
            } else {
                rows.append([key])
            }
        }
        for i in rows.indices { rows[i].sort { $0.point.x < $1.point.x } }
        return rows
    }

    /// The usual step from a key to its neighbour in the same row.
    private static func pitch(across rows: [[Key]]) -> CGFloat? {
        let steps = rows.flatMap { row in zip(row, row.dropFirst()).map { $1.point.x - $0.point.x } }.sorted()
        guard !steps.isEmpty, steps[steps.count / 2] > 0 else { return nil }
        return steps[steps.count / 2]
    }

    /// Key pitch across and row pitch down, read off the centres themselves, so that it holds wherever a layout puts its
    /// letters (AZERTY has q under a). Nil without a row of neighbours or with a single row.
    static func pitches(of centers: [Character: CGPoint]) -> CGSize? {
        let rows = rows(of: centers.filter { $0.key.isASCII }.mapValues { [$0] })
        guard let across = pitch(across: rows), let top = rows.first?.first, let bottom = rows.last?.first, rows.count >= 2 else { return nil }
        return CGSize(width: across, height: (bottom.point.y - top.point.y) / CGFloat(rows.count - 1))
    }

    /// Where a point of the split keyboard lies on the one-piece one.
    func flatten(_ p: CGPoint) -> CGPoint {
        let seam = self.seam(at: p.y)
        if p.x <= seam.left { return p }
        if p.x >= seam.right { return CGPoint(x: p.x - shift, y: p.y) }
        let share = (p.x - seam.left) / (seam.right - seam.left)
        return CGPoint(x: seam.left + share * (seam.right - shift - seam.left), y: p.y)
    }

    /// The inner keys at a height: a row's own on its centre line, blended between rows.
    private func seam(at y: CGFloat) -> Seam {
        guard let below = seams.firstIndex(where: { $0.y >= y }) else { return seams[seams.count - 1] }
        guard below > 0 else { return seams[0] }
        let a = seams[below - 1], b = seams[below]
        let t = (y - a.y) / (b.y - a.y)
        return Seam(y: y, left: a.left + (b.left - a.left) * t, right: a.right + (b.right - a.right) * t)
    }

    /// A whole path. Points outside straight strokes across the gap are `flatten(_:)` of each.
    func flatten(path: [CGPoint]) -> [CGPoint] {
        var flat = path.map { flatten($0) }
        // -1 over the left half, 1 over the right, 0 in the gap.
        let sides = path.map { p -> Int in
            let seam = self.seam(at: p.y)
            return p.x <= seam.left ? -1 : (p.x >= seam.right ? 1 : 0)
        }
        var from: Int?
        var done = 0
        for i in sides.indices where sides[i] != 0 {
            if let a = from, sides[a] != sides[i] {
                done = straighten(&flat, path: path, from: a, to: i, notBefore: done)
            }
            from = i
        }
        return flat
    }

    /// The finger crosses the gap between points `a` and `b`. Keeps the straight stroke they are part of (from one
    /// corner of the path to the next) straight. Returns the stroke's last point.
    private func straighten(_ flat: inout [CGPoint], path: [CGPoint], from a: Int, to b: Int, notBefore: Int) -> Int {
        let dx = path[b].x - path[a].x, dy = path[b].y - path[a].y
        let length = hypot(dx, dy)
        guard length > 0 else { return b }
        /// On the line through `a` and `b`, give or take a third of a key.
        func isOnStroke(_ p: CGPoint) -> Bool {
            abs((p.x - path[a].x) * dy - (p.y - path[a].y) * dx) / length <= 0.35 * pitch
        }
        func isForward(_ p: CGPoint, _ q: CGPoint) -> Bool { (q.x - p.x) * dx + (q.y - p.y) * dy >= 0 }
        var first = a, last = b
        while first > notBefore, isOnStroke(path[first - 1]), isForward(path[first - 1], path[first]) { first -= 1 }
        while last < path.count - 1, isOnStroke(path[last + 1]), isForward(path[last], path[last + 1]) { last += 1 }
        let start = path[first], end = path[last]
        let flatStart = flat[first].x, flatWidth = flat[last].x - flatStart
        // Nearly straight down once flattened: there is no width for the height to follow.
        guard abs(flatWidth) > 0.25 * pitch, abs(end.x - start.x) > 0 else { return last }
        for i in first...last {
            let before = min(1, max(0, (path[i].x - start.x) / (end.x - start.x)))
            let after = min(1, max(0, (flat[i].x - flatStart) / flatWidth))
            flat[i].y += (end.y - start.y) * (after - before)
        }
        return last
    }

    /// A swipe as `SwipeDecoder.decode` takes it.
    struct Swipe {
        var path: [CGPoint]
        var times: [TimeInterval]?
        var centers: [Character: CGPoint]
    }

    /// `positions` holds every centre of each letter key (`NativeKeyboardGridView.letterKeyPositions`).
    static func flatten(path: [CGPoint], times: [TimeInterval]?, positions: [Character: [CGPoint]]) -> Swipe {
        guard let plane = SwipePlane(positions: positions) else {
            return Swipe(path: path, times: times, centers: positions.compactMapValues(\.last))
        }
        let flat = plane.flatten(path: path)
        var flatTimes = times
        if let times, times.count == path.count, var now = times.first {
            var out = [now]
            out.reserveCapacity(times.count)
            for i in 1..<max(1, path.count) {
                let walked = hypot(path[i].x - path[i - 1].x, path[i].y - path[i - 1].y)
                let kept = hypot(flat[i].x - flat[i - 1].x, flat[i].y - flat[i - 1].y)
                now += (times[i] - times[i - 1]) * (walked > 0 ? Double(min(1, kept / walked)) : 1)
                out.append(now)
            }
            flatTimes = out
        }
        // Both copies of a letter land on the same spot; the left one is where it already was.
        return Swipe(path: flat, times: flatTimes, centers: positions.compactMapValues { $0.first.map { plane.flatten($0) } })
    }
}
