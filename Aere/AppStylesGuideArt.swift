import SwiftUI
import UIKit

// The pictures of the setup (AppStylesGuide.swift), in the Scribble style. Drawn with Core Graphics, not with SwiftUI's
// Canvas: the floating window draws them while Aere is in the background, where iOS doesn't let an app use the GPU. The card
// on the page draws the very same picture, so the window lifts out of it without a jump.

struct AppStylesGuideArt {
    enum Content: Equatable {
        case step(Int, of: [AppStylesGuide.Step], seconds: Double)
        /// The action ran: a red check.
        case on(seconds: Double)
    }

    /// 4:3, like the window.
    static let size = CGSize(width: 320, height: 240)
    /// From here on a picture stands still.
    static let settled: Double = 2.4

    private let cg: CGContext
    private let scheme: ColorScheme

    /// Fills `size` in a context whose origin is at the top left.
    static func draw(_ content: Content, in cg: CGContext, scheme: ColorScheme) {
        UIGraphicsPushContext(cg)
        cg.saveGState()
        let art = AppStylesGuideArt(cg: cg, scheme: scheme)
        art.color(.card).setFill()
        cg.fill(CGRect(origin: .zero, size: size))
        switch content {
        case .step(let index, let steps, let seconds):
            guard steps.indices.contains(index) else { break }
            art.dashes(count: steps.count, current: index)
            art.picture(steps[index].picture, seconds)
            art.caption(steps[index].text)
        case .on(let seconds):
            art.stroke(ScribblePen.checkmark(in: CGRect(x: 115, y: 52, width: 90, height: 90), seed: 7), 8, .accent,
                       art.pen(seconds, 0.1, 0.5))
            art.caption("It's on")
        }
        cg.restoreGState()
        UIGraphicsPopContext()
    }

    // MARK: Around the picture

    private func dashes(count: Int, current: Int) {
        let width: CGFloat = 26, gap: CGFloat = 8
        var x = Self.size.width / 2 - (CGFloat(count) * width + CGFloat(count - 1) * gap) / 2
        for index in 0..<count {
            stroke(line(CGPoint(x: x, y: 16), CGPoint(x: x + width, y: 16), seed: 11 + index), index == current ? 3.4 : 2.2,
                   index == current ? .accent : index < current ? .ink : .inkFaint)
            x += width + gap
        }
    }

    /// One or two lines, smaller when that isn't enough.
    private func caption(_ text: String) {
        let box = CGRect(x: 16, y: 186, width: Self.size.width - 32, height: 46)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        for size in [18, 16, 14] as [CGFloat] {
            let line = NSAttributedString(string: text, attributes: [.font: Self.titleFont(size), .foregroundColor: color(.ink),
                                                                     .paragraphStyle: style])
            let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
            let height = line.boundingRect(with: CGSize(width: box.width, height: 200), options: options, context: nil).height
            guard height <= box.height || size == 14 else { continue }
            line.draw(with: CGRect(x: box.minX, y: box.midY - height / 2, width: box.width, height: height), options: options,
                      context: nil)
            return
        }
    }

    // MARK: The pictures (between y 30 and 180)

    private func picture(_ picture: AppStylesGuide.Picture, _ t: Double) {
        switch picture {
        case .button(let label): button(label, t)
        case .openAndSwitch(let label): openAndSwitch(label, t)
        case .plus(let page, let choose): plus(page, choose, t)
        case .choose(let rows, let tap): choose(rows, tap, t)
        case .apps: apps(t)
        case .when(let state, let ringsLast): when(state, ringsLast: ringsLast, t)
        case .ticks(let rows): ticks(rows, t)
        case .actions(let actions, let field): self.actions(actions, field: field, t)
        }
    }

    private func button(_ label: String, _ t: Double) {
        paper(CGRect(x: 64, y: 32, width: 192, height: 144), seed: 21, t)
        tile(CGRect(x: 82, y: 48, width: 34, height: 34), seed: 22, filled: true)
        writing(from: 130, to: 226, y: 58, seed: 23)
        writing(from: 130, to: 196, y: 76, seed: 24, .inkFaint)
        writing(from: 84, to: 232, y: 102, seed: 25, .inkFaint)
        let pill = CGRect(x: 84, y: 124, width: 152, height: 34)
        fill(ScribblePen.roughRoundedRect(pill, radius: 12, seed: 26, outline: false), .ink)
        text(label, at: CGPoint(x: pill.midX, y: pill.midY), 15, .paper, .center)
        loop(pill.insetBy(dx: -14, dy: -9), seed: 27, pen(t, 0.7, 0.6))
    }

    private func openAndSwitch(_ label: String, _ t: Double) {
        paper(CGRect(x: 48, y: 36, width: 224, height: 132), seed: 31, t)
        tile(CGRect(x: 64, y: 51, width: 30, height: 30), seed: 32, filled: true)
        writing(from: 108, to: 196, y: 66, seed: 33)
        let chevron = CGRect(x: 240, y: 59, width: 7, height: 14)
        stroke(ScribbleChevronShape(seed: 3).path(in: chevron), 2.4, .ink)
        loop(chevron.insetBy(dx: -13, dy: -10), seed: 34, pen(t, 0.4, 0.45))
        stroke(line(CGPoint(x: 64, y: 98), CGPoint(x: 256, y: 98), seed: 35), 1.1, .inkFaint)
        let appear = segment(t, 1.0, 0.3)
        text(label, at: CGPoint(x: 66, y: 133), 16, .ink, .leading, opacity: appear)
        toggle(CGRect(x: 204, y: 121, width: 46, height: 25), on: segment(t, 1.6, 0.35), opacity: appear, seed: 36)
    }

    private func plus(_ page: String, _ choose: String?, _ t: Double) {
        paper(CGRect(x: 48, y: 32, width: 224, height: 144), seed: 41, t)
        text(page, at: CGPoint(x: 66, y: 56), 18, .ink, .leading, font: Self.titleFont(18))
        let middle = choose == nil ? CGPoint(x: 160, y: 152) : CGPoint(x: 244, y: 56)
        stroke(line(CGPoint(x: middle.x - 8, y: middle.y), CGPoint(x: middle.x + 8, y: middle.y), seed: 42), 2.6, .ink)
        stroke(line(CGPoint(x: middle.x, y: middle.y - 8), CGPoint(x: middle.x, y: middle.y + 8), seed: 43), 2.6, .ink)
        loop(CGRect(x: middle.x - 19, y: middle.y - 18, width: 38, height: 36), seed: 44, pen(t, 0.4, 0.45))
        guard let choose else {
            for index in 0..<2 {
                let x: CGFloat = index == 0 ? 66 : 166, y: CGFloat = 84
                stroke(ScribblePen.roughRoundedRect(CGRect(x: x, y: y, width: 88, height: 34), radius: 9, seed: 45 + index,
                                                    outline: true), 1.5, .inkFaint)
                writing(from: x + 12, to: x + 58, y: y + 17, seed: 50 + index, .inkFaint)
            }
            return
        }
        writing(from: 70, to: 168, y: 92, seed: 45, .inkFaint)
        let appear = segment(t, 1.0, 0.3)
        tile(CGRect(x: 68, y: 113, width: 28, height: 28), seed: 46, opacity: appear)
        text(choose, at: CGPoint(x: 108, y: 127), 17, .ink, .leading, opacity: appear)
        loop(CGRect(x: 56, y: 106, width: 112, height: 42), seed: 47, pen(t, 1.5, 0.5))
        writing(from: 70, to: 150, y: 161, seed: 48, .inkFaint)
    }

    private func choose(_ rows: [String], _ tap: Int, _ t: Double) {
        paper(CGRect(x: 64, y: 32, width: 192, height: 144), seed: 61, t)
        let height = 136 / CGFloat(max(1, rows.count))
        for (index, row) in rows.enumerated() {
            let y = 36 + height * (CGFloat(index) + 0.5)
            let start = 0.35 + 0.55 * Double(index)
            text(row, at: CGPoint(x: 90, y: y), 17, .ink, .leading, opacity: segment(t, start, 0.3))
            if index < rows.count - 1 {
                stroke(line(CGPoint(x: 80, y: y + height / 2), CGPoint(x: 240, y: y + height / 2), seed: 62 + index), 1.1, .inkFaint)
            }
            if index == tap {
                let width = Self.width(of: row, Self.labelFont(17))
                loop(CGRect(x: 76, y: y - 18, width: width + 30, height: 36), seed: 66, pen(t, start + 0.35, 0.45))
            }
        }
    }

    /// Eight apps; the first is Aere.
    private func apps(_ t: Double) {
        paper(CGRect(x: 48, y: 32, width: 224, height: 144), seed: 71, t)
        let picked: [Int: Double] = [0: 0.5, 2: 0.95, 5: 1.4]
        for index in 0..<8 {
            let box = CGRect(x: 70 + CGFloat(index % 4) * 49, y: 54 + CGFloat(index / 4) * 50, width: 33, height: 33)
            tile(box, seed: 80 + index)
            if index == 0 { text("a", at: CGPoint(x: box.midX, y: box.midY - 1), 21, .ink, .center, font: Self.titleFont(21)) }
            if let start = picked[index] {
                let check = CGRect(x: box.maxX - 13, y: box.maxY - 17, width: 20, height: 20)
                stroke(ScribblePen.checkmark(in: check, seed: 90 + index), 3.4, .accent, pen(t, start, 0.3))
            }
        }
    }

    private func when(_ state: String, ringsLast: Bool, _ t: Double) {
        paper(CGRect(x: 48, y: 44, width: 224, height: 118), seed: 131, t)
        text("When", at: CGPoint(x: 64, y: 81), 16, .ink, .leading)
        let app = CGRect(x: 114, y: 67, width: 72, height: 28), plus = CGRect(x: 196, y: 67, width: 28, height: 28)
        for (index, chip) in [app, plus].enumerated() {
            stroke(ScribblePen.roughRoundedRect(chip, radius: 8, seed: 132 + index, wobble: 0.6, outline: true), 1.4, .inkSecondary)
        }
        text(AppBrand.appName, at: CGPoint(x: app.midX, y: app.midY), 15, .ink, .center)
        stroke(line(CGPoint(x: plus.midX - 6, y: plus.midY), CGPoint(x: plus.midX + 6, y: plus.midY), seed: 134), 2.4, .ink)
        stroke(line(CGPoint(x: plus.midX, y: plus.midY - 6), CGPoint(x: plus.midX, y: plus.midY + 6), seed: 135), 2.4, .ink)
        text("is", at: CGPoint(x: 236, y: 81), 16, .ink, .leading)
        let last = CGRect(x: 64, y: 113, width: Self.width(of: state, Self.labelFont(15)) + 20, height: 28)
        stroke(ScribblePen.roughRoundedRect(last, radius: 8, seed: 136, wobble: 0.6, outline: true), 1.4, .inkSecondary)
        text(state, at: CGPoint(x: last.midX, y: last.midY), 15, .ink, .center)
        loop(plus.insetBy(dx: -9, dy: -8), seed: 137, pen(t, 0.6, 0.45))
        if ringsLast { loop(last.insetBy(dx: -10, dy: -7), seed: 138, pen(t, 1.4, 0.5)) }
    }

    private func ticks(_ rows: [String], _ t: Double) {
        paper(CGRect(x: 58, y: 32, width: 204, height: 144), seed: 101, t)
        let height = 136 / CGFloat(max(1, rows.count))
        for (index, row) in rows.enumerated() {
            let y = 36 + height * (CGFloat(index) + 0.5)
            let box = CGRect(x: 78, y: y - 10, width: 20, height: 20)
            stroke(ScribblePen.roughRoundedRect(box, radius: 4, seed: 102 + index, wobble: 0.6, outline: true), 1.7, .ink)
            stroke(ScribblePen.checkmark(in: box.offsetBy(dx: 3, dy: -4), seed: 106 + index), 3.2, .accent,
                   pen(t, 0.5 + 0.5 * Double(index), 0.3))
            text(row, at: CGPoint(x: 112, y: y), 16, .ink, .leading)
        }
    }

    private func actions(_ actions: [String], field: String?, _ t: Double) {
        let height: CGFloat = 40, gap: CGFloat = 22
        let fieldHeight: CGFloat = field == nil ? 0 : 34
        let total = CGFloat(actions.count) * height + CGFloat(actions.count - 1) * gap + fieldHeight
        var y = 104 - total / 2
        for (index, action) in actions.enumerated() {
            let isNew = index == actions.count - 1
            let box = CGRect(x: 56, y: y, width: 208, height: height + (isNew ? fieldHeight : 0))
            let appear = isNew ? segment(t, 0.3, 0.35) : 1
            faded(appear) {
                paper(box, seed: 111 + index, isNew ? t - 0.3 : settledTime)
                tile(CGRect(x: box.minX + 10, y: y + 9, width: 22, height: 22), seed: 115 + index, filled: true)
                text(action, at: CGPoint(x: box.minX + 42, y: y + height / 2), 15, .ink, .leading)
            }
            if isNew, let field {
                let width = Self.width(of: field, Self.labelFont(14))
                let chip = CGRect(x: box.minX + 42, y: y + height - 3, width: width + 20, height: 25)
                faded(segment(t, 1.0, 0.3)) {
                    stroke(ScribblePen.roughRoundedRect(chip, radius: 8, seed: 120, wobble: 0.6, outline: true), 1.4, .inkSecondary)
                    text(field, at: CGPoint(x: chip.midX, y: chip.midY), 14, .ink, .center)
                }
                loop(chip.insetBy(dx: -9, dy: -6), seed: 121, pen(t, 1.4, 0.5))
            } else if isNew {
                loop(box.insetBy(dx: -10, dy: -8), seed: 122, pen(t, 0.9, 0.6))
            }
            if !isNew {
                stroke(line(CGPoint(x: 160, y: y + height + 5), CGPoint(x: 160, y: y + height + gap - 3), seed: 124 + index), 1.8,
                       .inkFaint)
            }
            y += height + gap
        }
    }

    private var settledTime: Double { Self.settled }

    // MARK: The pen

    private func segment(_ t: Double, _ start: Double, _ duration: Double) -> Double { ScribbleEase.segment(t, start, duration) }

    private func pen(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        ScribbleEase.easeOut(ScribbleEase.linear(t, start, duration))
    }

    private func line(_ a: CGPoint, _ b: CGPoint, seed: Int) -> Path {
        ScribblePen.curve(through: ScribblePen.linePoints(from: a, to: b, seed: seed, wobble: 0.6, wavelength: 50))
    }

    private func color(_ swatch: ScribbleKit.Swatch) -> UIColor { swatch.resolved(scheme) }

    private func fill(_ path: Path, _ swatch: ScribbleKit.Swatch) {
        cg.addPath(path.cgPath)
        cg.setFillColor(color(swatch).cgColor)
        cg.fillPath()
    }

    private func stroke(_ path: Path, _ width: CGFloat, _ swatch: ScribbleKit.Swatch, _ progress: Double = 1) {
        guard progress > 0.001 else { return }
        cg.addPath((progress >= 1 ? path : path.trimmedPath(from: 0, to: progress)).cgPath)
        cg.setStrokeColor(color(swatch).cgColor)
        cg.setLineWidth(width)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.strokePath()
    }

    private func faded(_ opacity: Double, _ body: () -> Void) {
        guard opacity > 0.001 else { return }
        guard opacity < 1 else { return body() }
        cg.saveGState()
        cg.setAlpha(opacity)
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        body()
        cg.endTransparencyLayer()
        cg.restoreGState()
    }

    /// A sheet with its hard shadow; the outline is drawn first of all.
    private func paper(_ rect: CGRect, seed: Int, _ t: Double) {
        let shape = ScribblePen.roughRoundedRect(rect, radius: 13, seed: seed, outline: false)
        fill(shape.offsetBy(dx: 4, dy: 4), .inkFaint)
        fill(shape, .paper)
        stroke(ScribblePen.roughRoundedRect(rect, radius: 13, seed: seed, outline: true), 1.9, .ink, pen(t, 0, 0.5))
    }

    private func tile(_ rect: CGRect, seed: Int, filled: Bool = false, opacity: Double = 1) {
        faded(opacity) {
            let shape = ScribblePen.roughRoundedRect(rect, radius: rect.width * 0.26, seed: seed, wobble: 0.6, outline: false)
            fill(shape, .card)
            if filled {
                cg.saveGState()
                cg.addPath(shape.cgPath)
                cg.clip()
                stroke(ScribblePen.zigzag(in: rect, spacing: 6, seed: seed), 1.6, .inkSecondary)
                cg.restoreGState()
            }
            stroke(ScribblePen.roughRoundedRect(rect, radius: rect.width * 0.26, seed: seed, wobble: 0.6, outline: true,
                                                overlap: 4), 1.6, .ink)
        }
    }

    /// The red ring around what to tap.
    private func loop(_ rect: CGRect, seed: Int, _ progress: Double) {
        stroke(ScribblePen.loop(in: rect, seed: seed), 2.8, .accent, progress)
    }

    private func toggle(_ rect: CGRect, on: Double, opacity: Double, seed: Int) {
        faded(opacity) {
            let track = ScribblePen.roughRoundedRect(rect, radius: rect.height / 2, seed: seed, wobble: 0.6, outline: false)
            fill(track, .card)
            cg.saveGState()
            cg.addPath(track.cgPath)
            cg.clip()
            stroke(ScribblePen.zigzag(in: rect, spacing: 5, seed: seed, slant: 0.5), 3, .accent, on)
            cg.restoreGState()
            stroke(ScribblePen.roughRoundedRect(rect, radius: rect.height / 2, seed: seed, wobble: 0.6, outline: true), 1.7, .ink)
            let knob = rect.height - 8
            let circle = CGRect(x: rect.minX + 4 + (rect.width - 8 - knob) * on, y: rect.midY - knob / 2, width: knob, height: knob)
            let blob = ScribbleBlob(seed: seed).path(in: circle)
            fill(blob, on > 0.5 ? .card : .ink)
            stroke(blob, 1.5, .ink)
        }
    }

    /// Words nobody has to read.
    private func writing(from x0: CGFloat, to x1: CGFloat, y: CGFloat, seed: Int, _ swatch: ScribbleKit.Swatch = .ink) {
        stroke(ScribblePen.curve(through: ScribblePen.cursive(from: x0, to: x1, midY: y, height: 9, seed: seed)), 1.6, swatch)
    }

    // MARK: Words

    private enum Anchor { case leading, center }

    private func text(_ string: String, at point: CGPoint, _ size: CGFloat, _ swatch: ScribbleKit.Swatch, _ anchor: Anchor,
                      font: UIFont? = nil, opacity: Double = 1) {
        guard opacity > 0.001 else { return }
        let words = NSAttributedString(string: string, attributes: [.font: font ?? Self.labelFont(size),
                                                                    .foregroundColor: color(swatch).withAlphaComponent(opacity)])
        let box = words.size()
        words.draw(at: CGPoint(x: anchor == .center ? point.x - box.width / 2 : point.x, y: point.y - box.height / 2))
    }

    private static func width(of string: String, _ font: UIFont) -> CGFloat {
        NSAttributedString(string: string, attributes: [.font: font]).size().width
    }

    private static func labelFont(_ size: CGFloat) -> UIFont { font(size, .semibold, .rounded, []) }
    private static func titleFont(_ size: CGFloat) -> UIFont { font(size, .semibold, .serif, .traitItalic) }

    /// Fixed sizes: a picture doesn't grow with the text size. The page tells VoiceOver every step.
    private static func font(_ size: CGFloat, _ weight: UIFont.Weight, _ design: UIFontDescriptor.SystemDesign,
                             _ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight).fontDescriptor
        let designed = base.withDesign(design) ?? base
        return UIFont(descriptor: designed.withSymbolicTraits(designed.symbolicTraits.union(traits)) ?? designed, size: size)
    }
}
