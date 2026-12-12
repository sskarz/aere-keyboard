// Aere logo, app icon and website icons, drawn from one set of shapes.
//
//   swift tools/make-icon.swift            (run from the repo root)
//
// The mark is "Untangle": one thick ink line that starts as a scribble of three shrinking loops (rambling
// speech, the ums and false starts) and straightens out into a single clean stroke that ends at a red text
// cursor (what lands in the text field). It is drawn in the app's Dither style: ink on paper with a faint dot
// grid, round-capped heavy strokes, and a hard offset shadow filled with a 50% checkerboard. The wordmark is
// set in a small pixel font defined below, so no font file (and no font licence) is involved.
//
// Everything is built as paths in a 1024-unit, y-down space. The same shapes are rendered to PNG with
// CoreGraphics/ImageIO and written out as SVG, so the PNGs and SVGs always match.
//
// Outputs (overwritten on every run):
//   Aere/Assets.xcassets/AppIcon.appiconset/AppIcon{,-Dark,-Tinted}.png  (1024², light one opaque)
//   brand/logo.svg, brand/logo-1024.png            full icon artwork (paper square, light)
//   brand/logo-mark.svg/.png, -mono, -dark          the mark alone on a transparent background
//   brand/wordmark.svg/.png, wordmark-dark.png      mark + "Aere"
//   website/assets/*                                favicon.svg (follows dark mode), PNG favicons,
//                                                   apple-touch-icon.png, mark.svg

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Colors (from Aere/DesignSystem.swift)

struct RGBA {
    var r, g, b, a: Double
    init(_ hex: UInt32, _ a: Double = 1) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
        self.a = a
    }
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var hex: String { String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255)) }
}

/// What a shape is painted with. SVGs refer to roles by class so one file can restyle itself for dark mode.
enum Role: String { case bg, ink, accent, dot }

struct Palette {
    var background: RGBA?          // nil = transparent
    var ink: RGBA
    var accent: RGBA
    var dots: Bool                 // faint 32-unit dot grid on the background

    func color(_ role: Role) -> RGBA? {
        switch role {
        case .bg: return background
        case .ink: return ink
        case .accent: return accent
        case .dot: return RGBA(UInt32(ink.r * 255) << 16 | UInt32(ink.g * 255) << 8 | UInt32(ink.b * 255), 0.12)
        }
    }

    static let light = Palette(background: RGBA(0xFBFBF9), ink: RGBA(0x111111), accent: RGBA(0xC92A2A), dots: true)
    /// iOS 18 dark icon: transparent, the system draws its dark backdrop behind it.
    static let dark = Palette(background: nil, ink: RGBA(0xF2F2EE), accent: RGBA(0xFF6B6B), dots: false)
    /// iOS 18 tinted icon: grayscale on transparent; iOS tints by luminance. The cursor is full white so it
    /// stays the brightest (most tinted) thing; the line sits a step below it.
    static let tinted = Palette(background: nil, ink: RGBA(0xC4C4C4), accent: RGBA(0xFFFFFF), dots: false)
    static let markColor = Palette(background: nil, ink: RGBA(0x111111), accent: RGBA(0xC92A2A), dots: false)
    static let markMono = Palette(background: nil, ink: RGBA(0x000000), accent: RGBA(0x000000), dots: false)
    static let markDark = Palette(background: nil, ink: RGBA(0xF2F2EE), accent: RGBA(0xFF6B6B), dots: false)
    static let tile = Palette(background: RGBA(0xFBFBF9), ink: RGBA(0x111111), accent: RGBA(0xC92A2A), dots: false)
}

// MARK: - Dither patterns (same vocabulary as DitherKind in the app)

struct Pattern: Hashable {
    var name: String
    var tile: Int                   // tile size in cells
    var cells: [[Int]]              // [x, y] cells that are set
    var cell: CGFloat               // cell size in units
    var coverage: Double { Double(cells.count) / Double(tile * tile) }

    static func checker(_ cell: CGFloat) -> Pattern {
        Pattern(name: "checker\(Int(cell))", tile: 2, cells: [[0, 0], [1, 1]], cell: cell)
    }
}

// MARK: - Scene

struct Paint {
    var role: Role
    var pattern: Pattern? = nil
}

struct Shape {
    var path: CGPath
    var fill: Paint?
    var stroke: Paint? = nil
    var strokeWidth: CGFloat = 0
    var round = false               // round caps and joins (otherwise butt caps, miter joins)
    var clip: CGPath? = nil

    /// The area the shape covers, for bounds.
    var outline: CGPath {
        guard stroke != nil else { return path }
        return path.copy(strokingWithWidth: strokeWidth, lineCap: round ? .round : .butt,
                         lineJoin: round ? .round : .miter, miterLimit: 2)
    }
}

func rectPath(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGPath {
    CGPath(rect: CGRect(x: x, y: y, width: w, height: h), transform: nil)
}

func translated(_ path: CGPath, _ dx: CGFloat, _ dy: CGFloat) -> CGPath {
    var t = CGAffineTransform(translationX: dx, y: dy)
    return path.copy(using: &t)!
}

/// Ramer–Douglas–Peucker: drop points that sit within `tolerance` of the simplified line. Keeps the SVGs small
/// without visibly changing the curve (the tolerance is far below a pixel at any size we render).
func simplify(_ pts: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
    guard pts.count > 2 else { return pts }
    let a = pts.first!, b = pts.last!
    let dx = b.x - a.x, dy = b.y - a.y
    let len = max(hypot(dx, dy), 0.0001)
    var maxDist: CGFloat = 0, index = 0
    for i in 1..<(pts.count - 1) {
        let d = abs(dy * pts[i].x - dx * pts[i].y + b.x * a.y - b.y * a.x) / len
        if d > maxDist { maxDist = d; index = i }
    }
    guard maxDist > tolerance else { return [a, b] }
    let left = simplify(Array(pts[...index]), tolerance: tolerance)
    let right = simplify(Array(pts[index...]), tolerance: tolerance)
    return left.dropLast() + right
}

// Geometry, 1024 canvas. See the header for the idea.
enum Mark {
    // The scribble: a trochoid whose loop size shrinks to zero over three loops (t = 0…5π), so it unwinds
    // into a straight line on the centre line, which then runs on to the cursor.
    static let centerY: CGFloat = 512
    static let startX: CGFloat = 236
    static let advance: CGFloat = 21          // forward drift per radian
    static let loopSize: CGFloat = 214        // first loop's half-height
    static let loopLean: CGFloat = 0.42       // how much each loop leans back on itself
    static let lineEnd: CGFloat = 724
    static let stroke: CGFloat = 50
    // The cursor: a tall accent bar just past the end of the line.
    static let cursor = CGRect(x: 744, y: centerY - 170, width: 56, height: 340)
    static let shadow: CGFloat = 28           // hard offset, like Theme.shadowOffset scaled up
    static let cell: CGFloat = 8              // one dither cell
    /// Nudge right so the ink plus its shadow sits centred on the canvas (the drawing itself is left-heavy).
    static let shiftX: CGFloat = 16

    static var line: CGPath {
        var pts: [CGPoint] = []
        let tEnd = 5 * CGFloat.pi
        var t: CGFloat = 0
        while t <= tEnd + 0.0001 {
            let k = 1 - t / tEnd
            let d = loopSize * pow(max(k, 0), 0.55)
            pts.append(CGPoint(x: startX + advance * t - d * sin(t) * loopLean + shiftX, y: centerY - d * cos(t)))
            t += 0.01
        }
        pts.append(CGPoint(x: lineEnd + shiftX, y: centerY))
        let p = CGMutablePath()
        p.addLines(between: simplify(pts, tolerance: 0.35))
        return p
    }

    static var cursorPath: CGPath { rectPath(cursor.minX + shiftX, cursor.minY, cursor.width, cursor.height) }

    /// `small`: the small cut for favicons and the website header. No dither shadow (at 16–34 px it only turns into noise), and a
    /// heavier line and cursor so they survive the downscale.
    static func shapes(small: Bool = false) -> [Shape] {
        let width = small ? 64 : stroke
        var cursorBox = cursorPath.boundingBox
        if small { cursorBox = cursorBox.insetBy(dx: -8, dy: 0) }
        let cursor = rectPath(cursorBox.minX, cursorBox.minY, cursorBox.width, cursorBox.height)
        let ink = Shape(path: line, fill: nil, stroke: Paint(role: .ink), strokeWidth: width, round: true)
        let bar = Shape(path: cursor, fill: Paint(role: .accent))
        if small { return [ink, bar] }
        let checker = Paint(role: .ink, pattern: .checker(cell))
        return [
            // Hard offset shadows first, 50% checkerboard, then the line, then the cursor over its end.
            Shape(path: translated(line, shadow, shadow), fill: nil, stroke: checker, strokeWidth: width, round: true),
            Shape(path: translated(cursor, shadow, shadow), fill: checker),
            ink,
            bar,
        ]
    }

    /// Square around the drawing (incl. shadow and stroke), centred on it, with `pad` units of air.
    static func box(_ shapes: [Shape], pad: CGFloat) -> CGRect {
        let b = shapes.map { $0.outline.boundingBoxOfPath }.reduce(CGRect.null) { $0.union($1) }
        let side = (max(b.width, b.height) + 2 * pad).rounded(.up)
        return CGRect(x: (b.midX - side / 2).rounded(), y: (b.midY - side / 2).rounded(), width: side, height: side)
    }

    static var markBox: CGRect { box(shapes(), pad: 24) }
    static var smallBox: CGRect { box(shapes(small: true), pad: 8) }
}

func background(_ palette: Palette, size: CGFloat = 1024) -> [Shape] {
    var s: [Shape] = []
    if palette.background != nil {
        s.append(Shape(path: rectPath(0, 0, size, size), fill: Paint(role: .bg)))
        if palette.dots {
            let dots = CGMutablePath()
            var y: CGFloat = 13
            while y < size { var x: CGFloat = 13; while x < size { dots.addRect(CGRect(x: x, y: y, width: 6, height: 6)); x += 32 }; y += 32 }
            s.append(Shape(path: dots, fill: Paint(role: .dot)))
        }
    }
    return s
}

// MARK: - Pixel wordmark ("Aere"), 5 columns × 9 rows; rows 0–6 cap height, 2–6 x-height, 7–8 descender.
// Glyphs that aren't in the current wordmark are kept so the name can change without redrawing letters.

let glyphs: [Character: [String]] = [
    "A": [".XXX.", "X...X", "X...X", "XXXXX", "X...X", "X...X", "X...X", ".....", "....."],
    "K": ["X...X", "X..X.", "X.X..", "XX...", "X.X..", "X..X.", "X...X", ".....", "....."],
    "e": [".....", ".....", ".XXX.", "X...X", "XXXXX", "X....", ".XXXX", ".....", "....."],
    "r": [".....", ".....", "X.XX.", "XX..X", "X....", "X....", "X....", ".....", "....."],
    "y": [".....", ".....", "X...X", "X...X", "X...X", ".XXXX", "....X", "X...X", ".XXX."],
    "f": ["..XXX", ".X...", "XXXX.", ".X...", ".X...", ".X...", ".X...", ".....", "....."],
    "o": [".....", ".....", ".XXX.", "X...X", "X...X", "X...X", ".XXX.", ".....", "....."],
    "l": [".XX..", "..X..", "..X..", "..X..", "..X..", "..X..", ".XXX.", ".....", "....."],
    "d": ["....X", "....X", ".XXXX", "X...X", "X...X", "X...X", ".XXXX", ".....", "....."],
]

let brandName = "Aere"

/// Returns the text as one path (pixels merged per row run) and its advance width, origin top-left of cap.
func pixelText(_ text: String, pixel: CGFloat, tracking: Int = 1) -> (CGPath, CGFloat) {
    let path = CGMutablePath()
    var col = 0
    for ch in text {
        guard let g = glyphs[ch] else { fatalError("no pixel glyph for \"\(ch)\": add one to `glyphs`") }
        for (row, line) in g.enumerated() {
            let chars = Array(line)
            var x = 0
            while x < chars.count {
                if chars[x] == "X" {
                    var end = x
                    while end + 1 < chars.count, chars[end + 1] == "X" { end += 1 }
                    path.addRect(CGRect(x: CGFloat(col + x) * pixel, y: CGFloat(row) * pixel,
                                        width: CGFloat(end - x + 1) * pixel, height: pixel))
                    x = end + 1
                } else { x += 1 }
            }
        }
        col += 5 + tracking
    }
    return (path, CGFloat(col - tracking) * pixel)
}

struct Artwork {
    var shapes: [Shape]
    var viewBox: CGRect
}

func iconArtwork(_ palette: Palette) -> Artwork {
    Artwork(shapes: background(palette) + Mark.shapes(), viewBox: CGRect(x: 0, y: 0, width: 1024, height: 1024))
}

func markArtwork() -> Artwork { Artwork(shapes: Mark.shapes(), viewBox: Mark.markBox) }

/// The small cut (favicons, the website header): no shadow, heavier strokes, cropped tight.
func smallMarkArtwork() -> Artwork { Artwork(shapes: Mark.shapes(small: true), viewBox: Mark.smallBox) }

/// The small cut on a rounded paper tile, for the PNG favicon: a PNG can't follow dark mode, and dark ink on a
/// transparent background would vanish in a dark tab bar.
func tileArtwork() -> Artwork {
    let box = Mark.box(Mark.shapes(small: true), pad: 56)
    let tile = CGPath(roundedRect: box, cornerWidth: box.width * 0.22, cornerHeight: box.width * 0.22, transform: nil)
    return Artwork(shapes: [Shape(path: tile, fill: Paint(role: .bg))] + Mark.shapes(small: true), viewBox: box)
}

func wordmarkArtwork() -> Artwork {
    // Cap height (7 pixels) is close to the cursor's height; the caps are centred on the line.
    let pixel: CGFloat = 44
    let (text, width) = pixelText(brandName, pixel: pixel)
    let gap: CGFloat = 96
    let box = Mark.markBox
    let x = box.maxX + gap
    let y = Mark.centerY - 3.5 * pixel
    var shapes = Mark.shapes()
    // Hard offset dither shadow under the letters, then the letters.
    let shadowOffset: CGFloat = pixel * 0.4
    shapes.append(Shape(path: translated(text, x + shadowOffset, y + shadowOffset), fill: Paint(role: .ink, pattern: .checker(Mark.cell))))
    shapes.append(Shape(path: translated(text, x, y), fill: Paint(role: .ink)))
    let right = x + width + shadowOffset + 24
    // The mark is wider than tall, so trim the square mark box to a band around the drawing and the letters.
    let drawing = Mark.shapes().map { $0.outline.boundingBoxOfPath }.reduce(CGRect.null) { $0.union($1) }
    let top = (min(drawing.minY, y) - 24).rounded(.down)
    let bottom = (max(drawing.maxY, y + 7 * pixel + shadowOffset) + 24).rounded(.up)
    return Artwork(shapes: shapes, viewBox: CGRect(x: box.minX, y: top, width: right - box.minX, height: bottom - top))
}

// MARK: - PNG rendering

func fillPattern(_ ctx: CGContext, _ area: CGPath, _ pattern: Pattern, _ color: RGBA, scale: CGFloat) {
    ctx.saveGState()
    ctx.addPath(area); ctx.clip()
    if pattern.cell * scale < 2.5 {
        // Too small to resolve: paint the pattern's average instead of a moiré.
        var c = color; c.a *= pattern.coverage
        ctx.setFillColor(c.cg)
        ctx.fill(area.boundingBox)
    } else {
        ctx.setFillColor(color.cg)
        let b = area.boundingBox
        let t = CGFloat(pattern.tile) * pattern.cell
        var ty = (b.minY / t).rounded(.down) * t
        while ty < b.maxY {
            var tx = (b.minX / t).rounded(.down) * t
            while tx < b.maxX {
                for c in pattern.cells {
                    ctx.addRect(CGRect(x: tx + CGFloat(c[0]) * pattern.cell, y: ty + CGFloat(c[1]) * pattern.cell,
                                       width: pattern.cell, height: pattern.cell))
                }
                tx += t
            }
            ty += t
        }
        ctx.fillPath()
    }
    ctx.restoreGState()
}

func render(_ art: Artwork, palette: Palette, pixelWidth: Int, opaque: Bool, to url: URL) {
    let scale = CGFloat(pixelWidth) / art.viewBox.width
    let pixelHeight = Int((art.viewBox.height * scale).rounded())
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
    let ctx = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: info)!
    if opaque {
        ctx.setFillColor((palette.background ?? RGBA(0xFFFFFF)).cg)
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
    }
    // y-down, viewBox origin at top-left.
    ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
    ctx.scaleBy(x: scale, y: -scale)
    ctx.translateBy(x: -art.viewBox.minX, y: -art.viewBox.minY)

    for shape in art.shapes {
        ctx.saveGState()
        if let clip = shape.clip { ctx.addPath(clip); ctx.clip() }
        if let fill = shape.fill, let resolved = palette.color(fill.role) {
            if let pattern = fill.pattern {
                fillPattern(ctx, shape.path, pattern, resolved, scale: scale)
            } else {
                ctx.setFillColor(resolved.cg)
                ctx.addPath(shape.path)
                ctx.fillPath()
            }
        }
        if let stroke = shape.stroke, let color = palette.color(stroke.role) {
            if let pattern = stroke.pattern {
                fillPattern(ctx, shape.outline, pattern, color, scale: scale)
            } else {
                ctx.setStrokeColor(color.cg)
                ctx.setLineWidth(shape.strokeWidth)
                ctx.setLineCap(shape.round ? .round : .butt)
                ctx.setLineJoin(shape.round ? .round : .miter)
                ctx.setMiterLimit(2)
                ctx.addPath(shape.path)
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }

    let image = ctx.makeImage()!
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(url.path)") }
    print("wrote \(url.path) (\(pixelWidth)×\(pixelHeight)\(opaque ? ", opaque" : ""))")
}

// MARK: - SVG

func svgNumber(_ v: CGFloat) -> String {
    let r = (v * 10).rounded() / 10
    return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
}

func svgPathData(_ path: CGPath) -> String {
    var d = ""
    var previous: Character = " "
    path.applyWithBlock { el in
        let p = el.pointee.points
        func cmd(_ c: Character) -> String {
            // Repeated L commands can drop the letter.
            defer { previous = c }
            return c == previous && c == "L" ? " " : String(c)
        }
        switch el.pointee.type {
        case .moveToPoint: d += cmd("M") + "\(svgNumber(p[0].x)) \(svgNumber(p[0].y))"
        case .addLineToPoint: d += cmd("L") + "\(svgNumber(p[0].x)) \(svgNumber(p[0].y))"
        case .addQuadCurveToPoint: d += cmd("Q") + "\(svgNumber(p[0].x)) \(svgNumber(p[0].y)) \(svgNumber(p[1].x)) \(svgNumber(p[1].y))"
        case .addCurveToPoint: d += cmd("C") + "\(svgNumber(p[0].x)) \(svgNumber(p[0].y)) \(svgNumber(p[1].x)) \(svgNumber(p[1].y)) \(svgNumber(p[2].x)) \(svgNumber(p[2].y))"
        case .closeSubpath: d += cmd("Z")
        @unknown default: break
        }
    }
    return d
}

/// `adaptive`: add a prefers-color-scheme: dark block so the SVG follows the viewer's appearance.
func svg(_ art: Artwork, palette: Palette, adaptive: Bool, title: String) -> String {
    func css(_ p: Palette) -> String {
        var rules: [String] = []
        for role in [Role.bg, .ink, .accent, .dot] {
            if let c = p.color(role) {
                let alpha = c.a < 1 ? ";fill-opacity:\(c.a)" : ""
                rules.append(".f-\(role.rawValue){fill:\(c.hex)\(alpha)}")
                rules.append(".s-\(role.rawValue){stroke:\(c.hex)}")
            } else {
                rules.append(".f-\(role.rawValue){fill:none}")
            }
        }
        return rules.joined()
    }
    var patterns: [Pattern] = []
    var clips: [String: String] = [:]
    var body = ""
    for shape in art.shapes {
        let d = svgPathData(shape.path)
        var clipAttr = ""
        if let clip = shape.clip {
            let cd = svgPathData(clip)
            let id = clips[cd] ?? "clip\(clips.count)"
            clips[cd] = id
            clipAttr = " clip-path=\"url(#\(id))\""
        }
        if let fill = shape.fill {
            if let pattern = fill.pattern {
                if !patterns.contains(pattern) { patterns.append(pattern) }
                body += "<path d=\"\(d)\" fill=\"url(#\(pattern.name))\"\(clipAttr)/>\n"
            } else {
                body += "<path class=\"f-\(fill.role.rawValue)\" d=\"\(d)\"\(clipAttr)/>\n"
            }
        }
        if let stroke = shape.stroke {
            let joins = shape.round ? "stroke-linecap=\"round\" stroke-linejoin=\"round\""
                                    : "stroke-linejoin=\"miter\" stroke-miterlimit=\"2\""
            var paint = "class=\"s-\(stroke.role.rawValue)\""
            if let pattern = stroke.pattern {
                if !patterns.contains(pattern) { patterns.append(pattern) }
                paint = "stroke=\"url(#\(pattern.name))\""
            }
            body += "<path \(paint) d=\"\(d)\" fill=\"none\" stroke-width=\"\(svgNumber(shape.strokeWidth))\" \(joins)\(clipAttr)/>\n"
        }
    }
    var defs = ""
    for p in patterns {
        let t = svgNumber(CGFloat(p.tile) * p.cell)
        defs += "<pattern id=\"\(p.name)\" width=\"\(t)\" height=\"\(t)\" patternUnits=\"userSpaceOnUse\">"
        for c in p.cells {
            defs += "<rect class=\"f-ink\" x=\"\(svgNumber(CGFloat(c[0]) * p.cell))\" y=\"\(svgNumber(CGFloat(c[1]) * p.cell))\" width=\"\(svgNumber(p.cell))\" height=\"\(svgNumber(p.cell))\"/>"
        }
        defs += "</pattern>\n"
    }
    for (d, id) in clips.sorted(by: { $0.value < $1.value }) { defs += "<clipPath id=\"\(id)\"><path d=\"\(d)\"/></clipPath>\n" }
    var style = css(palette)
    if adaptive { style += "@media (prefers-color-scheme: dark){\(css(.dark.withBackground(palette.background != nil)))}" }
    let vb = art.viewBox
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="\(svgNumber(vb.minX)) \(svgNumber(vb.minY)) \(svgNumber(vb.width)) \(svgNumber(vb.height))" role="img" aria-label="\(title)">
    <title>\(title)</title>
    <!-- Generated by tools/make-icon.swift. Do not edit by hand. -->
    <style>\(style)</style>
    <defs>
    \(defs)</defs>
    \(body)</svg>

    """
}

extension Palette {
    /// The dark palette with an opaque dark page behind it when the light one had a background.
    func withBackground(_ on: Bool) -> Palette {
        var p = self
        if on { p.background = RGBA(0x111111) }
        return p
    }
}

func write(_ text: String, to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! text.write(to: url, atomically: true, encoding: .utf8)
    print("wrote \(url.path)")
}

// MARK: - Main

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
guard FileManager.default.fileExists(atPath: root.appendingPathComponent("Aere.xcodeproj").path) else {
    fatalError("Run from the repo root: swift tools/make-icon.swift")
}
let appIcon = root.appendingPathComponent("Aere/Assets.xcassets/AppIcon.appiconset")
let brand = root.appendingPathComponent("brand")
let site = root.appendingPathComponent("website/assets")

// App icon (single-size iOS format, plus iOS 18 dark and tinted appearances).
render(iconArtwork(.light), palette: .light, pixelWidth: 1024, opaque: true, to: appIcon.appendingPathComponent("AppIcon.png"))
render(iconArtwork(.dark), palette: .dark, pixelWidth: 1024, opaque: false, to: appIcon.appendingPathComponent("AppIcon-Dark.png"))
render(iconArtwork(.tinted), palette: .tinted, pixelWidth: 1024, opaque: false, to: appIcon.appendingPathComponent("AppIcon-Tinted.png"))
write("""
{
  "images" : [
    {
      "filename" : "AppIcon.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "filename" : "AppIcon-Dark.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "tinted"
        }
      ],
      "filename" : "AppIcon-Tinted.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}

""", to: appIcon.appendingPathComponent("Contents.json"))

// Brand masters.
render(iconArtwork(.light), palette: .light, pixelWidth: 1024, opaque: true, to: brand.appendingPathComponent("logo-1024.png"))
write(svg(iconArtwork(.light), palette: .light, adaptive: false, title: brandName), to: brand.appendingPathComponent("logo.svg"))
render(markArtwork(), palette: .markColor, pixelWidth: 1024, opaque: false, to: brand.appendingPathComponent("logo-mark.png"))
render(markArtwork(), palette: .markMono, pixelWidth: 1024, opaque: false, to: brand.appendingPathComponent("logo-mark-mono.png"))
render(markArtwork(), palette: .markDark, pixelWidth: 1024, opaque: false, to: brand.appendingPathComponent("logo-mark-dark.png"))
write(svg(markArtwork(), palette: .markColor, adaptive: false, title: brandName), to: brand.appendingPathComponent("logo-mark.svg"))
write(svg(markArtwork(), palette: .markMono, adaptive: false, title: brandName), to: brand.appendingPathComponent("logo-mark-mono.svg"))
render(wordmarkArtwork(), palette: .markColor, pixelWidth: 2400, opaque: false, to: brand.appendingPathComponent("wordmark.png"))
render(wordmarkArtwork(), palette: .markDark, pixelWidth: 2400, opaque: false, to: brand.appendingPathComponent("wordmark-dark.png"))
write(svg(wordmarkArtwork(), palette: .markColor, adaptive: false, title: brandName), to: brand.appendingPathComponent("wordmark.svg"))

// Website icons. The SVGs carry their own dark-mode colors. The site shows mark.svg at 26–34 px, where the
// dithered shadow is only noise, so it and the favicons use the shadowless small cut (brand/logo-mark.svg
// is the full mark for display sizes).
write(svg(smallMarkArtwork(), palette: .markColor, adaptive: true, title: brandName), to: site.appendingPathComponent("mark.svg"))
write(svg(smallMarkArtwork(), palette: .markColor, adaptive: true, title: brandName), to: site.appendingPathComponent("favicon.svg"))
render(iconArtwork(.light), palette: .light, pixelWidth: 180, opaque: true, to: site.appendingPathComponent("apple-touch-icon.png"))
render(tileArtwork(), palette: .tile, pixelWidth: 32, opaque: false, to: site.appendingPathComponent("favicon-32.png"))
