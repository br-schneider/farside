// Runs on the remote Mac. A square that is white while the pointer is over its right half and black
// over its left, with a 60 Hz frame counter below it while the pointer is in its lower half.
// Reads only the pointer's position. usage: stimulus SECONDS [HZ]
import AppKit
let hz = Float(CommandLine.arguments.dropFirst(2).first ?? "60") ?? 60
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// On the fast sender's own display when there is one, otherwise the main screen.
let screen = (NSScreen.screens.first { $0.localizedName == "Fast Screen Sharing" } ?? NSScreen.main!).frame, side = min(screen.width, screen.height) * 0.5
let win = NSWindow(contentRect: NSRect(x: screen.midX - side / 2, y: screen.midY - side / 2, width: side, height: side), styleMask: .borderless, backing: .buffered, defer: false)
win.level = .screenSaver
win.backgroundColor = .gray
let root = CALayer(), patch = CALayer()
win.contentView!.wantsLayer = true
win.contentView!.layer = root
patch.frame = CGRect(x: 0, y: side * 0.25, width: side, height: side * 0.75)
root.addSublayer(patch)
let bits = (0..<8).map { i -> CALayer in
    let l = CALayer(); l.frame = CGRect(x: side * CGFloat(i) / 8, y: 0, width: side / 8, height: side * 0.25)
    l.backgroundColor = .black; root.addSublayer(l); return l
}
win.orderFrontRegardless()
var white: Bool? = nil, count = 0
func show(_ change: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); change(); CATransaction.commit(); CATransaction.flush() }
let poll = Timer(timeInterval: 0.001, repeats: true) { _ in
    let on = NSEvent.mouseLocation.x > screen.midX
    if on != white { white = on; show { patch.backgroundColor = on ? .white : .black } }
}
RunLoop.main.add(poll, forMode: .common)
final class Ticker: NSObject {
    @objc func tick() {
        guard NSEvent.mouseLocation.y < screen.midY else { return }
        count += 1
        let gray = count ^ (count >> 1) // neighbours differ in one cell, so a half-updated picture can't misread
        show { for i in 0..<8 { bits[i].backgroundColor = gray >> i & 1 == 1 ? .white : .black } }
    }
}
let ticker = Ticker()
// A timer, not a display link: on a Mac whose monitor runs at 60, links tick at 60 on every display.
let clock = DispatchSource.makeTimerSource(queue: .main)
clock.schedule(deadline: .now(), repeating: 1 / Double(hz), leeway: .microseconds(100))
clock.setEventHandler { ticker.tick() }
clock.resume()
DispatchQueue.main.asyncAfter(deadline: .now() + (Double(CommandLine.arguments.dropFirst().first ?? "60") ?? 60)) { exit(0) }
app.run()
