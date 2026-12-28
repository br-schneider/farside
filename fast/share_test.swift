// Two pasteboards of its own and a link that loses 20%, then sound with every tenth packet lost.
import AppKit
var bad = 0
func check(_ n: String, _ ok: Bool) { print(ok ? "ok    \(n)" : "FAIL  \(n)"); if !ok { bad += 1 } }
let a = NSPasteboard.withUniqueName(), b = NSPasteboard.withUniqueName()
var ca: Clip!, cb: Clip!, wire: [(Bool, Data)] = [], sentPieces = 0
ca = Clip(a) { wire.append((true, $0)) }; cb = Clip(b) { wire.append((false, $0)) }
func run(_ s: Double) { let end = nowMS() + s * 1000; while nowMS() < end { ca.tick(); cb.tick(); let w = wire; wire = []; for (toB, m) in w where Int.random(in: 0..<100) >= 20 { var r = Reader(m); let k = r.u8(); let c = toB ? cb! : ca!; if k == 30 { sentPieces += 1; c.arrived(&r) } else { c.answered(&r) } }; usleep(10_000) } }
ca.reset(offer: false); cb.reset(offer: false)
a.clearContents(); a.setString("h\u{e9}llo \u{1f44b}", forType: .string); run(1.5)
check("text goes across", b.string(forType: .string) == "h\u{e9}llo \u{1f44b}")
let n = sentPieces; run(0.5); check("and isn't sent back", sentPieces == n)
b.clearContents(); b.setString("reply", forType: .string); run(1.5); check("and the other way", a.string(forType: .string) == "reply")
let big = String((0..<300_000).map { _ in "abcdefghij".randomElement()! }); a.clearContents(); a.setString(big, forType: .string); run(5); check("300 KB arrives whole", b.string(forType: .string) == big)
a.declareTypes([.string, .init("org.nspasteboard.ConcealedType")], owner: nil); a.setString("hunter2", forType: .string); a.setString("", forType: .init("org.nspasteboard.ConcealedType")); run(1.5)
check("a password manager's copy stays here", b.string(forType: .string) == big)
let img = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
a.clearContents(); a.setData(img.tiffRepresentation!, forType: .tiff); run(1.5); check("a picture arrives", b.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == 60)
a.releaseGlobally(); b.releaseGlobally()
var packets: [Data] = []; let out = SoundOut { packets.append($0) }
let tone = (0..<48000).map { Float(sin(Double($0) * 0.05) * 0.5) }; tone.withUnsafeBufferPointer { out.add($0.baseAddress!, $0.baseAddress!, 48000) }
let into = SoundIn(); var l = [Float](repeating: 0, count: 48000), r = l, made = 0
for (i, p) in packets.enumerated() { if i % 10 != 3 { var q = Reader(p); _ = q.u8(); into.put(&q) }; if i >= 20 { l.withUnsafeMutableBufferPointer { x in r.withUnsafeMutableBufferPointer { y in into.fill(x.baseAddress! + made, y.baseAddress! + made, 120) } }; made += 120 } }
let first = l.firstIndex { $0 != 0 } ?? 0
let jumps = (first + 1..<made).filter { abs(l[$0] - l[$0 - 1]) > 0.03 }.count
check("sound is unbroken with a tenth lost", jumps == 0 && into.gaps == 0 && made > 40000)
print(bad == 0 ? "all passed" : "FAILED"); exit(bad == 0 ? 0 : 1)
