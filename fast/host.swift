// Runs on the Mac being controlled: capture, encode, send, and repair what gets lost.
// usage: host [--port N] [--bind ADDR] [--key FILE] [--virtual WxH@HZ] [--mbps N] [--test-square]
// --serve: wait with no extra display, and make one the viewer's size only while it is connected.
import AppKit
import CryptoKit
import IOKit.pwr_mgt
import ScreenCaptureKit
import ServiceManagement
import SystemConfiguration
import VideoToolbox
func setting(_ n: String) -> String? { arg(n) ?? UserDefaults.standard.string(forKey: n) }
let opened = CommandLine.arguments.count == 1, serving = flag("serve") || opened
if let log = opened ? setting("log") : arg("log") { freopen(log, "a", stdout); freopen(log, "a", stderr) }
setvbuf(stdout, nil, _IOLBF, 0)
if opened, Installed.isRelease, Installed.needsMoving { Installed.askToMove(); exit(0) }
if opened, let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != getpid() }) { exit(0) }
let home = (setting("key") as NSString?)?.deletingLastPathComponent ?? NSHomeDirectory() + "/.config/mac-screen-sharing"
func saveSecret(_ d: Data, _ name: String) {
    try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard FileManager.default.createFile(atPath: home + "/" + name, contents: d, attributes: [.posixPermissions: 0o600]) else { stop("can't write in \(home)") }
}
func newPairing() { let c = Pairing.make(); saveSecret(Data(c.utf8), "pairing-code"); saveSecret(Pairing.key(c)!, "key") }
let firstRun = serving && arg("key") == nil && !FileManager.default.fileExists(atPath: home + "/key")
if firstRun { newPairing() }
var key = sharedKey(setting("key")); let port = setting("port").flatMap { UInt16($0) } ?? 60003, mbps = setting("mbps").flatMap { Int($0) } ?? (serving ? 25 : 60), testing = flag("test-square"), selftest = flag("selftest")
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if !testing { // macOS shows its own prompts; both can be taken back in System Settings
    let see = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
    let act = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    print("screen recording: \(see ? "allowed" : "NOT ALLOWED YET"), control: \(act ? "allowed" : "NOT ALLOWED YET")")
}

var virtualDisplay: CGVirtualDisplay?
var display = CGMainDisplayID(), hz = 60
/// A display with no monitor. Points; drawn at 2x.
func makeDisplay(_ w: UInt32, _ h: UInt32, _ rate: UInt32, tries: Int) -> Bool {
    let d = CGVirtualDisplayDescriptor()
    d.name = "Fast Screen Sharing"; d.maxPixelsWide = w * 2; d.maxPixelsHigh = h * 2
    d.sizeInMillimeters = CGSize(width: 300, height: 300 * Double(h) / Double(w)); d.productID = 0x5353; d.vendorID = 0x5353; d.queue = .main
    let s = CGVirtualDisplaySettings()
    s.hiDPI = 1; s.modes = [CGVirtualDisplayMode(width: w, height: h, refreshRate: Double(rate))!]
    // A display outlives its process for a while if that was killed, and its serial number stays taken, so
    // take the next of a few. Never a random one: macOS keeps a colour profile for every number it has seen.
    for i in 0..<tries { d.serialNum = UInt32(1 + i % 8); if let v = CGVirtualDisplay(descriptor: d), v.displayID != 0, v.apply(s) { virtualDisplay = v; display = v.displayID; hz = Int(rate); return true }; usleep(250_000) }
    return false
}
/// Makes the virtual display the main one, with the real monitors showing the same thing. Lasts only as
/// long as this process, so macOS puts the monitors back even after a crash.
func takeOver(_ tries: Int = 30) {
    let mine = display
    guard mine != 0, virtualDisplay?.displayID == mine else { return } // gone or replaced meanwhile
    var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0, c: CGDisplayConfigRef?
    CGGetOnlineDisplayList(16, &ids, &n)
    var e = CGError.failure
    if ids.prefix(Int(n)).contains(mine), CGBeginDisplayConfiguration(&c) == .success {
        CGConfigureDisplayOrigin(c, mine, 0, 0)
        for id in ids.prefix(Int(n)) where id != mine { CGConfigureDisplayMirrorOfDisplay(c, id, mine) }
        e = CGCompleteDisplayConfiguration(c, .forAppOnly)
    }
    if e == .success, CGMainDisplayID() == mine { print("the shared display is the main one"); return }
    // The last connection's display can still be on its way out, and macOS refuses changes until it's gone.
    if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { takeOver(tries - 1) } } else { print("the shared display is NOT the main one (\(e.rawValue))") }
}
func giveBack() { virtualDisplay = nil; CGRestorePermanentDisplayConfiguration(); display = CGMainDisplayID(); print("displays put back") }
if let v = arg("virtual") {
    let n = v.split(whereSeparator: { "x@".contains($0) }).map { UInt32($0)! }
    guard makeDisplay(n[0], n[1], n[2], tries: 40) else { stop("macOS refused the virtual display") }
}

var userActivity = IOPMAssertionID(0)
// Without this macOS treats the sender as an idle background app and slows it down.
var activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "waiting for a viewer"), screenKeptOn = false
func keepScreenOn(_ on: Bool) {
    guard on != screenKeptOn else { return }
    let old = activity; screenKeptOn = on
    activity = ProcessInfo.processInfo.beginActivity(options: on ? [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled] : .userInitiatedAllowingIdleSystemSleep, reason: on ? "sending the screen" : "waiting for a viewer")
    ProcessInfo.processInfo.endActivity(old); if !on, userActivity != 0 { IOPMAssertionRelease(userActivity); userActivity = 0 }; print(on ? "keeping the screen on" : "the screen may sleep")
}
if !serving { keepScreenOn(true) }
func wakeScreen() { IOPMAssertionDeclareUserActivity("a viewer connected" as CFString, kIOPMUserActiveLocal, &userActivity) }

final class Host: NSObject, SCStreamOutput, SCStreamDelegate {
    let udp = UDP(), lock = NSLock(), encodeQ = DispatchQueue(label: "encode", qos: .userInteractive), sendQ = DispatchQueue(label: "send", qos: .userInteractive)
    // Everything big goes through sendQ at a speed that drops when the link overflows and climbs back when it doesn't.
    var repaired: [UInt64: Double] = [:], newestKey: UInt32 = 0, linkRate = 240.0, credit = 48_000.0, creditAt = 0.0, waiting = 0, held = 0
    func paced(_ all: [Data]) {
        for p in all {
            while true {
                let t = nowMS(); credit = min(48_000, credit + (t - creditAt) * linkRate * 125); creditAt = t
                if credit >= Double(p.count) { break }
                usleep(useconds_t(max(50, (Double(p.count) - credit) / (linkRate * 125) * 1000))) // bytes over bytes per ms
            }
            credit -= Double(p.count); pacedBytes += p.count; send(p)
        }
    }
    /// `now` is the share lost in the last fifth of a second. Ordinary bad Wi-Fi loses a few percent; an overflowing queue loses far more.
    /// The rule is in ../pace (Blood), where it is tested against simulated links.
    func adapt(_ now: Double) {
        let t = nowMS(), sent = Double(pacedBytes) / 125 / max(20, t - pacedAt); pacedBytes = 0; pacedAt = t // Mbps
        linkRate = pace_step(&pace, now, min(sent, 1000)); if now > 0.12 { badReports += 1 }; slowest = min(slowest, linkRate)
    }
    /// Sets the picture's quality from how backed up the link is and what gets through, in Mbps.
    func follow(_ late: Double, _ got: Double) {
        let v = pace_quality(&pace, late, got, max(1, extra)); linkRate = pace.rate; backedUp = max(backedUp, late); poorest = min(poorest, v)
        if abs(v - video) > video * 0.04 || (v == Double(mbps) && video != v) { video = v; encodeQ.async { self.setQuality() } }
    }
    func setQuality() { if let s = session { VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: Int(video * 1_000_000) as CFNumber) } }
    var video = Double(mbps), extra = 1.1, backedUp = 0.0, poorest = 1000.0
    var pace = { var p = pace_Pace(); pace_start(&p, Double(mbps)); return p }(), pacedBytes = 0, pacedAt = 0.0, badReports = 0, slowest = 240.0
    var coming: Sealer?, keyTurn = 0, closed = false
    var peer: sockaddr_in?, sealer: Sealer?, heard = 0.0, hellos: [Data: Double] = [:]
    var session: VTCompressionSession?, stream: SCStream?, lastPicture: CVPixelBuffer?
    var frame: UInt32 = 0, sentPackets: [UInt32: [Data]] = [:], wantKey = true
    var applied: UInt32 = 0, down = Set<UInt16>(), buttons: UInt8 = 0, clicks = 1
    var pointer = CGPoint(x: 0.5, y: flag("move") ? 0.8 : 0.5)
    var loss = 0.0, tick = 0, settle = Stage(), toCapture = Stage(), toEncode = Stage(), size = Stage(), count = 0, resent = 0

    func begin() {
        udp.bind(UDP.address(setting("bind") ?? (serving ? "0.0.0.0" : "127.0.0.1"), port))
        Thread { while true { if let (p, from) = self.udp.receive() { autoreleasepool { self.got(p, from) } } } }.start()
    }
    func send(_ m: Data) { lock.lock(); let s = sealer, p = peer; lock.unlock(); if let s, let p { udp.send(s.seal(m), p) } }

    func got(_ p: Data, _ from: sockaddr_in) {
        if p.first == 1 {
            lock.lock(); let shared = key, turn = keyTurn, shut = closed; lock.unlock()
            guard !shut, from.isPrivate, p.count == 73, let body = Hello.check(p, shared) else { return }
            var r = Reader(body.suffix(8)); let age = abs(Date().timeIntervalSince1970 - Double(r.u64()!))
            hellos = hellos.filter { nowMS() - $0.value < 300_000 }
            guard age < 90, hellos[body] == nil else { return } // stale or replayed
            hellos[body] = nowMS()
            let me = Curve25519.KeyAgreement.PrivateKey(), reply = Hello.host(me, answering: p, shared)
            guard let s = Hello.keys(me, Data(body.dropFirst().prefix(32)), p, reply, shared, isHost: true) else { return }
            lock.lock(); let good = turn == keyTurn && !closed; if good { coming = s }; lock.unlock()
            if good { udp.send(reply, from) }
            return
        }
        lock.lock(); let s = sealer, new = coming; lock.unlock()
        var opened = s?.open(p)
        if opened == nil, let new, let first = new.open(p) {
            releaseAll()
            lock.lock(); guard coming === new else { lock.unlock(); return }; coming = nil; peer = from; sealer = new; heard = nowMS(); wantKey = true; applied = 0; sentPackets = [:]; loss = 0.05 /* until the viewer says; the first picture is the worst one to lose part of */; sceneOn = false; restX = 0; restY = 0; lock.unlock(); sendQ.async { pace_start(&self.pace, Double(mbps)); self.linkRate = 240; self.video = Double(mbps); self.encodeQ.async { self.setQuality() } }
            DispatchQueue.main.async { self.matchScreenToViewer(); self.cursorSeed = -1; self.clip.reset(offer: false) } // a new viewer needs the pointer again
            print("viewer connected")
            if !serving { DispatchQueue.main.async { self.stream == nil ? self.capture() : self.again() } } // serving waits for the size
            opened = first
        }
        guard let m = opened else { return }
        lock.lock(); heard = nowMS(); peer = from; lock.unlock()
        var r = Reader(m)
        switch r.u8() {
        case 20: input(&r)
        case 21:
            guard let f = r.u32() else { return }
            lock.lock(); let have = sentPackets[f]; lock.unlock()
            guard let have else { return }
            var want: [Int] = []; while let i = r.u16() { if i < have.count { want.append(i) } }
            sendQ.async {
                let t = nowMS()
                if self.repaired.count > 5000 { self.repaired = self.repaired.filter { t - $0.value < 15 } }
                guard f >= self.newestKey else { return } // a later full picture replaces it
                let again = want.filter { t - (self.repaired[UInt64(f) << 16 | UInt64($0)] ?? 0) > 15 }
                self.paced(again.map { have[$0] }); self.resent += again.count
                for i in again { self.repaired[UInt64(f) << 16 | UInt64(i)] = nowMS() }
            }
        case 24: guard let t = r.u64() else { return }; var w = Writer(); w.u8(25); w.u64(t); w.u64(UInt64(nowMS() * 1000)); send(w.d)
        case 26: if let p = r.u16() { loss = Double(min(p, 500)) / 1000; if let now = r.u16() { let late = r.u16(), got = r.u16(); sendQ.async { self.adapt(Double(now) / 1000); if let late, let got { self.follow(Double(late), Double(got) / 100) } } } }
        case 22: lock.lock(); wantKey = true; lock.unlock(); again()
        case 27: // the viewer's screen, repeated until a picture arrives
            guard serving, let w = r.u16(), let h = r.u16(), let rate = r.u8(), (640...3840).contains(w), (400...2400).contains(h), (30...120).contains(rate) else { return }
            DispatchQueue.main.async { self.open(UInt32(w), UInt32(h), UInt32(rate)) }
        case 29: if let id = r.u32() { DispatchQueue.main.async { if id == self.cursorID { self.cursorDone = true } } }
        case 30: if !testing { DispatchQueue.main.async { self.clip.arrived(&r) } }
        case 31: DispatchQueue.main.async { self.clip.answered(&r) }
        case 34: lock.lock(); sceneOn = true; lock.unlock()
        case 28: DispatchQueue.main.async { self.leave("viewer left") }
        default: break
        }
    }

    // Unacknowledged input is repeated in every packet, so one lost packet never loses a key.
    func input(_ r: inout Reader) {
        while let n = r.u32(), let kind = r.u8(), let a = r.f32(), let b = r.f32(), let c = r.u32() {
            guard n > applied else { continue }
            applied = n
            if a.isFinite, b.isFinite { apply(kind, a, b, c) }
        }
        var w = Writer(); w.u8(12); w.u32(applied); w.u64(UInt64(nowMS() * 1000)); send(w.d)
    }
    let source = CGEventSource(stateID: .hidSystemState)
    let inputLock = NSRecursiveLock()
    // macOS fills in the held keys from what has already taken effect. Keys that arrive together are too quick for it: a letter
    // right behind Shift came out small, and one right behind a release left the key stuck down. So every event says it itself.
    static let modifiers: [UInt16: UInt64] = [56: 0x20002, 60: 0x20004, 59: 0x40001, 62: 0x42000, 58: 0x80020, 61: 0x80040, 55: 0x100008, 54: 0x100010]
    static let anyModifier = modifiers.values.reduce(0, |)
    var holding: UInt64 = 0 // changed holding both inputLock and scrollLock, so either is enough to read it
    func post(_ e: CGEvent?) {
        guard let e else { return }
        e.flags = CGEventFlags(rawValue: e.flags.rawValue & ~Self.anyModifier | holding); e.post(tap: .cghidEventTap)
    }
    func apply(_ kind: UInt8, _ a: Float, _ b: Float, _ c: UInt32) {
        inputLock.lock(); defer { inputLock.unlock() }
        if kind <= 2 { pointer = CGPoint(x: Double(min(max(a, 0), 1)), y: Double(min(max(b, 0), 1))) }
        let code = UInt16(truncatingIfNeeded: c)
        if kind != 0, kind != 5, !testing { scrollLock.lock(); scroll(1); scrollLock.unlock() } // a click or key must land after the scrolls before it
        if kind == 3 || kind == 4 {
            if kind == 3 { down.insert(code) } else { down.remove(code) }
            scrollLock.lock(); holding = down.reduce(0) { $0 | (Self.modifiers[$1] ?? 0) }; scrollLock.unlock()
        }
        if flag("log-input"), kind != 0 { print("input \(kind) \(c & 0xff) x\(c >> 8) at \(Int(a * 1000)),\(Int(b * 1000)) holding \(String(holding, radix: 16))") }
        if testing { return } // the test never touches this Mac's own pointer or keys
        let r = CGDisplayBounds(display), at = CGPoint(x: r.minX + pointer.x * (r.width - 1), y: r.minY + pointer.y * (r.height - 1))
        func mouse(_ t: CGEventType, _ b: CGMouseButton) { let e = CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: at, mouseButton: b); if t != .mouseMoved { e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks)) }; post(e) }
        switch kind {
        case 0: buttons & 1 != 0 ? mouse(.leftMouseDragged, .left) : buttons & 2 != 0 ? mouse(.rightMouseDragged, .right) : buttons & 4 != 0 ? mouse(.otherMouseDragged, .center) : mouse(.mouseMoved, .left)
        case 1, 2:
            let b = min(c & 0xff, 2), bit = UInt8(1 << b); clicks = max(1, min(3, Int(c >> 8)))
            if kind == 1 { buttons |= bit } else { buttons &= ~bit }
            mouse([[.leftMouseUp, .rightMouseUp, .otherMouseUp], [.leftMouseDown, .rightMouseDown, .otherMouseDown]][kind == 1 ? 1 : 0][Int(b)], [.left, .right, .center][Int(b)])
        case 3, 4: post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: kind == 3))
        case 5: // whole points only, so carry the fraction to the next one
            // Scrolls held up on the way arrive all at once. Do the first now and the rest over the next few moments, or the page leaps.
            scrollLock.lock(); defer { scrollLock.unlock() }
            restX += Double(max(-4000, min(4000, a))); restY += Double(max(-4000, min(4000, b)))
            if flag("leap") || !easing && nowMS() - scrolledAt > 3 { scroll(1) } else if !easing { easing = true; ease() }
        default: break
        }
    }
    let scrollLock = NSLock(), scrollQ = DispatchQueue(label: "scroll", qos: .userInteractive); var easing = false, scrolledAt = 0.0
    /// Scrolls by this part of what is owed, in whole points. Holding scrollLock.
    func scroll(_ part: Double) {
        func take(_ rest: inout Double) -> Double { let all = rest.rounded(.towardZero), n = part >= 1 ? all : (all * part).rounded(.awayFromZero); rest -= n; return n }
        let x = take(&restX), y = take(&restY); scrolledAt = nowMS()
        if x != 0 || y != 0 { post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0)) }
    }
    func ease() {
        scrollQ.asyncAfter(deadline: .now() + .milliseconds(8)) {
            self.scrollLock.lock(); defer { self.scrollLock.unlock() }
            self.scroll(0.3); if abs(self.restX) >= 1 || abs(self.restY) >= 1 { self.ease() } else { self.easing = false }
        }
    }
    func releaseAll() { inputLock.lock(); defer { inputLock.unlock() }; for k in down { apply(4, 0, 0, UInt32(k)) }; if buttons & 1 != 0 { apply(2, Float(pointer.x), Float(pointer.y), 0) }; if buttons & 2 != 0 { apply(2, Float(pointer.x), Float(pointer.y), 1) }; if buttons & 4 != 0 { apply(2, Float(pointer.x), Float(pointer.y), 2) } }

    var shape = [UInt32](), opening = false, failures = 0, retryAt = 0.0
    func failed(_ why: String) {
        print("can't capture the screen: \(why)"); opening = false
        guard serving else { return }
        failures += 1; retryAt = nowMS() + min(30_000, 1000 * pow(2, Double(failures - 1)))
        stream?.stopCapture { _ in }; stream = nil
        if !shape.isEmpty { shape = []; giveBack() }
    }
    var wakingSince: Double?
    func matchScreenToViewer() { lock.lock(); let on = sealer != nil; lock.unlock(); keepScreenOn(on || !serving) }
    func stillWaking() -> Bool {
        guard CGDisplayIsAsleep(CGMainDisplayID()) != 0 else { if let t = wakingSince { print("the screen woke after \(Int(nowMS() - t)) ms"); wakingSince = nil }; return false }
        if wakingSince == nil { wakingSince = nowMS(); print("waking the screen"); wakeScreen() }
        guard nowMS() - wakingSince! >= 2000 else { return true }
        print("the screen didn't wake, going on without it"); wakingSince = nil; return false
    }
    func open(_ w: UInt32, _ h: UInt32, _ rate: UInt32) { // main thread
        if opening { return }
        if shape == [w, h, rate], stream != nil { return }
        guard nowMS() >= retryAt, !stillWaking() else { return }
        guard CGPreflightScreenCaptureAccess() else { failed("Screen Recording isn't allowed yet"); return }
        opening = true; stream?.stopCapture { _ in }; stream = nil
        if virtualDisplay != nil { virtualDisplay = nil }
        guard makeDisplay(w, h, rate, tries: 4) else { print("macOS refused the display"); giveBack(); failed("no display"); return }
        shape = [w, h, rate]
        takeOver()
        if session != nil { let old = session!; session = nil; encodeQ.async { VTCompressionSessionInvalidate(old) } }
        lock.lock(); wantKey = true; lock.unlock()
        capture()
    }
    func leave(_ why: String) { // main thread
        lock.lock(); let had = sealer != nil; sealer = nil; coming = nil; peer = nil; lock.unlock()
        if had { print(why) }
        wakingSince = nil; matchScreenToViewer()
        releaseAll(); stream?.stopCapture { _ in }; stream = nil
        if serving, !shape.isEmpty { shape = []; opening = false; encodeQ.sync { lastPicture = nil }; giveBack() }
    }
    // The pointer isn't in the picture: the viewer draws it itself, at once, in the shape this Mac wants.
    // Experiment: tells the viewer what scrolls under the pointer. Only for a viewer that asks (message 34).
    let sceneQ = DispatchQueue(label: "scene", qos: .userInitiated), scene = Scene(); var sceneOn = false, sceneSaid = ""
    func sceneTick() {
        lock.lock(); let on = sealer != nil && sceneOn; lock.unlock(); guard on, stream != nil else { return }
        let r = CGDisplayBounds(display), at = CGPoint(x: r.minX + pointer.x * (r.width - 1), y: r.minY + pointer.y * (r.height - 1))
        sceneQ.async {
            let t = nowMS(), (a, path) = self.scene.area(at: at), took = nowMS() - t
            if path != self.sceneSaid { self.sceneSaid = path; print("scene: \(path.prefix(400)), \(String(format: "%.1f", took)) ms") }
            var w = Writer(); w.u8(33); w.u8(a == nil ? 0 : a!.exact ? 2 : 1)
            let f = a?.frame ?? .zero; for v in [(f.minX - r.minX) / r.width, (f.minY - r.minY) / r.height, f.width / r.width, f.height / r.height, a?.offset ?? 0, a?.most ?? 0, took, Double(CGDisplayCopyDisplayMode(display)?.pixelWidth ?? 0) / r.width] { w.f32(Float(v)) }
            self.send(w.d)
        }
    }
    var restX = 0.0, restY = 0.0
    var cursorID: UInt32 = 0, cursorDone = true, cursorPieces: [Data] = [], cursorSeed: Int32 = -1, cursorAt = 0.0
    let seed = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSCurrentCursorSeed").map { unsafeBitCast($0, to: (@convention(c) () -> Int32).self) }
    lazy var clip = Clip(.general) { [unowned self] in self.send($0) }
    let soundQ = DispatchQueue(label: "sound", qos: .userInteractive); lazy var sound = SoundOut { [unowned self] in self.send($0) }
    func shareTick() { lock.lock(); let on = sealer != nil; lock.unlock(); if on, stream != nil { clip.tick() } }
    func cursorTick() { // main thread, 60 times a second
        lock.lock(); let on = sealer != nil; lock.unlock()
        guard on, stream != nil else { cursorSeed = -1; return }
        let now = seed?() ?? Int32(truncatingIfNeeded: Int(nowMS() / 250))
        if now != cursorSeed, let c = NSCursor.currentSystem {
            cursorSeed = now
            var box = CGRect(origin: .zero, size: c.image.size); let size = box.size
            guard size.width > 0, size.width <= 512, size.height <= 512, let img = c.image.cgImage(forProposedRect: &box, context: nil, hints: [.ctm: AffineTransform(scale: 2)]),
                  let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]), png.count < 250_000 else { return }
            cursorID += 1; cursorDone = false; cursorAt = 0
            let n = (png.count + 999) / 1000
            cursorPieces = (0..<n).map { i in var w = Writer(); w.u8(14); w.u32(cursorID); w.u8(UInt8(i)); w.u8(UInt8(n)); for v in [c.hotSpot.x, c.hotSpot.y, size.width, size.height] { w.f32(Float(v)) }; w.d.append(png[(i * 1000)..<min((i + 1) * 1000, png.count)]); return w.d }
        }
        if !cursorDone, nowMS() - cursorAt > 60 { cursorAt = nowMS(); let p = cursorPieces; sendQ.async { self.paced(p) } }
    }
    func tidy() {
        lock.lock(); let gone = sealer != nil && nowMS() - heard > 5000; lock.unlock()
        if gone { leave("viewer gone") }
        matchScreenToViewer()
        if count > 0 { print((flag("settle") ? "settle \(settle.text) ms, " : "") + "sent \(count) fps, capture \(toCapture.text) ms, encode \(toEncode.text) ms, \(size.text) KB, \(udp.bytes / 125_000) Mbps, refused \(udp.refused) (\(udp.lastError)), resent \(resent), limit \(Int(linkRate)) Mbps (lowest \(Int(slowest)), bad \(badReports)), picture \(Int(video)) Mbps (lowest \(Int(poorest))), link late \(Int(backedUp)) ms, skipped \(held)" + (testing ? ", square drew \(ticks)" : "")); ticks = 0; count = 0; udp.bytes = 0; slowest = linkRate; poorest = video; backedUp = 0; if selftest { toEncode = Stage(); settle = Stage() } }
    }

    func capture(_ tries: Int = 20) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, err in
            guard let d = content?.displays.first(where: { $0.displayID == display }) else {
                if err == nil, tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.capture(tries - 1) }; return } // a new display takes a moment to be listed
                DispatchQueue.main.async { self.failed(err?.localizedDescription ?? "display not listed") }; return
            }
            guard let mode = CGDisplayCopyDisplayMode(display) else { DispatchQueue.main.async { self.failed("the display went away") }; return }
            let c = SCStreamConfiguration()
            c.width = mode.pixelWidth; c.height = mode.pixelHeight; c.pixelFormat = ["420": kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, "xf44": kCVPixelFormatType_444YpCbCr10BiPlanarFullRange][arg("format") ?? ""] ?? kCVPixelFormatType_32BGRA
            c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(hz * 2)); c.queueDepth = 4; c.showsCursor = false
            if !testing { c.capturesAudio = true; c.sampleRate = 48000; c.channelCount = 2; c.excludesCurrentProcessAudio = true }
            if !flag("native-color") { c.colorSpaceName = CGColorSpace.sRGB }
            print("display \(c.width)x\(c.height) at \(mode.refreshRate) Hz")
            self.encoder(c.width, c.height)
            let s = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: c, delegate: self)
            try? s.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.encodeQ)
            if !testing { try? s.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.soundQ) }
            s.startCapture { e in DispatchQueue.main.async { if let e { self.failed(e.localizedDescription) } else { self.failures = 0 } } }
            DispatchQueue.main.async { if serving, self.shape.isEmpty { s.stopCapture { _ in } } else { self.stream = s }; self.opening = false }
        }
    }
    func stream(_ s: SCStream, didStopWithError e: Error) { print("capture stopped: \(e.localizedDescription)"); DispatchQueue.main.async { self.stream = nil } }
    func encoder(_ w: Int, _ h: Int) {
        var s: VTCompressionSession?
        let st = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_HEVC, encoderSpecification: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard st == 0, let s else { stop("no hardware encoder (\(st))") }
        // Real-time mode is off on purpose. With it on, an M4's encoder goes from 13 to 23 ms a frame after
        // 5 to 10 seconds of light work and stays there; with it off it held 11 ms in every run.
        for (k, v) in [(kVTCompressionPropertyKey_RealTime, flag("realtime")), (kVTCompressionPropertyKey_AllowFrameReordering, false), (kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, true),
                       (kVTCompressionPropertyKey_ExpectedFrameRate, Int(arg("expect") ?? "") ?? hz), (kVTCompressionPropertyKey_AverageBitRate, Int(video * 1_000_000)), (kVTCompressionPropertyKey_MaxKeyFrameInterval, 1_000_000),
                       (kVTCompressionPropertyKey_ProfileLevel, "HEVC_Main444_AutoLevel")] as [(CFString, Any)] {
            let r = VTSessionSetProperty(s, key: k, value: v as CFTypeRef); if r != 0 { print("encoder refused \(k): \(r)") }
        }
        VTCompressionSessionPrepareToEncodeFrames(s); session = s
    }
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio {
            try? b.withAudioBufferList { list, _ in
                guard list.count > 0, let l = list[0].mData else { return }
                let r = list.count > 1 ? list[1].mData ?? l : l
                sound.add(l.assumingMemoryBound(to: Float.self), r.assumingMemoryBound(to: Float.self), Int(list[0].mDataByteSize) / 4)
            }
            return
        }
        guard type == .screen else { return }
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue, let px = b.imageBuffer else { return }
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
        let shown = Double(info[.displayTime] as? UInt64 ?? mach_absolute_time()) * Double(tb.numer) / Double(tb.denom) / 1e6
        toCapture.add(nowMS() - shown)
        lastPicture = px; pictures += 1
        encode(px)
        if video < Double(mbps) * 0.95 { polish(pictures, 10) }
    }
    /// macOS sends nothing while the screen is still, so a picture sent in low quality would stay that way. Send it again a few times, better each time.
    /// Goes by number and never holds on to the picture: macOS has only four to give, and stops capturing when they are all kept.
    func polish(_ number: Int, _ more: Int) {
        encodeQ.asyncAfter(deadline: .now() + .milliseconds(100)) { if more > 0, self.pictures == number { self.again(); self.polish(number, more - 1) } }
    }
    var pictures = 0
    func again() { encodeQ.async { if let p = self.lastPicture { self.encode(p) } } } // a still screen sends no new pictures by itself
    func encode(_ px: CVPixelBuffer) {
        guard let session else { return }
        let t0 = nowMS()
        lock.lock(); let live = sealer != nil || selftest, full = Double(waiting) > linkRate * 125 * 20, k = wantKey; if !full { wantKey = false }; lock.unlock()
        guard live else { return }
        if full { // over 20 ms is already waiting to go out: skip this picture and send a fresher one soon
            held += 1; encodeQ.asyncAfter(deadline: .now() + .milliseconds(6)) { if self.lastPicture === px { self.encode(px) } }
            return
        }
        tick += 1
        if flag("settle") { CVPixelBufferLockBaseAddress(px, .readOnly); CVPixelBufferUnlockBaseAddress(px, .readOnly); settle.add(nowMS() - t0) } // wait until the picture is really drawn
        let t = nowMS()
        VTCompressionSessionEncodeFrame(session, imageBuffer: px, presentationTimeStamp: flag("even-times") ? CMTime(value: CMTimeValue(tick), timescale: CMTimeScale(hz)) : CMTime(value: CMTimeValue(t * 1000), timescale: 1_000_000), duration: .invalid,
            frameProperties: k ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil) { st, _, out in
            guard st == 0, let out else { self.lock.lock(); self.wantKey = true; self.lock.unlock(); return }
            self.toEncode.add(nowMS() - t); self.ship(out, t)
        }
    }
    func ship(_ s: CMSampleBuffer, _ t: Double) {
        let a = (CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: false) as? [[CFString: Any]])?.first
        let isKey = !(a?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        guard let block = s.dataBuffer else { return }
        var body = Writer()
        if isKey, let f = s.formatDescription {
            var n = 0; CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(f, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &n, nalUnitHeaderLengthOut: nil)
            body.u8(UInt8(n))
            for i in 0..<n { var p: UnsafePointer<UInt8>?, z = 0; CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(f, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &z, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil); body.u16(z); body.d.append(p!, count: z) }
        } else { body.u8(0) }
        body.d.append((try? block.dataBytes()) ?? Data())
        let chunk = Spare.chunk, n = (body.d.count + chunk - 1) / chunk
        lock.lock(); frame += 1; let id = frame; lock.unlock()
        var all: [Data] = []; all.reserveCapacity(n)
        for i in 0..<n {
            var w = Writer(); w.d.reserveCapacity(chunk + 24)
            w.u8(10); w.u32(id); w.u16(i); w.u16(n); w.u8(isKey ? 1 : 0); w.u64(UInt64(t * 1000)); w.d.append(body.d[(i * chunk)..<min((i + 1) * chunk, body.d.count)])
            all.append(w.d)
        }
        lock.lock(); sentPackets[id] = all; if id > 120 { sentPackets[id - 120] = nil }; lock.unlock()
        // Spares follow the loss the viewer reports: about three times it, plus a little. None on a clean link.
        var spares: [Data] = []
        if loss > 0.002 {
            for b in stride(from: 0, to: n, by: Spare.block) {
                let part = body.d[(b * chunk)..<min((b + Spare.block) * chunk, body.d.count)], k = min(Spare.block, n - b)
                let m = min(Spare.most, Int((Double(k) * loss * 3).rounded(.up)) + 1)
                for (j, d) in Spare.make(part, m).enumerated() { var w = Writer(); w.u8(13); w.u32(id); w.u16(n); w.u8(isKey ? 1 : 0); w.u64(UInt64(t * 1000)); w.u16(b); w.u8(UInt8(j)); w.u16(body.d.count - (n - 1) * chunk); w.d.append(d); spares.append(w.d) }
            }
        }
        let out = all + spares, bytes = out.reduce(0) { $0 + $1.count }
        lock.lock(); waiting += bytes; lock.unlock()
        sendQ.async {
            if isKey { self.newestKey = id }; self.extra = self.extra * 0.98 + 0.02 * Double(bytes) / Double(max(1, body.d.count))
            self.paced(out)
            self.lock.lock(); self.waiting -= bytes; self.lock.unlock()
        }
        size.add(Double(body.d.count) / 1000); count += 1
        for wait in [6, 25, 80] { // tells the viewer what to expect if the last packets of a burst were lost
            sendQ.asyncAfter(deadline: .now() + .milliseconds(wait)) { if self.frame == id { var w = Writer(); w.u8(11); w.u32(id); w.u16(n); self.send(w.d) } }
        }
    }
}
let host = Host()
/// Fills the screen with noise for half of every two seconds: the hardest thing to send, for testing.
var flashWindow: NSWindow?, flashTimer: Timer?
func startFlash() {
    guard let screen = NSScreen.screens.first(where: { $0.localizedName == "Fast Screen Sharing" }) else { print("no display to flash"); return }
    let w = 756, h = 491, noise = (0..<(w * h * 4)).map { _ in UInt8.random(in: 0...255) }
    let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(noise) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    let win = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false; win.ignoresMouseEvents = true; win.setFrame(screen.frame, display: false)
    win.contentView!.wantsLayer = true; win.contentView!.layer!.contents = image; flashWindow = win
    flashTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in win.isVisible ? win.orderOut(nil) : win.orderFrontRegardless() }
}
if flag("flash") { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { startFlash() } }
func quit() -> Never { // give the display back before leaving
    host.releaseAll(); host.stream?.stopCapture { _ in }
    square?.win.orderOut(nil); if serving { host.leave("stopping") } else { virtualDisplay = nil }
    RunLoop.main.run(until: Date() + 0.4)
    print("stopped"); exit(0)
}

// The same square as bench/stimulus, on the virtual display, driven by the input the viewer sends.
var ticks = 0
final class Square: NSObject {
    let win: NSWindow, patch = CALayer(); var bits: [CALayer] = [], white: Bool?, n = 0, ticker: DispatchSourceTimer?
    init(_ screen: NSScreen) {
        let f = screen.frame, side = min(f.width, f.height) * 0.5
        win = NSWindow(contentRect: NSRect(x: f.midX - side / 2, y: f.midY - side / 2, width: side, height: side), styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        win.level = .screenSaver; win.backgroundColor = .gray
        let root = CALayer(); win.contentView!.wantsLayer = true; win.contentView!.layer = root
        patch.frame = CGRect(x: 0, y: side * 0.25, width: side, height: side * 0.75); root.addSublayer(patch)
        for i in 0..<8 { let l = CALayer(); l.frame = CGRect(x: side * CGFloat(i) / 8, y: 0, width: side / 8, height: side * 0.25); l.backgroundColor = .black; root.addSublayer(l); bits.append(l) }
        win.orderFrontRegardless()
        RunLoop.main.add(Timer(timeInterval: 0.001, repeats: true) { _ in let on = host.pointer.x > 0.5; if on != self.white { self.white = on; self.show { self.patch.backgroundColor = on ? .white : .black } } }, forMode: .common)
// A timer, not a display link: on a Mac whose monitor runs at 60, links tick at 60 even here.
        ticker = DispatchSource.makeTimerSource(queue: .main); ticker!.schedule(deadline: .now(), repeating: 1 / Double(hz), leeway: .microseconds(100)); ticker!.setEventHandler { self.tick() }; ticker!.resume()
    }
    func show(_ f: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); f(); CATransaction.commit(); CATransaction.flush() }
    @objc func tick() { guard host.pointer.y > 0.5 else { return }; n += 1; ticks += 1; let g = n ^ (n >> 1); show { for i in 0..<8 { bits[i].backgroundColor = g >> i & 1 == 1 ? .white : .black } } }
}
var square: Square?
DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
    if testing {
        func screen() -> NSScreen? { NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) == display } }
        let giveUp = nowMS() + 5000; while virtualDisplay != nil, screen() == nil, nowMS() < giveUp { RunLoop.main.run(until: Date() + 0.05) }
        guard virtualDisplay != nil, let s = screen() else { stop("the test needs --virtual") }; square = Square(s)
    }
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in host.tidy() }
    if !testing { let t = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in host.cursorTick() }; t.tolerance = 0.004; RunLoop.main.add(t, forMode: .common)
        RunLoop.main.add(Timer(timeInterval: 0.01, repeats: true) { _ in host.shareTick() }, forMode: .common)
        RunLoop.main.add(Timer(timeInterval: 0.1, repeats: true) { _ in host.sceneTick() }, forMode: .common) }
    if selftest { if flag("cursor-here") { let b = CGDisplayBounds(display); CGWarpMouseCursorPosition(CGPoint(x: b.midX + b.width / 5, y: b.midY + b.height / 4)) }
        if flag("no-square") { square?.win.orderOut(nil) }
        host.pointer.y = 0.8; host.capture(); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { host.toEncode = Stage() } } else { host.begin(); print("ready on port \(port)") }
}
if let s = arg("seconds").flatMap(Double.init) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { quit() } }
/// The only thing this app shows: a menu saying whether someone is connected, and the pairing code.
final class Menu: NSObject, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength), menu = NSMenu()
    override init() { super.init(); item.button?.image = NSImage(systemSymbolName: "display", accessibilityDescription: "Farside Host"); menu.delegate = self; item.menu = menu }
    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ t: String, _ a: Selector?) { let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; m.addItem(i) }
        host.lock.lock(); let on = host.sealer != nil, shut = host.closed; host.lock.unlock()
        add(on ? "Someone is viewing this Mac" : shut ? "Not allowing connections" : "Ready, nobody connected", nil)
        if shut { add("Allow Connections", #selector(allow)) }
        if on { add("Disconnect", #selector(cut)) }
        m.addItem(.separator())
        if !CGPreflightScreenCaptureAccess() { add("Allow Screen Recording\u{2026}", #selector(seeing)) }
        if !AXIsProcessTrusted() { add("Allow control of this Mac\u{2026}", #selector(acting)) }
        if FileManager.default.fileExists(atPath: home + "/pairing-code") { add("Show pairing code\u{2026}", #selector(show)) }
        add("New pairing code\u{2026}", #selector(renew))
        m.addItem(.separator())
        if Installed.isRelease { add("Open at Login", #selector(atLogin)); m.items.last!.state = SMAppService.mainApp.status == .enabled ? .on : .off }
        if let i = updates?.menuItem() { m.addItem(i) }
        add("Quit Farside Host", #selector(stopIt))
    }
    func say(_ title: String, _ text: String, _ buttons: [String]) -> Bool { let a = NSAlert(); a.messageText = title; a.informativeText = text; buttons.forEach { a.addButton(withTitle: $0) }; app.activate(ignoringOtherApps: true); return a.runModal() == .alertFirstButtonReturn }
    @objc func cut() {
        guard say("Disconnect and stop allowing connections?", "Nobody can connect to this Mac until you choose Allow Connections in this menu, or this app is started again.", ["Disconnect", "Cancel"]) else { return }
        host.lock.lock(); host.closed = true; host.lock.unlock(); host.leave("disconnected here")
    }
    @objc func allow() { host.lock.lock(); host.closed = false; host.lock.unlock() }
    @objc func seeing() { if !CGRequestScreenCaptureAccess() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) } }
    @objc func acting() { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) }
    var places: String {
        var at = [(SCDynamicStoreCopyLocalHostName(nil) as String?).map { $0 + ".local" } ?? "unknown"], list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return at[0] }
        defer { freeifaddrs(list) }
        for i in sequence(first: list!, next: { $0.pointee.ifa_next }) where i.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_INET) {
            let a = i.pointee.ifa_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            if UInt32(bigEndian: a.s_addr) >> 22 == 0x191 { at.append(String(cString: inet_ntoa(a)) + " (Tailscale)") }
        }
        return at.joined(separator: "\n")
    }
    @objc func show() { _ = say(String(decoding: FileManager.default.contents(atPath: home + "/pairing-code") ?? Data(), as: UTF8.self), "Type this pairing code in Farside on the Mac you want to connect from. Anyone who has it can see and control this Mac.\n\nThis Mac's address:\n\(places)", ["Done"]) }
    @objc func atLogin() {
        do { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } }
        catch { _ = say("That couldn't be changed", "Look for Farside Host in System Settings, General, Login Items.", ["OK"]) }
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
    @objc func renew() {
        guard say("Make a new pairing code?", "Every Mac paired with this one stops working until you type the new code there.", ["Make New Code", "Cancel"]) else { return }
        newPairing(); let fresh = sharedKey()
        host.lock.lock(); key = fresh; host.keyTurn += 1; host.lock.unlock(); host.leave("new pairing code"); show()
    }
    @objc func stopIt() { quit() }
}
let menu: Menu? = serving ? Menu() : nil
let updates: Updates? = serving && Installed.isRelease ? Updates { host.lock.lock(); defer { host.lock.unlock() }; return host.sealer == nil && !host.closed } : nil
if firstRun { RunLoop.main.add(Timer(timeInterval: 0.5, repeats: false) { _ in menu?.show() }, forMode: .default) }
signal(SIGTERM, SIG_IGN)
let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
term.setEventHandler { quit() }
term.resume()
app.run()
