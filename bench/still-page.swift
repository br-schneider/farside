// Keeps a page moving, lets it stop, and compares the still picture with one saved over a fast link. Args: host port save|compare file
import AppKit
setvbuf(stdout, nil, _IOLBF, 0)
let a = CommandLine.arguments, app = NSApplication.shared; app.setActivationPolicy(.accessory)
let v = Viewer(key: sharedKey(), to: UDP.address(a[1], UInt16(a[2])!)); v.talk = false
let mu = NSLock(); var last: CVPixelBuffer?, n = 0; v.onFrame = { p in mu.lock(); last = p; n += 1; mu.unlock() }
func grab() -> [UInt8] { mu.lock(); let p = last!; mu.unlock(); CVPixelBufferLockBaseAddress(p, .readOnly); defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
  let b = CVPixelBufferGetBaseAddress(p)!.assumingMemoryBound(to: UInt8.self), r = CVPixelBufferGetBytesPerRow(p); var o: [UInt8] = []; o.reserveCapacity(1000 * 800); for y in 700..<1500 { for x in 900..<1900 { o.append(b[y * r + x * 4 + 1]) } }; return o }
func png(_ g: [UInt8], _ f: String) { let c = CGContext(data: UnsafeMutableRawPointer(mutating: (g as NSArray as! [UInt8]).withUnsafeBytes { $0.baseAddress! }), width: 1000, height: 800, bitsPerComponent: 8, bytesPerRow: 1000, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0); if let i = c?.makeImage()?.cropping(to: CGRect(x: 0, y: 0, width: 700, height: 260)), let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: f) as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(d, i, nil); CGImageDestinationFinalize(d) } }
v.start()
Thread {
  let t0 = nowMS(); while !v.pictured && nowMS() - t0 < 9000 { usleep(5000) }; sleep(1)
  let want = a[3] == "compare" ? [UInt8](try! Data(contentsOf: URL(fileURLWithPath: a[4]))) : []
  for round in 0..<(a[3] == "save" ? 1 : 2) {
    let s = nowMS(); var i = 0.0; while nowMS() - s < 4000 { i += 1; v.input(0, 0.45 + 0.02 * sin(i / 5), 0.5, 0); usleep(16_000) }
    var line = "round \(round + 1), average error after stopping:", past = 0
    for ms in [300, 700, 1200, 2500] { usleep(UInt32(ms - past) * 1000); past = ms; let g = grab(); if a[3] == "save" { if ms == 2500 { try! Data(g).write(to: URL(fileURLWithPath: a[4])); png(g, a[4] + ".png") } } else { var e = 0; for k in 0..<g.count { e += abs(Int(g[k]) - Int(want[k])) }; line += String(format: " %d ms %.2f,", ms, Double(e) / Double(g.count)); if ms == 2500, round == 1 { png(g, a[4] + "-slow.png") } } }
    if a[3] != "save" { print(line, "pictures", n) }
  }
  v.close(); exit(0)
}.start()
app.run()
