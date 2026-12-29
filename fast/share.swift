// Clipboard and sound, the same code at both ends of the link.
import AVFoundation
import AppKit

/// Keeps two pasteboards the same while connected. Main thread only. Big copies go in numbered pieces,
/// each repeated until answered. Never sends what a password manager marks private, or files.
final class Clip {
    static let limit = 8 << 20, kinds: [NSPasteboard.PasteboardType] = [.string, .rtf, .html, .png]
    static let secret = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword", "com.apple.is-sensitive"]
    let board: NSPasteboard, send: (Data) -> Void, may: () -> Bool
    var seen = -1, id: UInt32 = 0, pieces: [Data] = [], waiting: [Int: Double] = [:], nextPiece = 0
    var gotID: UInt32 = 0, got: [Int: Data] = [:], done: UInt32 = 0
    init(_ board: NSPasteboard, may: @escaping () -> Bool = { true }, send: @escaping (Data) -> Void) { self.board = board; self.may = may; self.send = send }
    /// A new session. `offer`: send what is already on this pasteboard too.
    func reset(offer: Bool) { seen = offer ? -1 : board.changeCount; id = 0; pieces = []; waiting = [:]; nextPiece = 0; gotID = 0; got = [:]; done = 0 }
    func tick() {
        if board.changeCount != seen, may() { seen = board.changeCount; if let d = read() { start(d) } }
        guard !pieces.isEmpty else { return }
        let t = nowMS(); var budget = 24 // at a 10 ms tick, about 19 Mbps at most, so the picture keeps its share
        for (i, at) in waiting where t - at > 150 && budget > 0 { waiting[i] = t; send(pieces[i]); budget -= 1 }
        while budget > 0, nextPiece < pieces.count, waiting.count < 64 { waiting[nextPiece] = t; send(pieces[nextPiece]); nextPiece += 1; budget -= 1 }
        if nextPiece == pieces.count, waiting.isEmpty { pieces = [] }
    }
    func read() -> Data? {
        let types = board.types ?? []
        guard !types.isEmpty, !types.contains(.fileURL), !types.contains(where: { Clip.secret.contains($0.rawValue) }) else { return nil }
        var w = Writer()
        for (k, type) in Clip.kinds.enumerated() {
            var d = types.contains(type) ? board.data(forType: type) : nil
            if type == .png, d == nil, types.contains(.tiff), let t = board.data(forType: .tiff) { d = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) }
            if let d, !d.isEmpty { w.u8(UInt8(k)); w.u32(UInt32(d.count)); w.d.append(d) }
        }
        return w.d.isEmpty || w.d.count > Clip.limit ? nil : w.d
    }
    func start(_ d: Data) {
        id += 1; nextPiece = 0; waiting = [:]
        let n = (d.count + 999) / 1000
        pieces = (0..<n).map { i in var w = Writer(); w.u8(30); w.u32(id); w.u16(i); w.u16(n); w.d.append(d[(i * 1000)..<min((i + 1) * 1000, d.count)]); return w.d }
    }
    func answered(_ r: inout Reader) { guard let n = r.u32(), let i = r.u16(), n == id else { return }; waiting[i] = nil }
    func arrived(_ r: inout Reader) {
        guard let n = r.u32(), let i = r.u16(), let of = r.u16(), of > 0, i < of, of <= Clip.limit / 1000 + 1, r.left <= 1000 else { return }
        var a = Writer(); a.u8(31); a.u32(n); a.u16(i); send(a.d)
        guard n > done, n >= gotID else { return }
        if n > gotID { gotID = n; got = [:] }
        got[i] = r.rest()
        guard got.count == of else { return }
        done = n; let all = (0..<of).reduce(into: Data()) { $0.append(got[$1] ?? Data()) }; got = [:]
        var b = Reader(all), items: [(NSPasteboard.PasteboardType, Data)] = []
        while let k = b.u8(), let size = b.u32() { guard Int(k) < Clip.kinds.count, Int(size) <= b.left else { return }; items.append((Clip.kinds[Int(k)], Data(b.b[b.i..<(b.i + Int(size))]))); b.i += Int(size) }
        guard !items.isEmpty else { return }
        board.declareTypes(items.map(\.0), owner: nil); for (t, d) in items { board.setData(d, forType: t) }
        seen = board.changeCount // so it isn't sent straight back
    }
}

/// Sound goes uncompressed (1.5 Mbps): 2.5 ms a packet, each also carrying the one from 10 ms before, so a
/// lost packet costs nothing.
enum Sound { static let frames = 120, bytes = frames * 4, back = 4 }
final class SoundOut { // on one queue
    var left: [Int16] = [], seq: UInt32 = 0, past: [Data] = [], quiet = 0; let send: (Data) -> Void
    init(_ send: @escaping (Data) -> Void) { self.send = send }
    func add(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int) {
        for i in 0..<n { for v in [l[i], r[i]] { left.append(Int16(max(-1, min(1, v.isFinite ? v : 0)) * 32767)) } }
        while left.count >= Sound.frames * 2 {
            let now = left.prefix(Sound.frames * 2); left.removeFirst(Sound.frames * 2)
            quiet = now.contains { $0 != 0 } ? 0 : quiet + 1
            seq += 1
            let d = now.withUnsafeBytes { Data($0) }; past.append(d); if past.count > Sound.back + 1 { past.removeFirst() }
            if quiet > 200 { continue } // half a second of silence: stop sending until there is something
            var w = Writer(); w.u8(32); w.u32(seq); w.d.append(d); if past.count > Sound.back { w.d.append(past[0]) }
            send(w.d)
        }
    }
}
final class SoundIn {
    private let lock = NSLock(), size = 512; private var ring: [[Int16]?], play: UInt32 = 0, top: UInt32 = 0, at = 0, engine: AVAudioEngine?
    private(set) var blocks = 0, gaps = 0, peak: Int16 = 0
    init() { ring = Array(repeating: nil, count: 512) }
    func arrived(_ r: inout Reader) { put(&r); if engine == nil { start() } }
    func put(_ r: inout Reader) {
        guard let n = r.u32(), n > 0, n < UInt32.max - 1000, r.left == Sound.bytes || r.left == Sound.bytes * 2 else { return }
        let d = r.rest()
        lock.lock(); put(n, d.prefix(Sound.bytes)); if d.count > Sound.bytes, n > UInt32(Sound.back) { put(n - UInt32(Sound.back), d.suffix(Sound.bytes)) }; lock.unlock()
    }
    private func put(_ n: UInt32, _ d: Data) {
        if n + 400 < top || n > top + 400 { ring = Array(repeating: nil, count: size); play = 0; top = n } // a new session, or a long break
        top = max(top, n)
        if play != 0, n < play { return }
        if ring[Int(n) % size] == nil { ring[Int(n) % size] = Data(d).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }; blocks += 1 }
    }
    /// Fills `n` frames. Starts 40 ms behind the newest sound and jumps forward if it ever falls 120 ms behind.
    func fill(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        lock.lock(); defer { lock.unlock() }
        for i in 0..<n {
            if play == 0 { if top > 16, ring[Int(top - 16) % size] != nil { play = top - 16; at = 0 } else { l[i] = 0; r[i] = 0; continue } }
            if at == 0, top > play + 48 { for k in play..<(top - 16) { ring[Int(k) % size] = nil }; play = top - 16 }
            if play > top { play = 0; l[i] = 0; r[i] = 0; continue } // ran dry
            let b = ring[Int(play) % size]
            if let b { l[i] = Float(b[at * 2]) / 32768; r[i] = Float(b[at * 2 + 1]) / 32768; peak = max(peak, abs(max(b[at * 2], -32767))) } else { l[i] = 0; r[i] = 0; if at == 0 { gaps += 1 } }
            at += 1; if at == Sound.frames { ring[Int(play) % size] = nil; at = 0; play += 1 }
        }
    }
    private var watch: NSObjectProtocol?
    private func start() {
        let e = AVAudioEngine(), f = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!; engine = e
        let node = AVAudioSourceNode(format: f) { [weak self] _, _, n, out in
            let b = UnsafeMutableAudioBufferListPointer(out); guard b.count == 2, let l = b[0].mData, let r = b[1].mData else { return noErr }
            self?.fill(l.assumingMemoryBound(to: Float.self), r.assumingMemoryBound(to: Float.self), Int(n)); return noErr
        }
        e.attach(node); e.connect(node, to: e.mainMixerNode, format: f)
        watch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [weak self] _ in try? self?.engine?.start() } // headphones in or out
        do { try e.start() } catch { print("no sound: \(error.localizedDescription)") }
    }
    func stop() { if let w = watch { NotificationCenter.default.removeObserver(w) }; engine?.stop(); engine = nil }
}
