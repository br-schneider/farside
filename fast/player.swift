import AppKit
import CryptoKit
import ImageIO
import Metal
import QuartzCore
import VideoToolbox

final class Partial { var parts: [Data?], missing: Int, isKey = false, stamp: UInt64 = 0, last = nowMS(), asked = 0.0, born = nowMS(), high = 0, holeSince: Double?, unknown = false, spares: [Int: [Int: Data]] = [:], tail = 0, tries = 0.0; init(_ n: Int) { parts = Array(repeating: nil, count: n); missing = n } }

/// The viewing end: receives, repairs, decodes and draws into `layer`. Used by the app and by the test viewer.
final class Viewer {
    let key: SymmetricKey, to: sockaddr_in, lose: Double, narrow: Double
    let udp = UDP(), lock = NSLock(), dev = MTLCreateSystemDefaultDevice()!, layer = CAMetalLayer()
    lazy var queue = dev.makeCommandQueue()!
    var pipe: MTLRenderPipelineState!, cache: CVMetalTextureCache?, link: Sealer?, me = Curve25519.KeyAgreement.PrivateKey(), hello = Data()
    var pending: [UInt32: Partial] = [:], next: UInt32 = 0, askedKey = 0.0, format: CMFormatDescription?, decoder: VTDecompressionSession?
    var unacked: [(UInt32, Data)] = [], seq: UInt32 = 0
    var queued = 0.0, queuedAt = 0.0, joined = 0.0, first = false, toScreen = Stage(), trips = Stage(), bestTrip = 1e9, lastTrip = 10.0, ahead = 0.0, whole = Stage(), decode = Stage(), count = 0, nacks = 0, dropped = 0, mended = 0, arrived = 0, older = 0, lossTop: UInt64 = 0, mark: UInt64 = 0, loss = 0.0, picture = CGSize.zero, sameClock = false
    let shape = { () -> (Int, Int, Int) in let s = NSScreen.main!; return (Int(s.frame.width), Int(s.frame.height), min(120, max(30, s.maximumFramesPerSecond))) }()
    let drawQ = DispatchQueue(label: "draw", qos: .userInteractive)

    // For the app: what is going on, the remote pointer's shape, and how to stop.
    var shown = 0, heard = 0.0, pictured = false, closed = false, talk = true, onPicture: () -> Void = {}, onCursor: (CGImage, CGPoint, CGSize) -> Void = { _, _, _ in }
    var cursorID: UInt32 = 0, cursorParts: [Int: Data] = [:], cursorShown: UInt32 = 0
    var clip: Clip?, sound: SoundIn?, clipTimer: Timer?
    /// Shares this pasteboard and plays the other Mac's sound. `may`: when a copy made here may be sent.
    func share(_ board: NSPasteboard, may: @escaping () -> Bool) {
        clip = Clip(board, may: { [unowned self] in self.pictured && may() }) { [unowned self] in self.send($0) }; sound = SoundIn()
        let t = Timer(timeInterval: 0.01, repeats: true) { [unowned self] _ in if self.sealer != nil { self.clip?.tick() } }; RunLoop.main.add(t, forMode: .common); clipTimer = t
    }
    static let last = UInt32.max - 1000
    let linkLock = NSLock()
    var sealer: Sealer? { get { linkLock.lock(); defer { linkLock.unlock() }; return link } set { linkLock.lock(); link = newValue; linkLock.unlock() } }
    var live: Bool { sealer != nil && pictured }

    init(key: SymmetricKey, to: sockaddr_in, lose: Double = 0, narrow: Double = 0) {
        self.key = key; self.to = to; self.lose = lose; self.narrow = narrow
        layer.device = dev; layer.pixelFormat = .bgra8Unorm; layer.framebufferOnly = true; layer.maximumDrawableCount = 3
        layer.displaySyncEnabled = false; layer.isOpaque = true; layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        CVMetalTextureCacheCreate(nil, nil, dev, nil, &cache)
        let lib = try! dev.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        struct V { float4 p [[position]]; float2 t; };
        struct Q { float2 s; float2 pad; float4 to, from; }; // left, top, right, bottom, as parts of the picture
        vertex V vs(uint i [[vertex_id]], constant Q &q [[buffer(0)]]) { bool r = i & 1, b = i >> 1; float2 p = float2(r ? q.to.z : q.to.x, b ? q.to.w : q.to.y); V o; o.p = float4((p.x * 2 - 1) * q.s.x, (1 - p.y * 2) * q.s.y, 0, 1); o.t = float2(r ? q.from.z : q.from.x, b ? q.from.w : q.from.y); return o; }
        fragment float4 fs(V v [[stage_in]], texture2d<float> x [[texture(0)]]) { return x.sample(sampler(filter::linear), v.t); }
        """, options: nil)
        let d = MTLRenderPipelineDescriptor(); d.vertexFunction = lib.makeFunction(name: "vs"); d.fragmentFunction = lib.makeFunction(name: "fs"); d.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipe = try! dev.makeRenderPipelineState(descriptor: d)
    }
    func start() {
        let first = Hello.client(me, key); lock.lock(); hello = first; lock.unlock()
        Thread { Thread.current.qualityOfService = .userInteractive; while !self.closed { while nowMS() < self.held { usleep(500) }; if let (p, _) = self.udp.receive() { autoreleasepool { self.got(p) } } } }.start()
        udp.send(first, to)
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "tick", qos: .userInteractive)); t.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .microseconds(500))
        var n = 0
        t.setEventHandler { n += 1; self.tick(n) }; t.resume(); timer = t
    }
    var timer: DispatchSourceTimer?
    func send(_ m: Data) { if nowMS() < held { return }; if let s = sealer { udp.send(s.seal(m), to) } }
    func input(_ kind: UInt8, _ a: Double, _ b: Double, _ c: UInt32) {
        var a = a, b = b
        if kind == 0 { pointer = CGPoint(x: a, y: b) }
        if kind == 5 { // whole points only, as the other Mac can scroll by no less, so that both ends agree on the distance
            restX += a; restY += b; a = restX.rounded(.towardZero); b = restY.rounded(.towardZero); restX -= a; restY -= b
            if a == 0, b == 0 { return }
        }
        lock.lock(); seq += 1; let number = seq; var w = Writer(); w.u32(seq); w.u8(kind); w.f32(Float(a)); w.f32(Float(b)); w.u32(c)
        if kind == 0, let l = unacked.last, l.1[l.1.startIndex + 4] == 0 { unacked.removeLast() } // only the newest position matters
        unacked.append((seq, w.d)); if unacked.count > 60 { unacked.removeFirst() }; lock.unlock(); flush()
        if predict, kind == 5, abs(b) > abs(a) { let at = pointer; drawQ.async { self.guess.scrolled(b, number: number, at: at); self.render() } }
    }
    func flush() { lock.lock(); let m = Data([20]) + unacked.reduce(Data()) { $0 + $1.1 }; lock.unlock(); send(m) }

    func got(_ p: Data) {
        if p.first == 2, sealer == nil {
            lock.lock(); let mine = me, asked = hello; lock.unlock()
            guard !asked.isEmpty, let body = Hello.check(p, key, over: asked), let s = Hello.keys(mine, Data(body.dropFirst()), asked, p, key, isHost: false) else { return }
            lock.lock(); hello = Data(); pending = [:]; next = 0; unacked = []; seq = 0; bestTrip = 1e9; lossTop = 0; mark = 0; older = 0; arrived = 0; loss = 0; cursorShown = 0; cursorID = 0; lock.unlock()
            pictured = false; heard = nowMS(); joined = heard; if predict { drawQ.async { self.guess.forget() } }; sealer = s; if clip != nil { let old = sound; sound = SoundIn(); old?.stop(); DispatchQueue.main.async { self.clip?.reset(offer: true) } }; send(Data([23])); if talk { print("connected") }; return
        }
        guard let link = sealer, let m = link.open(p) else { return }
        heard = nowMS(); let size = p.count
        if heard < deaf { dropped += 1; return }
        if lose > 0, Double.random(in: 0..<100) < lose { dropped += 1; return }
        if narrow > 0 { // stands in for a link that drops what doesn't fit in its queue, so bursts hurt and steady traffic doesn't
            let t = nowMS(); queued = max(0, queued - (t - queuedAt) * narrow * 125); queuedAt = t
            if queued + Double(p.count) > 128_000 { dropped += 1; return }
            queued += Double(p.count)
        }
        came += size
        if link.latest <= mark { older += 1 } else { arrived += 1 }
        var r = Reader(m)
        switch r.u8() {
        case 10:
            guard let f = r.u32(), let i = r.u16(), let n = r.u16(), let k = r.u8(), let ts = r.u64(), n > 0, i < n, f < Viewer.last else { return }
            lock.lock(); defer { lock.unlock() }
            guard f >= next, f < next &+ 600 || next == 0 else { return }
            if i == 0, bestTrip < 1e8 { onTaken?(Double(ts) / 1000 - ahead, nowMS()) }
            let q = known(f, n)
            guard q.parts.count == n, q.parts[i] == nil else { return }
            // Out of order, not lost: remember how late such packets come, so that they aren't asked for again too soon.
            if i < q.high, let h = q.holeSince, q.asked == 0 || nowMS() < q.asked + away * 0.9 { shuffle = max(shuffle, min(30, nowMS() - h)) }
            q.parts[i] = r.rest(); q.missing -= 1; q.high = max(q.high, i)
            q.holeSince = q.parts.count - q.missing < q.high + 1 ? (q.holeSince ?? nowMS()) : nil
            q.isKey = k == 1; q.stamp = ts; q.last = nowMS()
            mend(q, i / Spare.block * Spare.block)
            drain()
        case 13:
            guard let f = r.u32(), let n = r.u16(), let k = r.u8(), let ts = r.u64(), let b = r.u16(), let j = r.u8(), let tail = r.u16(), n > 0, b < n, b % Spare.block == 0, j < 64, f < Viewer.last, tail > 0, tail <= Spare.chunk, r.left == Spare.chunk else { return }
            lock.lock(); defer { lock.unlock() }
            guard f >= next, f < next &+ 600 || next == 0 else { return }
            let q = known(f, n); guard q.parts.count == n else { return }
            q.isKey = k == 1; q.stamp = ts; q.last = nowMS(); q.tail = tail; q.spares[b, default: [:]][Int(j)] = r.rest()
            mend(q, b); drain()
        case 11:
            guard let f = r.u32(), let n = r.u16(), n > 0, f < Viewer.last else { return }
            lock.lock(); if f >= next, next != 0 || pending[f] == nil { _ = known(f, n) }; lock.unlock()
        case 25: // clock difference, from the quickest round trip lately
            guard let t = r.u64(), let h = r.u64() else { return }
            let now = nowMS(), trip = now - Double(t) / 1000; guard trip >= 0, trip < 60_000 else { return }; trips.add(trip); lastTrip = trip
            if trip < bestTrip { bestTrip = trip; ahead = Double(h) / 1000 - (now - trip / 2) } else { bestTrip += 0.002 }; lock.lock(); quickest = min(quickest, trip); lock.unlock()
        case 30: DispatchQueue.main.async { self.clip?.arrived(&r) }
        case 31: DispatchQueue.main.async { self.clip?.answered(&r) }
        case 32: sound?.arrived(&r)
        case 33: if let k = r.u8() { var v: [Double] = []; while let f = r.f32() { v.append(Double(f)) }; if v.count == 8, v.allSatisfy({ abs($0) < 1e6 }) { onScene?(k, v); if predict { drawQ.async { self.guess.scene(k, v) } } } }
        case 14: // the remote pointer's shape, in pieces, repeated until answered
            guard let id = r.u32(), let i = r.u8(), let n = r.u8(), let hx = r.f32(), let hy = r.f32(), let w = r.f32(), let h = r.f32(), n > 0, i < n else { return }
            var a = Writer(); a.u8(29); a.u32(id)
            if id == cursorShown { send(a.d); return }
            guard id > cursorShown, [hx, hy, w, h].allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 512 }), w > 0, h > 0 else { return }
            if id != cursorID { cursorID = id; cursorParts = [:] }
            cursorParts[Int(i)] = r.rest()
            guard cursorParts.count == Int(n) else { return }
            let png = (0..<Int(n)).reduce(Data()) { $0 + (cursorParts[$1] ?? Data()) }
            cursorShown = id; cursorParts = [:]; send(a.d)
            if let src = CGImageSourceCreateWithData(png as CFData, [kCGImageSourceTypeIdentifierHint: "public.png"] as CFDictionary), CGImageSourceGetType(src) as String? == "public.png",
               let about = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any], let wide = about[kCGImagePropertyPixelWidth] as? Int, let high = about[kCGImagePropertyPixelHeight] as? Int, wide <= 1024, high <= 1024, let img = CGImageSourceCreateImageAtIndex(src, 0, nil), img.width <= 1024, img.height <= 1024 { onCursor(img, CGPoint(x: Double(hx), y: Double(hy)), CGSize(width: Double(w), height: Double(h))) }
        case 12:
            guard let n = r.u32() else { return }; lock.lock(); unacked.removeAll { $0.0 <= n }; lock.unlock()
            if let t = r.u64(), bestTrip < 1e8 { let here = Double(t) / 1000 - ahead; onApplied?(n, here); if predict { drawQ.async { self.guess.applied(n, here) } } }
        default: break
        }
    }
    /// The quickest round trip lately, and how late packets arrive when the way here shuffles them, in ms.
    var away: Double { bestTrip < 1e8 ? bestTrip : lastTrip }
    var shuffle = 0.0, came = 0, cameAt = 0.0, quickest = 1e9 // bytes since the last report, and the quickest round trip since
    func mend(_ q: Partial, _ b: Int) {
        guard let s = q.spares[b], q.missing > 0 else { return }
        let end = min(b + Spare.block, q.parts.count)
        guard let got = Spare.rebuild(Array(q.parts[b..<end]), s) else { return }
        for (i, d) in got { let at = b + i; q.parts[at] = at == q.parts.count - 1 ? Data(d.prefix(q.tail)) : d; q.missing -= 1; mended += 1 }
    }
    /// The entry for a picture whose size is now known, replacing a stand-in for one that wasn't.
    func known(_ f: UInt32, _ n: Int) -> Partial {
        if let q = pending[f], !q.unknown { return q }
        let q = Partial(n); if let old = pending[f] { q.asked = old.asked; q.born = old.born }
        pending[f] = q; return q
    }
    func drain() { // in order; a whole keyframe may jump ahead of a hole
        if let k = pending.filter({ $0.value.isKey && $0.value.missing == 0 && $0.key >= next }).keys.max(), next == 0 || k > next { next = k; pending = pending.filter { $0.key >= k } }
        while next != 0, let q = pending[next], q.missing == 0 { pending[next] = nil; next += 1; if bestTrip < 1e8 { whole.add(nowMS() + ahead - Double(q.stamp) / 1000) }; show(q.parts.reduce(into: Data()) { $0.append($1!) }, q.stamp) }
    }
    func tick(_ n: Int) {
        let t = nowMS()
        if closed { return }
        if sealer != nil, t - heard > 3000 { lock.lock(); me = Curve25519.KeyAgreement.PrivateKey(); hello = Data(); lock.unlock(); sealer = nil; pictured = false; if talk { print("lost the other Mac, trying again") } } // keeps saying hello until it answers
        if sealer == nil { if n % 50 == 0 { let h = Hello.client(me, key); lock.lock(); hello = h; lock.unlock(); udp.send(h, to) }; return }
        lock.lock()
        var ask: [Data] = []
        let top = pending.keys.max() ?? 0
        if next != 0, top > next { for f in max(next, top - min(top, 99))..<top where pending[f] == nil { let q = Partial(1); q.unknown = true; pending[f] = q } } // whole pictures lost
        // Late is not lost. Ask only for holes that later packets have already passed, or after a real silence.
        // Repairs must never be able to flood the link: old pictures are given up on, each one is asked for
        // less often every time, and a tick asks for only so much in all.
        pending = pending.filter { $0.key + 100 + UInt32(min(200, away / 2)) > top && t - $0.value.born < 700 + away * 2 }; shuffle *= 0.997
        var budget = 250
        // A full picture on its way replaces everything before it, so ask for nothing older, and for no second one while it moves.
        let coming = pending.filter { $0.value.isKey && $0.value.missing > 0 }.max { $0.key < $1.key }
        for (f, q) in pending.sorted(by: { $0.key < $1.key }) where budget > 0 && q.missing > 0 && t - q.asked > max(20, lastTrip * 1.5) * (1 + q.tries) {
            if let c = coming, f < c.key { continue }
            if next == 0, !q.isKey { continue } // nothing else can be shown until a keyframe is whole
            let quiet = t - q.last > max(q.unknown ? 6 : 15, shuffle)
            guard quiet || (!q.unknown && t - q.last > max(2, shuffle) && f < top) || q.holeSince.map({ t - $0 > 3 + shuffle }) == true else { continue }
            var w = Writer(), n = 0; w.u8(21); w.u32(f)
            if q.unknown { for i in 0..<40 { w.u16(i) }; n = 40 } else { for (i, p) in q.parts.enumerated() where p == nil && (quiet || f < top || i < q.high) && n < min(budget, 500) { w.u16(i); n += 1 } }
            guard n > 0 else { continue }
            q.asked = t; q.tries += 1; budget -= n; nacks += n; ask.append(w.d)
        }
        let stuck = next == 0 || pending.values.contains { t - $0.born > 250 + away }, resend = !unacked.isEmpty
        lock.unlock()
        for a in ask { send(a) }
        if stuck, !(coming.map { t - $0.value.last < 150 } ?? false), t - askedKey > max(300, lastTrip * 3) { askedKey = t; send(Data([22])) }
        if resend, n % 3 == 0 { flush() }
        if n % 5 == 0 { var w = Writer(); w.u8(24); w.u64(UInt64(t * 1000)); send(w.d) }
        // Loss, from the gaps in packet numbers; quick to rise, slow to fall. Counted 60 ms after the last of them, so that packets which are only out of order can still come.
        if n % 50 == 10, let top = sealer?.newest { older = arrived; arrived = 0; mark = top }
        if n % 50 == 25, mark > 0 {
            let sent = Double(mark - lossTop), got = Double(older); lossTop = mark
            if sent > 20 { let now = max(0, 1 - got / sent); loss = now > loss ? loss * 0.5 + now * 0.5 : loss * 0.9 + now * 0.1 }
            // From far away a resend takes too long to go unnoticed, so ask for more spare packets instead, and for a few even before anything is lost.
            let want = away > 60 ? min(0.4, loss * 1.6 + 0.004) : loss
            var w = Writer(); w.u8(26); w.u16(Int(want * 1000)); w.u16(Int(sent > 20 ? max(0, 1 - got / sent) * 1000 : 0))
            // How backed up the link is: how much longer than usual even the quickest round trip took. And what arrived, in hundredths of Mbps.
            lock.lock(); let late = quickest < 1e8 && bestTrip < 1e8 ? max(0, quickest - bestTrip - shuffle / 2) : 0; quickest = 1e9; lock.unlock()
            w.u16(Int(min(late, 60_000))); w.u16(Int(min(65_000, Double(came) / 1.25 / max(20, t - cameAt)))); came = 0; cameAt = t; send(w.d)
        }
        if n % 125 == 0 { send(Data([23])) }
        if predict, n % 100 == 0 { send(Data([34])) }
        if !pictured, n % 25 == 0 { var w = Writer(); w.u8(27); w.u16(shape.0); w.u16(shape.1); w.u8(UInt8(shape.2)); send(w.d) }
        if n % 250 == 0 { if talk { print("shown \(count) fps, captured to all here \(whole.text) ms, round trip \(trips.text) ms, decode \(decode.text) ms, to screen \(toScreen.text) ms, rebuilt \(mended), asked again for \(nacks), dropped on purpose \(dropped)") }; count = 0 }
    }
    func close() { guard !closed else { return }; send(Data([28])); usleep(20_000); closed = true; clipTimer?.invalidate(); clip = nil; sound?.stop(); timer?.cancel(); shutdown(udp.fd, SHUT_RDWR); Darwin.close(udp.fd) }
    func show(_ d: Data, _ stamp: UInt64) {
        var r = Reader(d), sets: [Data] = []
        for _ in 0..<Int(r.u8() ?? 0) { guard let n = r.u16(), n <= r.left else { return }; sets.append(Data(r.b[r.i..<(r.i + n)])); r.i += n }
        if !sets.isEmpty {
            var f: CMFormatDescription?
            let a = sets.map { [UInt8]($0) }, ps = a.map { b in let p = UnsafeMutablePointer<UInt8>.allocate(capacity: b.count); p.initialize(from: b, count: b.count); return UnsafePointer(p) }
            defer { ps.forEach { $0.deallocate() } }
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: a.count, parameterSetPointers: ps, parameterSetSizes: a.map(\.count), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &f)
            guard let f else { print("bad picture format"); return }
            if decoder == nil || !VTDecompressionSessionCanAcceptFormatDescription(decoder!, formatDescription: f) {
                if let o = decoder { VTDecompressionSessionInvalidate(o) }
                decoder = nil
                let st = VTDecompressionSessionCreate(allocator: nil, formatDescription: f, decoderSpecification: [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary,
                    imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, outputCallback: nil, decompressionSessionOut: &decoder)
                guard st == 0 else { print("no decoder (\(st))"); return }
                VTSessionSetProperty(decoder!, key: kVTDecompressionPropertyKey_RealTime, value: (flag("realtime") ? kCFBooleanTrue : kCFBooleanFalse)!)
            }
            format = f
        }
        guard let decoder, let format else { return }
        let bytes = r.rest(); var block: CMBlockBuffer?, s: CMSampleBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: 0, blockBufferOut: &block)
        guard let block else { return }
        bytes.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) }
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: [bytes.count], sampleBufferOut: &s)
        let t = nowMS()
        VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: s!, flags: flag("realtime") ? [._EnableAsynchronousDecompression, ._1xRealTimePlayback] : [._EnableAsynchronousDecompression], infoFlagsOut: nil) { st, _, img, _, _ in
            guard st == 0, let img else { self.lock.lock(); self.next = 0; self.lock.unlock(); return }
            self.decode.add(nowMS() - t); let taken = Double(stamp) / 1000 - self.ahead; self.drawQ.async { self.draw(img, taken) }
        }
    }
    var onFrame: ((CVPixelBuffer) -> Void)?, onScene: ((UInt8, [Double]) -> Void)?, onShownFrame: ((Int, Int, Double) -> Void)?, onApplied: ((UInt32, Double) -> Void)?, onTaken: ((Double, Double) -> Void)?, drawn = 0 // for experiments
    /// Show scrolls before the other Mac's picture of them arrives.
    var predict = false, pointer = CGPoint.zero, restX = 0.0, restY = 0.0, texture: (CVPixelBuffer, CVMetalTexture)?
    let guess = Ahead(); var deaf = 0.0, held = 0.0, leap = false // for tests: a link that loses or holds up everything until then; and no catching up smoothly
    private var line: [(CVPixelBuffer, CVMetalTexture, Double, Int)] = [], current = 0
    private var waiting = 0, waitingSince = 0.0, again = false
    func draw(_ px: CVPixelBuffer, _ taken: Double) {
        onFrame?(px); drawn += 1
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px); picture = CGSize(width: w, height: h)
        var ref: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache!, px, nil, .bgra8Unorm, w, h, 0, &ref)
        guard let ref else { return }
        line.append((px, ref, taken, drawn)); if line.count > 30 { line.removeFirst() }
        render(); count += 1; shown += 1
        if !pictured { pictured = true; onPicture() }
        if !first, talk { first = true; print(String(format: "first picture after %.0f ms, asked again for %d", nowMS() - joined, nacks)) }
    }
    /// Draws the next picture, or the last one again. Never lets drawings queue up for the screen: past two, the next one waits.
    /// Pictures held up on the way arrive all at once; showing only the newest would make the screen leap, so catch up over a few.
    func render() {
        if waiting >= 2, nowMS() - waitingSince < 100 { again = true; return }
        if !line.isEmpty {
            let step = line.count < 3 || leap ? line.count : (line.count + 1) / 2, now = line[step - 1]; line.removeFirst(step)
            texture = (now.0, now.1); current = now.3; if predict { guess.picture(now.0, taken: now.2) }
        }
        guard let (px, ref) = texture else { return }
        again = !line.isEmpty
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px)
        guard let tex = CVMetalTextureGetTexture(ref), let dr = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
        let p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = dr.texture; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        let e = cb.makeRenderCommandEncoder(descriptor: p)!, k = min(Double(dr.texture.width) / Double(w), Double(dr.texture.height) / Double(h))
        let sx = Float(Double(w) * k / Double(dr.texture.width)), sy = Float(Double(h) * k / Double(dr.texture.height))
        e.setRenderPipelineState(pipe); e.setFragmentTexture(tex, index: 0)
        func quad(_ to: SIMD4<Double>, _ from: SIMD4<Double>) { var q = [SIMD4<Float>(sx, sy, 0, 0), SIMD4<Float>(to), SIMD4<Float>(from)]; e.setVertexBytes(&q, length: 48, index: 0); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4) }
        quad([0, 0, 1, 1], [0, 0, 1, 1])
        var shift = 0
        if predict { lock.lock(); let stalled = !unacked.isEmpty || pending.contains { $0.value.missing > 0 }; lock.unlock(); shift = guess.shift(stalled: stalled) }
        if shift != 0 {
            let a = guess.moving(w, h), l = a[0] / Double(w), r = a[2] / Double(w), t = a[1] / Double(h), b = a[3] / Double(h), d = max(t - b, min(b - t, Double(shift) / Double(h)))
            quad([l, max(t, t + d), r, min(b, b + d)], [l, max(t, t - d), r, min(b, b - d)])
            let y = (Double(guess.plainRow(px, top: d > 0, a)) + 0.5) / Double(h) // what isn't known yet, in the page's own colours
            quad(d > 0 ? [l, t, r, t + d] : [l, b + d, r, b], [l, y, r, y])
        }
        e.endEncoding()
        let t = nowMS(), id = current
        waiting = nowMS() - waitingSince < 100 ? waiting + 1 : 1; waitingSince = t
        dr.addPresentedHandler { d in self.drawQ.async { self.waiting = max(0, self.waiting - 1); if self.again { self.render() } }; if d.presentedTime > 0 { self.onShownFrame?(id, shift, nowMS() - (CACurrentMediaTime() - d.presentedTime) * 1000); self.lock.lock(); self.toScreen.add(nowMS() - t - (CACurrentMediaTime() - d.presentedTime) * 1000); self.lock.unlock() } }
        cb.present(dr); cb.addCompletedHandler { _ in _ = (px, ref) }; cb.commit()
    }
}
