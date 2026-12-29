// Spare packets: any k of a block's k + m packets rebuild it. The math is in Blood (spare/); this hands it the packets.
import Foundation

enum Spare {
    static let block = 64, chunk = 1150, most = 32
    /// The spares for one block. `data` is its packets end to end; only the last may be short.
    static func make(_ data: Data, _ m: Int) -> [Data] {
        var out = Data(count: m * chunk)
        let ok = data.withUnsafeBytes { d in out.withUnsafeMutableBytes { o in spare_make(d.bindMemory(to: UInt8.self).baseAddress, d.count, UInt32(m), o.bindMemory(to: UInt8.self).baseAddress, o.count) } }
        return ok == 1 ? (0..<m).map { out.subdata(in: $0 * chunk..<($0 + 1) * chunk) } : []
    }
    /// Fills the holes in one block. The rebuilt packets come back at full length.
    static func rebuild(_ data: [Data?], _ spares: [Int: Data]) -> [Int: Data]? {
        let holes = data.indices.filter { data[$0] == nil }, e = holes.count
        guard e > 0, e <= most, spares.count >= e else { return nil }
        var all = [UInt8](repeating: 0, count: data.count * chunk), left = [UInt8](repeating: 0, count: e * chunk), out = left
        func put(_ d: Data, _ at: Int, _ to: inout [UInt8]) { to.withUnsafeMutableBytes { t in _ = d.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: t[at * chunk..<(at + 1) * chunk])) } }
        for (i, d) in data.enumerated() { if let d { put(d, i, &all) } }
        let rows = spares.sorted { $0.key < $1.key }.prefix(e)
        for (r, s) in rows.enumerated() { put(s.value, r, &left) }
        let have = data.map { UInt8($0 == nil ? 0 : 1) }, which = rows.map { UInt8($0.key) }
        guard spare_rebuild(all, all.count, have, have.count, left, left.count, which, which.count, &out, out.count) == 1 else { return nil }
        return Dictionary(uniqueKeysWithValues: holes.enumerated().map { ($1, Data(out[$0 * chunk..<($0 + 1) * chunk])) })
    }
}
