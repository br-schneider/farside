// The encrypted UDP link both ends share.
// Login: both sides hold one 32-byte key, installed over SSH. Each session does a fresh X25519
// exchange authenticated by it, so a recorded session can't be opened later even if the key leaks.
import CryptoKit
import Foundation

func nowMS() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
func stop(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }
func arg(_ n: String) -> String? { let a = CommandLine.arguments; return a.firstIndex(of: "--" + n).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
func flag(_ n: String) -> Bool { CommandLine.arguments.contains("--" + n) }

func sharedKey(_ from: String? = arg("key")) -> SymmetricKey {
    let path = from ?? NSHomeDirectory() + "/.config/mac-screen-sharing/key"
    var st = stat()
    guard stat(path, &st) == 0, st.st_mode & 0o077 == 0, let d = FileManager.default.contents(atPath: path), d.count == 32 else { stop("need a 32-byte key only you can read at \(path)") }
    return SymmetricKey(data: d)
}

/// A pairing code is 100 random bits in 20 letters and digits, so it can't be guessed even by someone who
/// recorded a session. Both Macs turn it into the 32-byte key. Easily confused characters are left out.
enum Pairing {
    static let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    static func make() -> String { var g = SystemRandomNumberGenerator(); let c = (0..<20).map { _ in letters[Int(g.next() & 31)] }; return stride(from: 0, to: 20, by: 5).map { String(c[$0..<($0 + 5)]) }.joined(separator: "-") }
    static func key(_ typed: String) -> Data? {
        let c = typed.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard c.count == 20, c.allSatisfy({ letters.contains($0) }) else { return nil }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(c.utf8)), salt: Data("mac-screen-sharing pairing 1".utf8), info: Data(), outputByteCount: 32).withUnsafeBytes { Data($0) }
    }
}

struct Writer {
    var d = Data()
    mutating func u8(_ v: UInt8) { d.append(v) }
    mutating func u16(_ v: Int) { d.append(UInt8(truncatingIfNeeded: v >> 8)); d.append(UInt8(truncatingIfNeeded: v)) }
    mutating func u32(_ v: UInt32) { for s in [24, 16, 8, 0] { d.append(UInt8(truncatingIfNeeded: v >> UInt32(s))) } }
    mutating func u64(_ v: UInt64) { u32(UInt32(v >> 32)); u32(UInt32(truncatingIfNeeded: v)) }
    mutating func f32(_ v: Float) { u32(v.bitPattern) }
}
struct Reader { // every read is bounds-checked; a short packet is dropped
    let b: [UInt8]; var i = 0
    init(_ d: Data) { b = [UInt8](d) }
    var left: Int { b.count - i }
    mutating func u8() -> UInt8? { guard left >= 1 else { return nil }; i += 1; return b[i - 1] }
    mutating func u16() -> Int? { guard left >= 2 else { return nil }; i += 2; return Int(b[i - 2]) << 8 | Int(b[i - 1]) }
    mutating func u32() -> UInt32? { guard let a = u16(), let c = u16() else { return nil }; return UInt32(a) << 16 | UInt32(c) }
    mutating func u64() -> UInt64? { guard let a = u32(), let c = u32() else { return nil }; return UInt64(a) << 32 | UInt64(c) }
    mutating func f32() -> Float? { u32().map { Float(bitPattern: $0) } }
    mutating func rest() -> Data { defer { i = b.count }; return Data(b[i...]) }
}

/// One direction pair of a running session. Sealing is locked; opening happens on one thread.
final class Sealer {
    private let out: SymmetricKey, into: SymmetricKey, lock = NSLock()
    var newest: UInt64 { top }
    private(set) var latest: UInt64 = 0 // the number of the packet opened last
    private var sent: UInt64 = 0, top: UInt64 = 0, seen = Set<UInt64>()
    init(out: SymmetricKey, into: SymmetricKey) { self.out = out; self.into = into }
    private func nonce(_ n: UInt64) -> AES.GCM.Nonce { var w = Writer(); w.u32(0); w.u64(n); return try! AES.GCM.Nonce(data: w.d) }
    func seal(_ m: Data) -> Data {
        lock.lock(); sent += 1; let n = sent; lock.unlock()
        var h = Writer(); h.u8(3); h.u64(n)
        let box = try! AES.GCM.seal(m, using: out, nonce: nonce(n), authenticating: h.d)
        return h.d + box.ciphertext + box.tag
    }
    func open(_ p: Data) -> Data? {
        guard p.count >= 26, p.first == 3 else { return nil }
        let p = Data(p); var r = Reader(p.prefix(9)); _ = r.u8(); let n = r.u64()!
        guard n > top || top - n < 4096, !seen.contains(n), let box = try? AES.GCM.SealedBox(nonce: nonce(n), ciphertext: p[9..<(p.count - 16)], tag: p.suffix(16)),
              let m = try? AES.GCM.open(box, using: into, authenticating: p.prefix(9)) else { return nil }
        seen.insert(n); top = max(top, n); latest = n
        if seen.count > 8192 { seen = seen.filter { top - $0 < 4096 } }
        return m
    }
}

enum Hello {
    static func client(_ me: Curve25519.KeyAgreement.PrivateKey, _ key: SymmetricKey) -> Data {
        var w = Writer(); w.u8(1); w.d.append(me.publicKey.rawRepresentation); w.u64(UInt64(Date().timeIntervalSince1970))
        return w.d + Data(HMAC<SHA256>.authenticationCode(for: w.d, using: key))
    }
    static func check(_ p: Data, _ key: SymmetricKey, over prefix: Data = Data()) -> Data? { // body without its code
        let p = Data(p); guard p.count > 32 else { return nil }
        let body = p.prefix(p.count - 32)
        return HMAC<SHA256>.isValidAuthenticationCode(p.suffix(32), authenticating: prefix + body, using: key) ? Data(body) : nil
    }
    static func host(_ me: Curve25519.KeyAgreement.PrivateKey, answering hello: Data, _ key: SymmetricKey) -> Data {
        let body = Data([2]) + me.publicKey.rawRepresentation
        return body + Data(HMAC<SHA256>.authenticationCode(for: hello + body, using: key))
    }
    static func keys(_ me: Curve25519.KeyAgreement.PrivateKey, _ peer: Data, _ hello: Data, _ reply: Data, _ key: SymmetricKey, isHost: Bool) -> Sealer? {
        guard let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer), let s = try? me.sharedSecretFromKeyAgreement(with: pub) else { return nil }
        let salt = key.withUnsafeBytes { Data($0) }, all = Data(SHA256.hash(data: hello + reply))
        func k(_ n: String) -> SymmetricKey { s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data(n.utf8) + all, outputByteCount: 32) }
        let h = k("host to viewer"), v = k("viewer to host")
        return isHost ? Sealer(out: h, into: v) : Sealer(out: v, into: h)
    }
}

extension sockaddr_in {
    var isPrivate: Bool {
        let a = UInt32(bigEndian: sin_addr.s_addr)
        return a >> 24 == 10 || a >> 24 == 127 || a >> 20 == 0xac1 || a >> 16 == 0xc0a8 || a >> 16 == 0xa9fe || a >> 22 == 0x191
    }
}

final class UDP {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    static func address(_ host: String, _ port: UInt16) -> sockaddr_in { find(host, port) ?? { stop("can't find \(host)") }() }
    static func find(_ host: String, _ port: UInt16) -> sockaddr_in? {
        var hint = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hint.ai_family = AF_INET; hint.ai_socktype = SOCK_DGRAM
        guard getaddrinfo(host, String(port), &hint, &list) == 0, let l = list else { return nil }
        defer { freeaddrinfo(list) }
        return l.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
    }
    init() {
        var big: Int32 = 4 << 20
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &big, 4); setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &big, 4)
        var cls: Int32 = 700 /* interactive video */; setsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &cls, 4)
    }
    func bind(_ a: sockaddr_in) { var a = a; guard withUnsafePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, 16) } }) == 0 else { stop("port in use or address not here") } }
    var refused = 0, bytes = 0 // packets macOS wouldn't take, and bytes sent
    @discardableResult func send(_ d: Data, _ to: sockaddr_in) -> Bool {
        var to = to
        let n = d.withUnsafeBytes { p in withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, p.baseAddress, p.count, 0, $0, 16) } } }
        if n < 0 { refused += 1; lastError = errno } else { bytes += n }
        return n >= 0
    }
    var lastError: Int32 = 0
    func receive() -> (Data, sockaddr_in)? {
        var buf = [UInt8](repeating: 0, count: 2048), from = sockaddr_in(), len = socklen_t(16)
        let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, 2048, 0, $0, &len) } }
        return n > 0 ? (Data(buf[0..<n]), from) : nil
    }
}

struct Stage { // median and p95 of one step
    var v: [Double] = []
    mutating func add(_ x: Double) { v.append(x); if v.count > 4000 { v.removeFirst(2000) } }
    var text: String { guard !v.isEmpty else { return "-" }; let s = v.sorted(); return String(format: "%.1f/%.1f", s[s.count / 2], s[s.count * 95 / 100]) }
}
