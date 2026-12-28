// A bare window for measuring the fast link. The app uses the same Viewer through embed.swift.
// usage: viewer HOST [--port N] [--key FILE] [--seconds N] [--lose PERCENT] [--narrow MBPS]
import AppKit
import CryptoKit
import Metal
import QuartzCore
import VideoToolbox
setvbuf(stdout, nil, _IOLBF, 0)
let key = sharedKey()
let app = NSApplication.shared
app.setActivationPolicy(.regular)

let viewer = Viewer(key: key, to: UDP.address(CommandLine.arguments[1], UInt16(arg("port") ?? "60003")!), lose: Double(arg("lose") ?? "0")!, narrow: Double(arg("narrow") ?? "0")!)

final class Pane: NSView {
    override var acceptsFirstResponder: Bool { true }
    override func makeBackingLayer() -> CALayer { viewer.layer }
    func fix() { viewer.layer.contentsScale = window!.backingScaleFactor; viewer.layer.drawableSize = convertToBacking(bounds.size) }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); if window != nil { fix() } }
    func put(_ kind: UInt8, _ e: NSEvent, _ c: UInt32 = 0) {
        let p = convert(e.locationInWindow, from: nil), v = bounds.size, q = viewer.picture; guard q.width > 0 else { return }
        let k = min(v.width / q.width, v.height / q.height), w = q.width * k, h = q.height * k
        viewer.input(kind, (p.x - (v.width - w) / 2) / w, 1 - (p.y - (v.height - h) / 2) / h, c)
    }
    override func mouseMoved(with e: NSEvent) { put(0, e) }
    override func mouseDragged(with e: NSEvent) { put(0, e) }
    override func rightMouseDragged(with e: NSEvent) { put(0, e) }
    override func mouseDown(with e: NSEvent) { put(1, e, UInt32(e.clickCount) << 8) }
    override func mouseUp(with e: NSEvent) { put(2, e, UInt32(e.clickCount) << 8) }
    override func rightMouseDown(with e: NSEvent) { put(1, e, 1 | UInt32(e.clickCount) << 8) }
    override func rightMouseUp(with e: NSEvent) { put(2, e, 1 | UInt32(e.clickCount) << 8) }
    override func scrollWheel(with e: NSEvent) { let k = e.hasPreciseScrollingDeltas ? 1.0 : 10; viewer.input(5, e.scrollingDeltaX * k, e.scrollingDeltaY * k, 0) }
    override func keyDown(with e: NSEvent) { viewer.input(3, 0, 0, UInt32(e.keyCode)) }
    override func keyUp(with e: NSEvent) { viewer.input(4, 0, 0, UInt32(e.keyCode)) }
    override func updateTrackingAreas() { trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)) }
}
let win = NSWindow(contentRect: NSRect(x: 100, y: 80, width: 1280, height: 832), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
win.title = "Fast link test"; let pane = Pane(); pane.wantsLayer = true; win.contentView = pane; win.makeFirstResponder(pane)
win.setFrameOrigin(NSPoint(x: (NSScreen.main!.frame.width - win.frame.width) / 2, y: 70)); win.makeKeyAndOrderFront(nil); pane.fix(); app.activate(ignoringOtherApps: true)
viewer.start()
if let s = arg("seconds").flatMap(Double.init) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { viewer.send(Data([28])); usleep(50_000); exit(0) } }
app.run()
