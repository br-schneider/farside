import AppKit
final class T: NSObject {
    var n = 0, first = 0.0, last = 0.0
    @objc func tick(_ l: CADisplayLink) { if n == 0 { first = l.timestamp }; last = l.timestamp; n += 1 }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
var all: [(NSScreen, T, CADisplayLink)] = []
for s in NSScreen.screens {
    let t = T(), l = s.displayLink(target: t, selector: #selector(T.tick(_:)))
    l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    l.add(to: .main, forMode: .common); all.append((s, t, l))
}
DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
    for (s, t, _) in all { print("\(s.localizedName) main:\(s == NSScreen.screens[0]) size \(Int(s.frame.width))x\(Int(s.frame.height)) says max \(s.maximumFramesPerSecond), ticks \(String(format: "%.1f", Double(t.n - 1) / (t.last - t.first))) a second") }
    exit(0)
}
app.run()
