import AppKit
import CryptoKit
import Metal
import VideoToolbox
setvbuf(stdout, nil, _IOLBF, 0)

struct Dice { var s: UInt64; mutating func roll() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s } }
let seed = UInt64(arg("seed") ?? "") ?? UInt64.random(in: 1...UInt64.max)
var dice = Dice(s: seed)
print("seed \(seed)")
func junk(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8(truncatingIfNeeded: dice.roll() >> 20) }) }
func edge() -> UInt32 { [0, 1, UInt32.max, UInt32.max - 1, UInt32.max - 99, 1 << 31, UInt32(truncatingIfNeeded: dice.roll())][Int(dice.roll() % 7)] }
func forged(_ n: UInt64) -> Data { var w = Writer(); w.u8(3); w.u64(n); w.d.append(junk(40)); return w.d }
func ok(_ s: String) { print("ok    attack: \(s)") }
func check(_ s: String, _ good: Bool) { if good { ok(s) } else { print("FAIL  attack: \(s)"); exit(1) } }
let port = UInt16(arg("port") ?? "6120")!, only = arg("only")
func wanted(_ s: String) -> Bool { only == nil || only == s }

if wanted("forged") {
    let a = SymmetricKey(size: .bits256), b = SymmetricKey(size: .bits256), host = Sealer(out: a, into: b), guest = Sealer(out: b, into: a)
    for n in [UInt64.max, .max - 1, .max - 4095, .max - 4096, 0, 1] as [UInt64] { guard host.open(forged(n)) == nil else { check("forged packet refused", false); break } }
    let first = guest.seal(Data([7])), late = guest.seal(Data([8]))
    check("forged packets refused", host.open(first) == Data([7]))
    check("a packet works once", host.open(first) == nil)
    for i in 0..<9000 { guard host.open(guest.seal(Data([UInt8(i & 255)]))) != nil else { check("good packets open", false); break } }
    check("a very late packet is refused", host.open(late) == nil)
}
if wanted("sound") {
    let s = SoundIn(); for n in [UInt32.max, 1, .max - 20, 5, .max - 400] as [UInt32] { var w = Writer(); w.u32(n); w.d.append(Data(count: Sound.bytes)); var r = Reader(w.d); s.put(&r) }
    var l = [Float](repeating: 0, count: 960), r = l; s.fill(&l, &r, 960); ok("impossible sound numbers")
}

func nasty(_ kind: UInt8) -> Data {
    var w = Writer(); w.u8(kind)
    switch kind {
    case 10: w.u32(edge()); let n = Int(dice.roll() % 5); w.u16(Int(dice.roll() % 5)); w.u16(n); w.u8(UInt8(dice.roll() & 1)); w.u64(dice.roll()); w.d.append(junk(Int(dice.roll() % 1400)))
    case 11: w.u32(edge()); w.u16(Int(edge() & 0xffff))
    case 13: w.u32(edge()); w.u16(Int(dice.roll() % 200)); w.u8(UInt8(dice.roll() & 1)); w.u64(dice.roll()); w.u16(Int(dice.roll() % 4) * 64); w.u8(UInt8(dice.roll() % 70)); w.u16(Int(dice.roll() % 1200)); w.d.append(junk(Spare.chunk))
    case 14: w.u32(edge()); w.u8(UInt8(dice.roll() % 3)); w.u8(UInt8(dice.roll() % 3)); for _ in 0..<4 { w.u32(dice.roll() & 1 == 0 ? edge() : Float(20).bitPattern) }; w.d.append(junk(300))
    case 20: for _ in 0..<(dice.roll() % 4) { w.u32(edge()); w.u8(UInt8(dice.roll() % 7)); w.u32(edge()); w.u32(edge()); w.u32(edge()) }
    case 21: w.u32(edge()); w.d.append(junk(Int(dice.roll() % 900)))
    case 25: w.u64(dice.roll() & 1 == 0 ? UInt64.max : dice.roll()); w.u64(dice.roll() & 1 == 0 ? UInt64.max : dice.roll())
    case 26: for _ in 0..<(dice.roll() % 5) { w.u16(Int(edge() & 0xffff)) }
    case 30: w.u32(edge()); w.u16(Int(dice.roll() % 3)); w.u16(Int(dice.roll() % 3)); w.u8(UInt8(dice.roll() % 5)); w.u32(edge()); w.d.append(junk(Int(dice.roll() % 900)))
    case 31: w.u32(edge()); w.u16(Int(edge() & 0xffff))
    case 33: w.u8(UInt8(dice.roll() % 3)); for _ in 0..<8 { w.u32([Float(0.5).bitPattern, Float(1e38).bitPattern, Float(-1e38).bitPattern, Float.nan.bitPattern, Float(2).bitPattern][Int(dice.roll() % 5)]) }
    default: w.d.append(junk(Int(dice.roll() % 60)))
    }
    return w.d
}

if wanted("viewer") {
    let key = SymmetricKey(size: .bits256), udp = UDP(), stranger = UDP(), v = Viewer(key: key, to: UDP.address("127.0.0.1", port)), board = NSPasteboard.withUniqueName()
    udp.bind(UDP.address("127.0.0.1", port)); v.talk = false; v.predict = true
    v.share(board) { true }; v.sound = nil
    let lock = NSLock(); var peer: sockaddr_in?, link: Sealer?, hellos = 0, keysSeen = Set<Data>(), last = Data(), mute = false, used: [Data: Data] = [:], reused = 0
    func say(_ d: Data) { lock.lock(); let l = link, p = peer; lock.unlock(); if let l, let p { udp.send(l.seal(d), p) } }
    Thread {
        while let (p, from) = udp.receive() {
            if p.first == 3 { let n = Data(p.prefix(9)); lock.lock(); if let old = used[n], old != p { reused += 1 }; used[n] = p; lock.unlock() }
            if mute { continue }
            if p.first == 1, let body = Hello.check(p, key) {
                let me = Curve25519.KeyAgreement.PrivateKey(), reply = Hello.host(me, answering: p, key)
                lock.lock(); used = [:]; last = reply; hellos += 1; keysSeen.insert(Data(body.dropFirst().prefix(32))); peer = from; link = Hello.keys(me, Data(body.dropFirst().prefix(32)), p, reply, key, isHost: true); lock.unlock()
                udp.send(reply, from)
            } else if link?.open(p)?.first == 24 { var w = Writer(); w.u8(25); w.u64(UInt64(nowMS() * 1000) + 60_000_000); w.u64(0); if only == nil || only == "viewer" { say(w.d) } }
        }
    }.start()
    v.start()
    func spin(_ s: Double) { RunLoop.main.run(until: Date() + s) }
    spin(1); check("test link connected", link != nil && v.sealer != nil)
    lock.lock(); let there = peer!; lock.unlock()
    for n in [UInt64.max, .max - 1, .max - 4095] as [UInt64] { stranger.send(forged(n), there) }; for _ in 0..<500 { stranger.send(junk(Int(dice.roll() % 200) + 1), there) }
    spin(0.5); ok("a stranger's packets")
    for kind in arg("kind").map({ [UInt8($0)!] }) ?? [25, 10, 11, 13, 14, 30, 31, 33, 12, 34] { for i in 0..<1500 { say(nasty(kind)); if i % 100 == 0 { spin(0.01) } }; spin(0.1); ok("a hostile Mac's messages of kind \(kind)") }
    if only == nil || only == "viewer" {
        mute = true; let end = nowMS() + 5000; while nowMS() < end { udp.send(last, there); spin(0.01) }
        lock.lock(); let twice = reused; lock.unlock(); check("a replayed answer never makes it use a number twice", twice == 0); mute = false; spin(1.5)
    }
    let before = (hellos, keysSeen.count); lock.lock(); link = nil; lock.unlock(); let quiet = nowMS(); while v.sealer != nil, nowMS() - quiet < 6000 { spin(0.05) }; spin(1)
    check("reconnects, with a new key", hellos > before.0 && v.sealer != nil && keysSeen.count > before.1)
    v.close(); board.releaseGlobally()
}

if let path = arg("host-key") {
    let key = SymmetricKey(data: FileManager.default.contents(atPath: path)!), udp = UDP(), stranger = UDP(), to = UDP.address("127.0.0.1", port), me = Curve25519.KeyAgreement.PrivateKey()
    var limit = timeval(tv_sec: 2, tv_usec: 0); setsockopt(udp.fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    func join() -> Sealer? {
        for _ in 0..<5 { let hello = Hello.client(me, key); udp.send(hello, to); let end = nowMS() + 1000
            while nowMS() < end, let (p, _) = udp.receive() { if p.first == 2, let body = Hello.check(p, key, over: hello) { return Hello.keys(me, Data(body.dropFirst()), hello, p, key, isHost: false) } }; usleep(1_100_000) }
        return nil
    }
    func alive(_ s: Sealer) -> Bool { for _ in 0..<20 { var w = Writer(); w.u8(24); w.u64(42); udp.send(s.seal(w.d), to); let end = nowMS() + 200; while nowMS() < end, let (p, _) = udp.receive() { if let m = s.open(p), m.first == 25 { return true } } }; return false }
    guard let s = join() else { check("joined the sender", false); exit(1) }
    check("joined the sender", alive(s))
    if only == "stay" { let end = nowMS() + 1000 * (Double(arg("seconds") ?? "") ?? 4); while nowMS() < end { _ = alive(s); usleep(200_000) }; udp.send(s.seal(Data([28])), to); print("stayed"); exit(0) }
    for n in [UInt64.max, .max - 1, .max - 4095] as [UInt64] { stranger.send(forged(n), to) }; for _ in 0..<2000 { stranger.send(junk(Int(dice.roll() % 300) + 1), to) }
    check("the sender survives a stranger", alive(s))
    let copied = Hello.client(Curve25519.KeyAgreement.PrivateKey(), key); for _ in 0..<5 { stranger.send(copied, to) }; usleep(200_000)
    check("a copied hello doesn't end the session", alive(s))
    for kind in [20, 21, 22, 26, 27, 29, 31, 34, 99] as [UInt8] { for i in 0..<1500 { udp.send(s.seal(nasty(kind)), to); if i % 50 == 0 { usleep(2000) } } }
    check("the sender survives a hostile viewer", alive(s)); udp.send(s.seal(Data([28])), to)
}
print("attacks done"); exit(0)
