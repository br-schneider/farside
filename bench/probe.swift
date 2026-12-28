// Runs on this Mac beside any screen sharing app. Moves the pointer inside its window and times how
// long the stimulus on the remote Mac takes to change on this screen, using macOS screen capture.
// It knows nothing about the app, so every app is scored the same way. Never types.
// It clicks once in the middle so the app takes the pointer; run.sh first makes sure the square is there
// to receive it. usage: probe PID [TRIALS] [HZ]
import AppKit
import ScreenCaptureKit
let pid = pid_t(CommandLine.arguments[1])!, trials = Int(CommandLine.arguments.dropFirst(2).first ?? "50")!
func say(_ s: String) { print(s); fflush(stdout) }
func die(_ s: String) -> Never { say("STOPPED: " + s); exit(1) }
var base = mach_timebase_info_data_t(); mach_timebase_info(&base)
func ms(_ t: UInt64) -> Double { Double(t) * Double(base.numer) / Double(base.denom) / 1e6 }

final class Eye: NSObject, SCStreamOutput {
    let lock = NSLock()
    var points: [(Double, Double)] = []          // where to sample, 0...1
    var seen: [(Double, [Bool])] = []            // display time in ms, bright or dark
    var gray: [UInt8] = [], gw = 0, gh = 0, calibrating = true
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue, let at = info[.displayTime] as? UInt64, let px = b.imageBuffer else { return }
        CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        let p = CVPixelBufferGetBaseAddress(px)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(px)
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px)
        lock.lock(); defer { lock.unlock() }
        if calibrating {
            gw = w; gh = h
            if gray.count != w * h { gray = [UInt8](repeating: 0, count: w * h) }
            for y in 0..<h { for x in 0..<w { gray[y * w + x] = p[y * row + x * 4 + 1] } }
        }
        seen.append((ms(at), points.map { p[Int($0.1 * Double(h)) * row + Int($0.0 * Double(w)) * 4 + 1] > 127 }))
    }
}
let eye = Eye()
func locked<T>(_ f: () -> T) -> T { eye.lock.lock(); defer { eye.lock.unlock() }; return f() }

let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
guard let window = content.windows.filter({ $0.owningApplication?.processID == pid && $0.windowLayer == 0 }).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { die("no window for that process") }
let f = window.frame, conf = SCStreamConfiguration()
conf.width = Int(f.width); conf.height = Int(f.height); conf.showsCursor = false; conf.queueDepth = 8
conf.minimumFrameInterval = CMTime(value: 1, timescale: 240); conf.pixelFormat = kCVPixelFormatType_32BGRA
if #available(macOS 14.0, *) { conf.ignoreShadowsSingleWindow = true }
let ax = AXUIElementCreateApplication(pid)
AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
try await Task.sleep(for: .milliseconds(900))
// Who would receive a click there. Asked through Accessibility, because the window list also holds
// see-through layers such as the Dock's.
func receiver(_ p: CGPoint) -> pid_t {
    var e: AXUIElement?, owner: pid_t = 0
    if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &e) == .success, let e { AXUIElementGetPid(e, &owner) }
    return owner
}
let middle = CGPoint(x: f.midX, y: f.minY + f.height * 0.42)
for _ in 0..<16 where receiver(middle) != pid { AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute as CFString, kCFBooleanTrue); try await Task.sleep(for: .milliseconds(500)) }
guard receiver(middle) == pid else { die("another app is covering the window (\(NSRunningApplication(processIdentifier: receiver(middle))?.localizedName ?? "unknown")), so nothing was clicked") }
let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: conf, delegate: nil)
try stream.addStreamOutput(eye, type: .screen, sampleHandlerQueue: DispatchQueue(label: "eye", qos: .userInteractive))
try await stream.startCapture()

var last = CGPoint.zero
let home = CGEvent(source: nil)!.location
func go(_ x: Double, _ y: Double) -> Double {
    let here = CGEvent(source: nil)!.location
    if last != .zero && hypot(here.x - last.x, here.y - last.y) > 3 { die("the mouse was moved by hand; run it again and leave it alone") }
    last = CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y)
    let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: last, mouseButton: .left)!
    let t = mach_absolute_time(); e.post(tap: .cghidEventTap); return ms(t)
}
func rest(_ s: Double) async throws { try await Task.sleep(for: .seconds(s)) }
func pick(_ v: [Double], _ q: Double) -> Double { v.isEmpty ? .nan : v.sorted()[min(v.count - 1, Int(Double(v.count) * q))] }

// Find the square: whatever is dark with the pointer left of centre and bright with it right.
_ = go(0.5, 0.42); try await rest(0.3)
for type in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: last, mouseButton: .left)!.post(tap: .cghidEventTap); try await rest(0.05) }
try await rest(0.5)
_ = go(0.46, 0.42); try await rest(0.5); _ = go(0.45, 0.42); try await rest(1.2)
let dark = locked { eye.gray }
_ = go(0.55, 0.42); try await rest(1.2)
let (bright, w, h) = locked { (eye.gray, eye.gw, eye.gh) }
guard dark.count == bright.count, w > 0 else { die("no picture from that window") }
var x0 = w, x1 = 0, y0 = h, y1 = 0
for y in 0..<h {
    var run = 0
    for x in 0..<w where dark[y * w + x] < 80 && bright[y * w + x] > 175 { run += 1 }
    if run > w / 12 { y0 = min(y0, y); y1 = max(y1, y); for x in 0..<w where dark[y * w + x] < 80 && bright[y * w + x] > 175 { x0 = min(x0, x); x1 = max(x1, x) } }
}
if x1 - x0 <= 40 { let d = zip(dark, bright).map { abs(Int($0) - Int($1)) }; say("pixels that changed: \(d.filter { $0 > 60 }.count) of \(d.count); middle went \(dark[h * 2 / 5 * w + w / 2]) to \(bright[h * 2 / 5 * w + w / 2])") }
guard x1 - x0 > 40, y1 - y0 > 40 else { die("can't see the square; is the stimulus running and the app sending the pointer?") }
let W = Double(w), H = Double(h), cell = Double(x1 - x0) / 8, below = Double(y1) + Double(y1 - y0) / 6
locked {
    eye.calibrating = false
    eye.points = [(Double(x0 + x1) / 2 / W, Double(y0 + y1) / 2 / H)] + (0..<8).map { ((Double(x0) + cell * (Double($0) + 0.5)) / W, below / H) }
}
let top = 0.42, low = (below / H + 0.02)
say("square found: \(x1 - x0)x\(y1 - y0) in a \(w)x\(h) window")

func delays(_ y: Double) async throws -> ([Double], Int) {
    var got: [Double] = [], missed = 0, on = false
    _ = go(0.45, y); try await rest(0.6)
    for _ in 0..<trials {
        on.toggle()
        locked { eye.seen.removeAll() }
        let t = go(on ? 0.55 : 0.45, y)
        var hit: Double? = nil
        for _ in 0..<500 where hit == nil { try await Task.sleep(for: .milliseconds(2)); hit = locked { eye.seen.first { $0.0 > t && $0.1[0] == on }?.0 } }
        if let hit { got.append(hit - t) } else { missed += 1 }
        try await rest(Double.random(in: 0.12...0.25)) // never in step with the display
    }
    return (got, missed)
}
func line(_ n: String, _ r: ([Double], Int)) { say(String(format: "%@  median %.1f ms   best %.1f   p95 %.1f   worst %.1f   (%d timed, %d missed)", n, pick(r.0, 0.5), r.0.min() ?? .nan, pick(r.0, 0.95), r.0.max() ?? .nan, r.0.count, r.1)) }
line("delay, still screen ", try await delays(top))
line("delay, moving screen", try await delays(low))

_ = go(0.5, low); try await rest(0.5)
locked { eye.seen.removeAll() }
try await rest(8)
let run = locked { eye.seen }
var times: [Double] = [], was: [Bool] = []
for (t, v) in run { let c = Array(v.dropFirst()); if c != was { times.append(t); was = c } }
let gaps = zip(times.dropFirst(), times).map { $0 - $1 }
if gaps.count > 1 { say(String(format: "motion: %.1f new pictures a second of %@ sent   typical gap %.1f ms   p95 %.1f   longest %.1f", Double(gaps.count) / (times.last! - times[0]) * 1000, CommandLine.arguments.dropFirst(3).first ?? "60", pick(gaps, 0.5), pick(gaps, 0.95), gaps.max()!)) } else { say("motion: no counter seen") }
try await stream.stopCapture()
CGWarpMouseCursorPosition(home)
