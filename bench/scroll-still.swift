// Feeds pictures of a page at known scroll positions to the engine and compares what it would have shown with the real thing.
import AppKit
func load(_ p: String) -> CVPixelBuffer {
  let i = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil)!, 0, nil)!
  var b: CVPixelBuffer?; CVPixelBufferCreate(nil, i.width, i.height, kCVPixelFormatType_32BGRA, nil, &b); CVPixelBufferLockBaseAddress(b!, [])
  CGContext(data: CVPixelBufferGetBaseAddress(b!), width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b!), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
  CVPixelBufferUnlockBaseAddress(b!, []); return b!
}
/// Pixels (every 2nd) that differ from the real picture: as part of all, leaving out rows that nobody could know yet.
func wrong(_ was: CVPixelBuffer, _ real: CVPixelBuffer, _ d: Int, _ m: SIMD4<Double>) -> Double {
  let w = CVPixelBufferGetWidth(was), h = CVPixelBufferGetHeight(was); for b in [was, real] { CVPixelBufferLockBaseAddress(b, .readOnly) }; defer { for b in [was, real] { CVPixelBufferUnlockBaseAddress(b, .readOnly) } }
  let a = CVPixelBufferGetBaseAddress(was)!.assumingMemoryBound(to: UInt8.self), r = CVPixelBufferGetBaseAddress(real)!.assumingMemoryBound(to: UInt8.self), s = CVPixelBufferGetBytesPerRow(was)
  let l = Int(m[0]), t = Int(m[1]), rr = Int(m[2]), bb = Int(m[3]); var bad = 0, all = 0
  for y in stride(from: 0, to: h, by: 2) { for x in stride(from: 0, to: w, by: 2) {
    var sy = y; if d != 0, x >= l, x < rr, y >= t, y < bb { sy = y - d; if sy < t || sy >= bb { continue } }
    all += 1; if abs(Int(a[sy * s + x * 4 + 1]) - Int(r[y * s + x * 4 + 1])) > 24 { bad += 1 }
  } }
  return Double(bad) / Double(all) * 100
}
let dir = CommandLine.arguments[1], ys = [0, 7, 20, 41, 70, 112, 150, 200, 260, 330]
for theme in ["dark", "light"] {
  let p = ys.map { load("\(dir)/\(theme)-\($0).png") }, g = Ahead(); var t = nowMS(); g.picture(p[0], taken: t)
  print("\(theme) \(CVPixelBufferGetWidth(p[0]))x\(CVPixelBufferGetHeight(p[0]))")
  for i in 1..<ys.count {
    g.scene(2, [0, 0, 1, 1, 0, 0, 0, 2]); let d = -(ys[i] - ys[i - 1])
    g.scrolled(Double(d), number: UInt32(i), at: CGPoint(x: 0.6, y: 0.5)); g.applied(UInt32(i), t)
    let s = g.shift(stalled: true), m = g.moving(CVPixelBufferGetWidth(p[0]), CVPixelBufferGetHeight(p[0]))
    let bad = wrong(p[i - 1], p[i], s, m), without = wrong(p[i - 1], p[i], 0, m)
    t += 30; g.picture(p[i], taken: t); let left = g.shift(stalled: true)
    print(String(format: "  scroll %4d: shown %4d, wrong pixels %.1f%% (%.1f%% if nothing is predicted), %@ | now fixed: %@", d * 2, s, bad, without, left == 0 ? "matched" : "NOT MATCHED", g.fixed))
    if left != 0 { t += 2000; g.picture(p[i], taken: t); _ = g.shift(stalled: false) }
  }
}
