// Re-encodes PNGs for App Store Connect: opaque (no alpha channel), 8-bit RGB, tagged sRGB.
//   swift tools/flatten.swift a.png b.png ...        (rewrites the files in place)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
var failed = false
for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path) as CFURL
    guard let source = CGImageSourceCreateWithURL(url, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        FileHandle.standardError.write("can't read \(path)\n".data(using: .utf8)!); failed = true; continue
    }
    let w = image.width, h = image.height
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { failed = true; continue }
    // Paper under everything, in case the page left anything transparent.
    ctx.setFillColor(CGColor(srgbRed: 0xF7 / 255.0, green: 0xF5 / 255.0, blue: 0xEF / 255.0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let flat = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else { failed = true; continue }
    CGImageDestinationAddImage(dest, flat, nil)
    if !CGImageDestinationFinalize(dest) { failed = true }
}
exit(failed ? 1 : 0)
