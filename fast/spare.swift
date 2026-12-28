// Spare packets: any k of a block's k + m packets rebuild it (Reed-Solomon over GF(256), Cauchy matrix).
import Foundation

enum Spare {
    static let block = 64, chunk = 1150
    private static let logs: (exp: [UInt8], log: [Int]) = {
        var e = [UInt8](repeating: 0, count: 512), l = [Int](repeating: 0, count: 256), x = 1
        for i in 0..<255 { e[i] = UInt8(x); e[i + 255] = UInt8(x); l[x] = i; x <<= 1; if x > 255 { x ^= 0x11d } }
        return (e, l)
    }()
    static func mul(_ a: UInt8, _ b: UInt8) -> UInt8 { a == 0 || b == 0 ? 0 : logs.exp[logs.log[Int(a)] + logs.log[Int(b)]] }
    static func inv(_ a: UInt8) -> UInt8 { logs.exp[255 - logs.log[Int(a)]] }
    /// How much of data packet `i` goes into spare packet `j`. Never zero, and any square part inverts.
    static func share(_ j: Int, _ i: Int) -> UInt8 { inv(UInt8(128 + j) ^ UInt8(i)) }
    static func add(_ c: UInt8, _ from: Data, into to: inout [UInt8]) {
        guard c != 0 else { return }
        var t = [UInt8](repeating: 0, count: 256); for v in 1..<256 { t[v] = mul(c, UInt8(v)) }
        t.withUnsafeBufferPointer { t in from.withUnsafeBytes { f in to.withUnsafeMutableBufferPointer { o in for n in 0..<min(f.count, o.count) { o[n] ^= t[Int(f[n])] } } } }
    }
    static func make(_ data: [Data], _ m: Int) -> [Data] {
        (0..<m).map { j in var o = [UInt8](repeating: 0, count: chunk); for (i, d) in data.enumerated() { add(share(j, i), d, into: &o) }; return Data(o) }
    }
    /// Fills the holes in one block. The rebuilt packets come back at full length.
    static func rebuild(_ data: [Data?], _ spares: [Int: Data]) -> [Int: Data]? {
        let holes = data.indices.filter { data[$0] == nil }, e = holes.count
        guard e > 0, spares.count >= e else { return nil }
        let rows = Array(spares.sorted { $0.key < $1.key }.prefix(e))
        var a = rows.map { r in holes.map { share(r.key, $0) } }
        var b = rows.map { r -> [UInt8] in var s = [UInt8](r.value); for (i, d) in data.enumerated() { if let d { add(share(r.key, i), d, into: &s) } }; return s }
        for c in 0..<e {
            guard let p = (c..<e).first(where: { a[$0][c] != 0 }) else { return nil }
            a.swapAt(c, p); b.swapAt(c, p)
            let k = inv(a[c][c]); a[c] = a[c].map { mul(k, $0) }; var one = [UInt8](repeating: 0, count: chunk); add(k, Data(b[c]), into: &one); b[c] = one
            for r in 0..<e where r != c && a[r][c] != 0 { let f = a[r][c]; for x in 0..<e { a[r][x] ^= mul(f, a[c][x]) }; add(f, Data(b[c]), into: &b[r]) }
        }
        return Dictionary(uniqueKeysWithValues: zip(holes, b.map { Data($0) }))
    }
}
