import CoreGraphics

/// One key of a solved bottom row: the drawn face and the touch target, in key-grid coordinates.
struct BottomRowFrame: Equatable {
    var key: BottomRowKey
    var visualFrame: CGRect
    var hitFrame: CGRect
    /// Split layout: the right-hand half of the space bar.
    var isRightHalf = false
}

/// Turns a `BottomRowLayout` into key frames. Pure (no views, no settings), so the keyboard's grid and the
/// app's Bottom Row preview place keys identically.
///
/// Standard layout: a key starting `u` units in and `w` units wide has its face at
/// `sideMargin + u·pitch` and is `w·pitch − gap` wide, so a full row (10 units) spans exactly the letter rows.
/// Hit frames are the faces grown into the gutters (neighbours meet: no dead zones), the first key's
/// reaches the view's left edge, the last key's its right edge, and every key's reaches `bottomHit`.
enum BottomRowSolver {
    static func standard(_ layout: BottomRowLayout, metrics m: KeyboardLayoutMetrics, width: CGFloat,
                         y: CGFloat, bottomHit: CGFloat) -> [BottomRowFrame] {
        var frames: [BottomRowFrame] = []
        frames.reserveCapacity(layout.keys.count)
        var u: CGFloat = 0
        let top = y - m.rowGapToKeyBelow
        for (i, slot) in layout.keys.enumerated() {
            let units = CGFloat(slot.units)
            let visual = CGRect(x: m.sideMargin + u * m.keyPitch, y: y,
                                width: max(1, units * m.keyPitch - m.keyGap), height: m.keyHeight)
            let minX = i == 0 ? 0 : visual.minX - m.keyGapToKeyRight
            let maxX = i == layout.keys.count - 1 ? width : visual.maxX + m.keyGapToKeyLeft
            frames.append(BottomRowFrame(
                key: slot.kind, visualFrame: visual,
                hitFrame: CGRect(x: minX, y: top, width: max(0, maxX - minX), height: max(0, bottomHit - top))
            ))
            u += units
        }
        return frames
    }

    // MARK: Editing gestures (the app's Bottom Row preview)

    /// Keyboard points under an on-screen point of a preview drawn `scale` times its real size.
    static func keyboardX(previewX: CGFloat, scale: CGFloat) -> CGFloat {
        previewX / max(scale, 0.01)
    }

    /// The slot a dragged key takes when the finger lifts at `x` (keyboard points): after every other key whose
    /// centre it passed, measured on `frames`, the row as it was when the drag began (so the target never flickers
    /// as keys move under the finger). Past either end it goes first or last.
    static func dropIndex(moving kind: BottomRowKey, atX x: CGFloat, frames: [BottomRowFrame]) -> Int {
        var seen = Set<BottomRowKey>()
        // One centre per key (the split space bar has two halves; its left half counts).
        let others = frames.filter { $0.key != kind && seen.insert($0.key).inserted }
        return others.filter { $0.visualFrame.midX < x }.count
    }

    /// `base` with `kind` moved to the slot under a lift at `x` (keyboard points).
    static func reordered(_ base: BottomRowLayout, moving kind: BottomRowKey, dropX x: CGFloat,
                          frames: [BottomRowFrame]) -> BottomRowLayout {
        guard let from = base.kinds.firstIndex(of: kind) else { return base }
        var next = base
        next.move(from: from, to: dropIndex(moving: kind, atX: x, frames: frames))
        return next
    }

    /// `base` with the edge between key `index` and key `index + 1` dragged `previewDistance` on-screen points in a
    /// preview drawn `scale` times real size: converted to keyboard units of `pitch` and snapped to 0.5 units.
    static func resized(_ base: BottomRowLayout, edgeAfter index: Int, previewDistance: CGFloat, scale: CGFloat,
                        pitch: CGFloat) -> BottomRowLayout {
        var next = base
        let units = keyboardX(previewX: previewDistance, scale: scale) / max(1, pitch)
        next.moveEdge(after: index, by: Double(units))
        return next
    }

    /// Unfolded split keyboard: the user's order, Apple's split widths (return as wide as Apple's, 123 too
    /// unless two more keys sit left of the space bar, every other key as wide as its globe / mic). Keys before the
    /// space bar form the left cluster, keys after it the right one; the space bar becomes two halves filling the clusters' inner ends.
    static func split(_ layout: BottomRowLayout, metrics m: KeyboardLayoutMetrics, width: CGFloat,
                      y: CGFloat, bottomHit: CGFloat) -> [BottomRowFrame] {
        let kinds = layout.kinds
        let spaceIndex = kinds.firstIndex(of: .space) ?? kinds.count
        let left = Array(kinds[..<spaceIndex])
        let right = spaceIndex < kinds.count ? Array(kinds[(spaceIndex + 1)...]) : []
        let gap = m.keyGap
        let top = y - m.rowGapToKeyBelow
        let leftEdge = m.sideMargin
        let rightEdge = width - m.sideMargin
        func keyWidth(_ kind: BottomRowKey) -> CGFloat {
            if kind == .pageToggle, left.count > 2 { return m.splitUtilityKeyWidth }
            return kind == .pageToggle || kind == .returnKey ? m.splitPageKeyWidth : m.splitUtilityKeyWidth
        }
        func frame(_ kind: BottomRowKey, x: CGFloat, w: CGFloat, rightHalf: Bool = false) -> BottomRowFrame {
            let visual = CGRect(x: x, y: y, width: w, height: m.keyHeight)
            return BottomRowFrame(key: kind, visualFrame: visual,
                                  hitFrame: CGRect(x: visual.minX - m.keyGapToKeyRight, y: top, width: w + gap, height: max(0, bottomHit - top)),
                                  isRightHalf: rightHalf)
        }

        var frames: [BottomRowFrame] = []
        var lx = leftEdge
        for kind in left {
            let w = keyWidth(kind)
            frames.append(frame(kind, x: lx, w: w))
            lx += w + gap
        }
        var rightFrames: [BottomRowFrame] = []
        var rx = rightEdge
        for kind in right.reversed() {
            let w = keyWidth(kind)
            rightFrames.insert(frame(kind, x: rx - w, w: w), at: 0)
            rx -= w + gap
        }
        // Each half ends where the top row does (under T and Y). When the user put many keys on that side it goes on into
        // the centre channel, so that it never gets too narrow to hit. Its touch area reaches on under G and V.
        var leftSpaceMaxX = max(lx + m.splitSpaceMinWidth, m.splitLeftRow1MaxX)
        let rightSpaceMaxX = right.isEmpty ? rightEdge : rx
        var rightSpaceMinX = min(m.splitRightRow1MinX, rightSpaceMaxX - m.splitSpaceMinWidth)
        if leftSpaceMaxX + gap > rightSpaceMinX {
            // They meet: in between, but where both keep that width (seven keys always leave room for it).
            leftSpaceMaxX = min(max((leftSpaceMaxX + rightSpaceMinX - gap) / 2, lx + m.splitSpaceMinWidth),
                                rightSpaceMaxX - gap - m.splitSpaceMinWidth)
            rightSpaceMinX = leftSpaceMaxX + gap
        }
        var leftSpace = frame(.space, x: lx, w: leftSpaceMaxX - lx)
        let leftReach = max(leftSpaceMaxX, min(m.splitLeftRow2MaxX, rightSpaceMinX - gap)) // never onto the other half
        leftSpace.hitFrame.size.width = leftReach + m.keyGapToKeyLeft - leftSpace.hitFrame.minX
        frames.append(leftSpace)
        var rightSpace = frame(.space, x: rightSpaceMinX, w: rightSpaceMaxX - rightSpaceMinX, rightHalf: true)
        let reach = rightSpaceMinX - min(rightSpaceMinX, max(m.splitRightRow2MinX, leftSpaceMaxX + gap))
        rightSpace.hitFrame.origin.x -= reach
        rightSpace.hitFrame.size.width += reach
        frames.append(rightSpace)
        frames += rightFrames

        // Outer keys reach the view edges.
        if let first = frames.indices.first {
            let hit = frames[first].hitFrame
            frames[first].hitFrame = CGRect(x: 0, y: hit.minY, width: hit.maxX, height: hit.height)
        }
        if let last = frames.indices.last {
            let hit = frames[last].hitFrame
            frames[last].hitFrame = CGRect(x: hit.minX, y: hit.minY, width: width - hit.minX, height: hit.height)
        }
        return frames
    }
}
