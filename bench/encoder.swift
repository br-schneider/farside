// How long the video chip takes per frame, encoder alone, on moving synthetic pictures.
import VideoToolbox
import Foundation
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
func pic(_ w: Int, _ h: Int, _ fmt: OSType) -> [CVPixelBuffer] {
    (0..<12).map { n in
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, fmt, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        CVPixelBufferLockBaseAddress(b!, [])
        for p in 0..<CVPixelBufferGetPlaneCount(b!) {
            let a = CVPixelBufferGetBaseAddressOfPlane(b!, p)!.assumingMemoryBound(to: UInt8.self), r = CVPixelBufferGetBytesPerRowOfPlane(b!, p)
            for y in 0..<CVPixelBufferGetHeightOfPlane(b!, p) { for x in 0..<r { // text-like rows that scroll
                let yy = y + n * 6; a[y * r + x] = p > 0 ? 128 : ((yy / 14) % 2 == 0 && ((x &* 2654435761 >> 5) ^ (yy / 28 &* 40503)) & 7 < 3 ? 30 : 235) } }
        }
        CVPixelBufferUnlockBaseAddress(b!, []); return b!
    }
}
func run(_ name: String, _ w: Int, _ h: Int, _ fps: Int, _ mbps: Int, chroma444: Bool, lowLatency: Bool) {
    var spec: [CFString: Any] = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
    if lowLatency { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
    var s: VTCompressionSession?
    let st = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_HEVC, encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s)
    guard st == 0, let s else { print(name, "- not available (\(st))"); return }
    func set(_ k: CFString, _ v: Any) -> OSStatus { VTSessionSetProperty(s, key: k, value: v as CFTypeRef) }
    _ = set(kVTCompressionPropertyKey_RealTime, true); _ = set(kVTCompressionPropertyKey_AllowFrameReordering, false)
    _ = set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, true); _ = set(kVTCompressionPropertyKey_ExpectedFrameRate, fps)
    _ = set(kVTCompressionPropertyKey_AverageBitRate, mbps * 1_000_000); _ = set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 100000)
    let prof = set(kVTCompressionPropertyKey_ProfileLevel, chroma444 ? "HEVC_Main444_AutoLevel" : "HEVC_Main_AutoLevel")
    let ps = pic(w, h, chroma444 ? kCVPixelFormatType_444YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
    let lock = NSLock(); var took: [Double] = [], bytes = 0, bad = 0
    VTCompressionSessionPrepareToEncodeFrames(s)
    let n = fps * 4, start = now()
    for i in 0..<n {
        let due = start + Double(i) * 1000 / Double(fps); while now() < due { usleep(200) }
        let t = now()
        VTCompressionSessionEncodeFrame(s, imageBuffer: ps[i % 12], presentationTimeStamp: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)), duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { st, _, out in
            lock.lock(); if st == 0, let out { took.append(now() - t); bytes += CMSampleBufferGetTotalSampleSize(out) } else { bad += 1 }; lock.unlock() }
    }
    VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
    let e = now() - start; took.sort()
    guard took.count > 10 else { print(name, "- produced \(took.count) frames, \(bad) dropped"); return }
    print(String(format: "%@  %4.0f fps out  median %5.1f ms  p95 %5.1f  worst %5.1f  %5.1f Mbps  dropped %d%@", name, Double(took.count) / e * 1000, took[took.count / 2], took[took.count * 95 / 100], took.last!, Double(bytes) * 8 / e / 1000, bad, prof == 0 ? "" : "  (profile refused \(prof))"))
}
for (w, h) in [(1920, 1080), (3024, 1964)] { for fps in [60, 120] {
    run("\(w)x\(h)@\(fps) 4:4:4 normal     ", w, h, fps, 50, chroma444: true, lowLatency: false)
    run("\(w)x\(h)@\(fps) 4:2:0 low-latency", w, h, fps, 50, chroma444: false, lowLatency: true)
} }
run("3024x1964@60 4:4:4 low-latency", 3024, 1964, 60, 50, chroma444: true, lowLatency: true)
