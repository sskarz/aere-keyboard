import Foundation
import CoreGraphics
import ImageIO
// usage: measure <png> <scale> <ystartPx> [threshold]
let args = CommandLine.arguments
let url = URL(fileURLWithPath: args[1]) as CFURL
let scale = Double(args[2])!
let ystart = Int(args[3])!
let thr = args.count > 4 ? Int(args[4])! : 250
let src = CGImageSourceCreateWithURL(url, nil)!
let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
let W = img.width, H = img.height
var data = [UInt8](repeating: 0, count: W*H*4)
let ctx = CGContext(data: &data, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W*4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
func px(_ x: Int, _ y: Int) -> (Int, Int, Int) { let i = (y*W + x)*4; return (Int(data[i]), Int(data[i+1]), Int(data[i+2])) }
var mask = [Bool](repeating: false, count: W*H)
for y in ystart..<H { for x in 0..<W { let p = px(x,y); mask[y*W+x] = p.0 >= thr && p.1 >= thr && p.2 >= thr } }
var label = [Int32](repeating: 0, count: W*H)
var rects: [(Int,Int,Int,Int,Int)] = []
var cur: Int32 = 0
for y in ystart..<H { for x in 0..<W where mask[y*W+x] && label[y*W+x] == 0 {
  cur += 1; var stack = [(x,y)]; label[y*W+x] = cur
  var minX = x, maxX = x, minY = y, maxY = y, area = 0
  while let (cx, cy) = stack.popLast() {
    area += 1; minX = min(minX,cx); maxX = max(maxX,cx); minY = min(minY,cy); maxY = max(maxY,cy)
    for (nx, ny) in [(cx+1,cy),(cx-1,cy),(cx,cy+1),(cx,cy-1)] where nx >= 0 && ny >= ystart && nx < W && ny < H && mask[ny*W+nx] && label[ny*W+nx] == 0 {
      label[ny*W+nx] = cur; stack.append((nx,ny)) }
  }
  let w = maxX-minX+1, h = maxY-minY+1
  if w > 60 && h > 60 && Double(area) > 0.7*Double(w*h) { rects.append((minY,minX,w,h,area)) }
}}
rects.sort { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
for r in rects { print(String(format: "y=%.1f x=%.1f w=%.1f h=%.1f  (y2=%.1f x2=%.1f)", Double(r.0)/scale, Double(r.1)/scale, Double(r.2)/scale, Double(r.3)/scale, Double(r.0+r.3)/scale, Double(r.1+r.2)/scale)) }
let b = px(8, ystart + 300); print("bg px(8,\(ystart+300)) =", b, " H=\(H) W=\(W)")
