// A bare viewer for measuring the fast link. The real app will do this from Blood once it's proven.
// usage: viewer HOST [--port N] [--key FILE] [--seconds N] [--lose PERCENT] [--narrow MBPS]
import AppKit
import CryptoKit
import Metal
import QuartzCore
import VideoToolbox
setvbuf(stdout, nil, _IOLBF, 0)
let key = sharedKey(), to = UDP.address(CommandLine.arguments[1], UInt16(arg("port") ?? "60003")!), lose = Double(arg("lose") ?? "0")!, narrow = Double(arg("narrow") ?? "0")!
let app = NSApplication.shared
app.setActivationPolicy(.regular)

final class Partial { var parts: [Data?], missing: Int, isKey = false, stamp: UInt64 = 0, last = nowMS(), asked = 0.0, born = nowMS(), high = 0, holeSince: Double?, unknown = false, spares: [Int: [Int: Data]] = [:], tail = 0, tries = 0.0; init(_ n: Int) { parts = Array(repeating: nil, count: n); missing = n } }

final class Viewer {
    let udp = UDP(), lock = NSLock(), me = Curve25519.KeyAgreement.PrivateKey(), dev = MTLCreateSystemDefaultDevice()!, layer = CAMetalLayer()
    lazy var queue = dev.makeCommandQueue()!
    var pipe: MTLRenderPipelineState!, cache: CVMetalTextureCache?, sealer: Sealer?, hello = Data()
    var pending: [UInt32: Partial] = [:], next: UInt32 = 0, askedKey = 0.0, format: CMFormatDescription?, decoder: VTDecompressionSession?
    var unacked: [(UInt32, Data)] = [], seq: UInt32 = 0
    var queued = 0.0, queuedAt = 0.0, joined = 0.0, first = false, toScreen = Stage(), trips = Stage(), bestTrip = 1e9, lastTrip = 10.0, ahead = 0.0, whole = Stage(), decode = Stage(), count = 0, nacks = 0, dropped = 0, mended = 0, arrived = 0, lossTop: UInt64 = 0, loss = 0.0, picture = CGSize.zero, sameClock = false
    let shape = { () -> (Int, Int, Int) in let s = NSScreen.main!; return (Int(s.frame.width), Int(s.frame.height), min(120, max(30, s.maximumFramesPerSecond))) }()
    let drawQ = DispatchQueue(label: "draw", qos: .userInteractive)

    init() {
        layer.device = dev; layer.pixelFormat = .bgra8Unorm; layer.framebufferOnly = true; layer.maximumDrawableCount = 3
        layer.displaySyncEnabled = false; layer.isOpaque = true; layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        CVMetalTextureCacheCreate(nil, nil, dev, nil, &cache)
        let lib = try! dev.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        struct V { float4 p [[position]]; float2 t; };
        vertex V vs(uint i [[vertex_id]], constant float2 &s [[buffer(0)]]) { float2 q = float2(i & 1, i >> 1); V o; o.p = float4((q * 2 - 1) * s, 0, 1); o.t = float2(q.x, 1 - q.y); return o; }
        fragment float4 fs(V v [[stage_in]], texture2d<float> x [[texture(0)]]) { return x.sample(sampler(filter::linear), v.t); }
        """, options: nil)
        let d = MTLRenderPipelineDescriptor(); d.vertexFunction = lib.makeFunction(name: "vs"); d.fragmentFunction = lib.makeFunction(name: "fs"); d.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipe = try! dev.makeRenderPipelineState(descriptor: d)
    }
    func start() {
        hello = Hello.client(me, key)
        Thread { Thread.current.qualityOfService = .userInteractive; while true { if let (p, _) = self.udp.receive() { autoreleasepool { self.got(p) } } } }.start()
        udp.send(hello, to)
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "tick", qos: .userInteractive)); t.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .microseconds(500))
        var n = 0
        t.setEventHandler { n += 1; self.tick(n) }; t.resume(); timer = t
    }
    var timer: DispatchSourceTimer?
    func send(_ m: Data) { if let s = sealer { udp.send(s.seal(m), to) } }
    func input(_ kind: UInt8, _ a: Double, _ b: Double, _ c: UInt32) {
        lock.lock(); seq += 1; var w = Writer(); w.u32(seq); w.u8(kind); w.f32(Float(a)); w.f32(Float(b)); w.u32(c)
        if kind == 0, let l = unacked.last, l.1[l.1.startIndex + 4] == 0 { unacked.removeLast() } // only the newest position matters
        unacked.append((seq, w.d)); if unacked.count > 60 { unacked.removeFirst() }; lock.unlock(); flush()
    }
    func flush() { lock.lock(); let m = Data([20]) + unacked.reduce(Data()) { $0 + $1.1 }; lock.unlock(); send(m) }

    func got(_ p: Data) {
        if p.first == 2, sealer == nil {
            guard let body = Hello.check(p, key, over: hello), let s = Hello.keys(me, Data(body.dropFirst()), hello, p, key, isHost: false) else { return }
            sealer = s; joined = nowMS(); send(Data([23])); print("connected"); return
        }
        guard let m = sealer?.open(p) else { return }
        if lose > 0, Double.random(in: 0..<100) < lose { dropped += 1; return }
        if narrow > 0 { // stands in for a link that drops what doesn't fit in its queue, so bursts hurt and steady traffic doesn't
            let t = nowMS(); queued = max(0, queued - (t - queuedAt) * narrow * 125); queuedAt = t
            if queued + Double(p.count) > 128_000 { dropped += 1; return }
            queued += Double(p.count)
        }
        arrived += 1
        var r = Reader(m)
        switch r.u8() {
        case 10:
            guard let f = r.u32(), let i = r.u16(), let n = r.u16(), let k = r.u8(), let ts = r.u64(), n > 0, i < n else { return }
            lock.lock(); defer { lock.unlock() }
            guard f >= next, f < next &+ 600 || next == 0 else { return }
            let q = known(f, n)
            guard q.parts.count == n, q.parts[i] == nil else { return }
            q.parts[i] = r.rest(); q.missing -= 1; q.high = max(q.high, i)
            q.holeSince = q.parts.count - q.missing < q.high + 1 ? (q.holeSince ?? nowMS()) : nil
            q.isKey = k == 1; q.stamp = ts; q.last = nowMS()
            mend(q, i / Spare.block * Spare.block)
            drain()
        case 13:
            guard let f = r.u32(), let n = r.u16(), let k = r.u8(), let ts = r.u64(), let b = r.u16(), let j = r.u8(), let tail = r.u16(), n > 0, b < n, b % Spare.block == 0, j < 64, tail > 0, tail <= Spare.chunk, r.left == Spare.chunk else { return }
            lock.lock(); defer { lock.unlock() }
            guard f >= next, f < next &+ 600 || next == 0 else { return }
            let q = known(f, n); guard q.parts.count == n else { return }
            q.isKey = k == 1; q.stamp = ts; q.last = nowMS(); q.tail = tail; q.spares[b, default: [:]][Int(j)] = r.rest()
            mend(q, b); drain()
        case 11:
            guard let f = r.u32(), let n = r.u16(), n > 0 else { return }
            lock.lock(); if f >= next, next != 0 || pending[f] == nil { _ = known(f, n) }; lock.unlock()
        case 25: // clock difference, from the quickest round trip lately
            guard let t = r.u64(), let h = r.u64() else { return }
            let now = nowMS(), trip = now - Double(t) / 1000; trips.add(trip); lastTrip = trip
            if trip < bestTrip { bestTrip = trip; ahead = Double(h) / 1000 - (now - trip / 2) } else { bestTrip += 0.02 }
        case 12: guard let n = r.u32() else { return }; lock.lock(); unacked.removeAll { $0.0 <= n }; lock.unlock()
        default: break
        }
    }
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
        if sealer == nil { if n % 50 == 0 { hello = Hello.client(me, key); udp.send(hello, to) }; return }
        lock.lock()
        var ask: [Data] = []
        let top = pending.keys.max() ?? 0
        if next != 0, top > next { for f in next..<top where pending[f] == nil && top - f < 100 { let q = Partial(1); q.unknown = true; pending[f] = q } } // whole pictures lost
        // Late is not lost. Ask only for holes that later packets have already passed, or after a real silence.
        // Repairs must never be able to flood the link: old pictures are given up on, each one is asked for
        // less often every time, and a tick asks for only so much in all.
        pending = pending.filter { $0.key + 100 > top && t - $0.value.born < 700 }
        var budget = 250
        // A full picture on its way replaces everything before it, so ask for nothing older, and for no second one while it moves.
        let coming = pending.filter { $0.value.isKey && $0.value.missing > 0 }.max { $0.key < $1.key }
        for (f, q) in pending.sorted(by: { $0.key < $1.key }) where budget > 0 && q.missing > 0 && t - q.asked > max(20, lastTrip * 1.5) * (1 + q.tries) {
            if let c = coming, f < c.key { continue }
            if next == 0, !q.isKey { continue } // nothing else can be shown until a keyframe is whole
            let quiet = t - q.last > (q.unknown ? 6 : 15)
            guard quiet || (!q.unknown && t - q.last > 2 && f < top) || q.holeSince.map({ t - $0 > 3 }) == true else { continue }
            var w = Writer(), n = 0; w.u8(21); w.u32(f)
            if q.unknown { for i in 0..<40 { w.u16(i) }; n = 40 } else { for (i, p) in q.parts.enumerated() where p == nil && (quiet || f < top || i < q.high) && n < min(budget, 500) { w.u16(i); n += 1 } }
            guard n > 0 else { continue }
            q.asked = t; q.tries += 1; budget -= n; nacks += n; ask.append(w.d)
        }
        let stuck = next == 0 || pending.values.contains { t - $0.born > 250 }, resend = !unacked.isEmpty
        lock.unlock()
        for a in ask { send(a) }
        if stuck, !(coming.map { t - $0.value.last < 150 } ?? false), t - askedKey > max(300, lastTrip * 3) { askedKey = t; send(Data([22])) }
        if resend, n % 3 == 0 { flush() }
        if n % 50 == 0 { var w = Writer(); w.u8(24); w.u64(UInt64(t * 1000)); send(w.d) }
        if n % 50 == 25, let top = sealer?.newest { // loss, from the gaps in packet numbers; quick to rise, slow to fall
            let sent = Double(top - lossTop), got = Double(arrived); lossTop = top; arrived = 0
            if sent > 20 { let now = max(0, 1 - got / sent); loss = now > loss ? loss * 0.5 + now * 0.5 : loss * 0.9 + now * 0.1 }
            var w = Writer(); w.u8(26); w.u16(Int(loss * 1000)); w.u16(Int(sent > 20 ? max(0, 1 - got / sent) * 1000 : 0)); send(w.d)
        }
        if n % 125 == 0 { send(Data([23])) }
        if !first, n % 25 == 0 { var w = Writer(); w.u8(27); w.u16(shape.0); w.u16(shape.1); w.u8(UInt8(shape.2)); send(w.d) }
        if n % 250 == 0 { print("shown \(count) fps, captured to all here \(whole.text) ms, round trip \(trips.text) ms, decode \(decode.text) ms, to screen \(toScreen.text) ms, rebuilt \(mended), asked again for \(nacks), dropped on purpose \(dropped)"); count = 0 }
    }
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
            self.decode.add(nowMS() - t); self.drawQ.async { self.draw(img) }
        }
    }
    func draw(_ px: CVPixelBuffer) {
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px); picture = CGSize(width: w, height: h)
        var ref: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache!, px, nil, .bgra8Unorm, w, h, 0, &ref)
        guard let ref, let tex = CVMetalTextureGetTexture(ref), let dr = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
        let p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = dr.texture; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        let e = cb.makeRenderCommandEncoder(descriptor: p)!, k = min(Double(dr.texture.width) / Double(w), Double(dr.texture.height) / Double(h))
        var s = SIMD2<Float>(Float(Double(w) * k / Double(dr.texture.width)), Float(Double(h) * k / Double(dr.texture.height)))
        e.setRenderPipelineState(pipe); e.setVertexBytes(&s, length: 8, index: 0); e.setFragmentTexture(tex, index: 0); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4); e.endEncoding()
        let t = nowMS()
        dr.addPresentedHandler { d in if d.presentedTime > 0 { self.lock.lock(); self.toScreen.add(nowMS() - t - (CACurrentMediaTime() - d.presentedTime) * 1000); self.lock.unlock() } }
        cb.present(dr); cb.addCompletedHandler { _ in _ = (px, ref) }; cb.commit(); count += 1
        if !first { first = true; print(String(format: "first picture after %.0f ms, asked again for %d", nowMS() - joined, nacks)) }
    }
}
let viewer = Viewer()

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
