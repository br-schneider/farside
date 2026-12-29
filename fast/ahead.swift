// Shows a scroll before the other Mac's picture of it arrives. The decisions are made in ../predict (Blood); this feeds it
// pictures and scrolls, and says how far to move the scrolling area. Everything here runs on the drawing queue.
import CoreVideo
import Foundation

final class Ahead {
    private var g = predict_Guess(), old: [UInt8] = [], now: [UInt8] = [], last: CVPixelBuffer?, box = (0, 0, 0, 0), sampled = false
    private(set) var area: [Double] = [], took = Stage()
    private let bins = 24
    var right: Int { Int(g.right) }; var wrong: Int { Int(g.wrong) }; var lag: Double { Double(g.lag) }
    init() { predict_reset(&g, 0) }

    /// What the other Mac says is under the pointer: 0 nothing that scrolls, 1 something, 2 something whose length is known.
    func scene(_ kind: UInt8, _ v: [Double]) {
        guard v.count == 8, kind > 0, v[2] > 0, v[3] > 0, v[7] > 0 else { if !area.isEmpty { area = []; predict_reset(&g, 0) }; return }
        if area.isEmpty || zip(area, v).prefix(4).contains(where: { abs($0 - $1) > 0.0005 }) { predict_reset(&g, 1); sampled = false }
        area = v
        if kind == 2, v[5] > 0 { predict_room(&g, Int32(clamping: Int(v[4] * v[7])), Int32(clamping: Int((v[5] - v[4]) * v[7]))) } else { predict_room(&g, -1, -1) }
    }
    private func sample(_ px: CVPixelBuffer, _ out: inout [UInt8]) -> Bool {
        let W = Double(CVPixelBufferGetWidth(px)), H = Double(CVPixelBufferGetHeight(px))
        let x0 = Int(max(0, area[0]) * W) + 4, x1 = Int(min(1, area[0] + area[2]) * W) - 36, y0 = Int(max(0, area[1]) * H) + 2, y1 = Int(min(1, area[1] + area[3]) * H) - 2
        guard x1 - x0 >= bins * 4, y1 - y0 >= 60 else { return false }
        box = (x0, y0, x1 - x0, y1 - y0)
        guard CVPixelBufferLockBaseAddress(px, .readOnly) == 0 else { return false }; defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        guard let p = CVPixelBufferGetBaseAddress(px) else { return false }
        let row = CVPixelBufferGetBytesPerRow(px), n = bins * (y1 - y0); if out.count != n { out = [UInt8](repeating: 0, count: n) }
        predict_sample(p.assumingMemoryBound(to: UInt8.self), row * CVPixelBufferGetHeight(px), UInt32(row), UInt32(x0), UInt32(y0), UInt32(x1 - x0), UInt32(y1 - y0), UInt32(bins), &out, out.count)
        return true
    }
    func applied(_ n: UInt32, _ t: Double) { predict_applied(&g, n, t) }
    func forget() { area = []; sampled = false; predict_reset(&g, 0) }
    func scrolled(_ points: Double, number: UInt32, at p: CGPoint) {
        guard !area.isEmpty, p.x >= area[0], p.x <= area[0] + area[2], p.y >= area[1], p.y <= area[1] + area[3], let last else { return }
        if !sampled { sampled = sample(last, &old) }
        if sampled { predict_ask(&g, number, Int32(clamping: Int(points * area[7]))) }
    }
    /// `taken`: when the other Mac took it, on our clock.
    func picture(_ px: CVPixelBuffer, taken: Double) {
        last = px
        guard g.waiting > 0, sampled, !area.isEmpty else { sampled = false; return }
        let t = nowMS()
        guard sample(px, &now) else { sampled = false; return }
        _ = predict_frame(&g, taken, old, old.count, now, now.count, UInt32(bins)); swap(&old, &now); took.add(nowMS() - t)
    }
    func shift(stalled: Bool) -> Int { area.isEmpty ? 0 : Int(predict_shift(&g, nowMS(), stalled ? 1 : 0)) }
    /// The part that moves, in pixels of the picture: the scrolling area less the headers and sidebars that stay put. Left, top, right, bottom.
    func moving(_ w: Int, _ h: Int) -> SIMD4<Double> {
        let W = Double(w), H = Double(h), strip = box.2 / bins / 4 * 4
        var l = max(0, area[0]) * W, t = max(0, area[1]) * H, r = min(1, area[0] + area[2]) * W, b = min(1, area[1] + area[3]) * H
        if g.fixed_left > 0 { l = Double(box.0 + Int(g.fixed_left) * strip) }; if g.fixed_right > 0 { r = Double(box.0 + (bins - Int(g.fixed_right)) * strip) }
        if g.fixed_top > 0 { t = Double(box.1 + Int(g.fixed_top)) }; if g.fixed_bottom > 0 { b = Double(box.1 + box.3 - Int(g.fixed_bottom)) }
        return [l.rounded(), t.rounded(), r.rounded(), b.rounded()]
    }
    var fixed: String { "top \(g.fixed_top) bottom \(g.fixed_bottom) left \(g.fixed_left) right \(g.fixed_right) of \(bins)" }
}
