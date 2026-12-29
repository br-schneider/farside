// What the Blood app calls, as plain C functions. All on the main thread.
import AppKit
import CryptoKit

private var viewer: Viewer?, holder: NSView?, updates: Updates?
/// Lets every click and key through to the app's own window, which already handles them.
private final class Glass: NSView {
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func makeBackingLayer() -> CALayer { viewer!.layer }
    func fix() { guard let w = window, let v = viewer else { return }; v.layer.contentsScale = w.backingScaleFactor; v.layer.drawableSize = convertToBacking(bounds.size) }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); fix() }
    override func viewDidMoveToWindow() { fix() }
    override func viewDidChangeBackingProperties() { fix() }
}

@_cdecl("fast_installed") public func fastInstalled() -> Int32 {
    guard Installed.isRelease else { return 1 }
    if Installed.needsMoving { Installed.askToMove(); return 0 }
    updates = Updates()
    if let i = updates?.menuItem(), let m = NSApplication.shared.mainMenu?.items.first?.submenu { m.insertItem(i, at: min(1, m.numberOfItems)) }
    return 1
}
/// Turns a typed pairing code into the key both Macs share. 0 if it isn't a code.
@_cdecl("fast_pair") public func fastPair(_ code: UnsafePointer<CChar>, _ out: UnsafeMutablePointer<UInt8>) -> Int32 {
    guard let k = Pairing.key(String(cString: code)) else { return 0 }
    k.copyBytes(to: out, count: 32); return 1
}
@_cdecl("fast_open") public func fastOpen(_ window: UnsafeMutableRawPointer, _ host: UnsafePointer<CChar>, _ port: UInt16, _ key: UnsafePointer<UInt8>, _ cursor: @escaping @convention(c) (UnsafeMutableRawPointer) -> Void) -> Int32 {
    fastClose()
    guard let to = UDP.find(String(cString: host), port) else { return 0 }
    let v = Viewer(key: SymmetricKey(data: Data(bytes: key, count: 32)), to: to)
    v.talk = false; v.predict = getenv("SCREENSHARE_PREDICTION") != nil; viewer = v
    v.onCursor = { img, hot, size in DispatchQueue.main.async { cursor(Unmanaged.passRetained(NSCursor(image: NSImage(cgImage: img, size: size), hotSpot: hot)).toOpaque()) } }
    let content = Unmanaged<NSWindow>.fromOpaque(window).takeUnretainedValue().contentView!
    let g = Glass(frame: content.bounds); g.autoresizingMask = [.width, .height]; g.wantsLayer = true; g.isHidden = true
    content.addSubview(g); holder = g; g.fix()
    v.onPicture = { DispatchQueue.main.async { g.isHidden = false } }
    if getenv("SCREENSHARE_FAST_TEST_KEY") == nil { v.share(.general) { NSApp.isActive } }
    v.start(); return 1
}
/// 0 not open, 1 no answer yet, 2 connected and waiting for a picture, 3 live
@_cdecl("fast_state") public func fastState() -> Int32 { guard let v = viewer else { return 0 }; return v.sealer == nil ? 1 : v.live ? 3 : 2 }
@_cdecl("fast_size") public func fastSize(_ w: UnsafeMutablePointer<Double>, _ h: UnsafeMutablePointer<Double>) { let p = viewer?.picture ?? .zero; w.pointee = Double(p.width); h.pointee = Double(p.height) }
@_cdecl("fast_shown") public func fastShown() -> Int32 { Int32(truncatingIfNeeded: viewer?.shown ?? 0) }
@_cdecl("fast_input") public func fastInput(_ kind: UInt8, _ a: Double, _ b: Double, _ c: UInt32) { if let v = viewer, v.live { v.input(kind, a, b, c) } }
@_cdecl("fast_close") public func fastClose() { viewer?.close(); holder?.removeFromSuperview(); holder = nil; viewer = nil }
