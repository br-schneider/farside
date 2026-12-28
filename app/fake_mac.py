#!/usr/bin/env python3
"""A stand-in for a Mac's screen sharing server, for testing the client on 127.0.0.1 only.

Written separately from the client, with its own AES and SRP, so the two can't share a mistake.
usage: fake_mac.py PORT [ok|wrong|imposter|tamper|weak]
"""
import hashlib, os, socket, struct, sys, threading, time, zlib

PORT, MODE = int(sys.argv[1]), (sys.argv[2] if len(sys.argv) > 2 else "ok")
PASSWORD = b"stand-in password"
W, H = 1280, 800

# --- AES-128, straight from FIPS 197
def xt(a): return ((a << 1) ^ 0x1B) & 0xFF if a & 0x80 else a << 1
def gm(a, b):
    r = 0
    while b:
        if b & 1: r ^= a
        a, b = xt(a), b >> 1
    return r
SB = [0] * 256
p = q = 1
while True:
    p = p ^ xt(p)
    q ^= q << 1; q ^= q << 2; q ^= q << 4; q &= 0xFF
    if q & 0x80: q ^= 0x09
    x = q ^ (q << 1 | q >> 7) ^ (q << 2 | q >> 6) ^ (q << 3 | q >> 5) ^ (q << 4 | q >> 4)
    SB[p] = (x ^ 0x63) & 0xFF
    if p == 1: break
SB[0] = 0x63
IS = [0] * 256
for i, v in enumerate(SB): IS[v] = i
M = {k: [gm(i, k) for i in range(256)] for k in (2, 3, 9, 11, 13, 14)}
class AES:
    def __init__(s, key):
        w = [list(key[i:i + 4]) for i in range(0, 16, 4)]; rc = 1
        for i in range(4, 44):
            t = w[i - 1]
            if i % 4 == 0: t = [SB[t[1]] ^ rc, SB[t[2]], SB[t[3]], SB[t[0]]]; rc = xt(rc)
            w.append([a ^ b for a, b in zip(w[i - 4], t)])
        s.k = [sum(w[i:i + 4], []) for i in range(0, 44, 4)]
    def enc(s, b):
        b = [x ^ y for x, y in zip(b, s.k[0])]
        for r in range(1, 11):
            b = [SB[b[(i + 4 * (i % 4)) % 16]] for i in range(16)]
            if r < 10:
                n = []
                for c in range(0, 16, 4):
                    a0, a1, a2, a3 = b[c:c + 4]
                    n += [M[2][a0] ^ M[3][a1] ^ a2 ^ a3, a0 ^ M[2][a1] ^ M[3][a2] ^ a3, a0 ^ a1 ^ M[2][a2] ^ M[3][a3], M[3][a0] ^ a1 ^ a2 ^ M[2][a3]]
                b = n
            b = [x ^ y for x, y in zip(b, s.k[r])]
        return bytes(b)
    def dec(s, b):
        b = [x ^ y for x, y in zip(b, s.k[10])]
        for r in range(9, -1, -1):
            b = [IS[b[(i - 4 * (i % 4)) % 16]] for i in range(16)]
            b = [x ^ y for x, y in zip(b, s.k[r])]
            if r:
                n = []
                for c in range(0, 16, 4):
                    a = b[c:c + 4]
                    n += [M[14][a[j]] ^ M[11][a[(j + 1) % 4]] ^ M[13][a[(j + 2) % 4]] ^ M[9][a[(j + 3) % 4]] for j in range(4)]
                b = n
        return bytes(b)
assert AES(bytes(range(16))).enc(bytes.fromhex("00112233445566778899aabbccddeeff")).hex() == "69c4e0d86a7b0430d8cdb78070b4c55a"
assert AES(bytes(range(16))).dec(bytes.fromhex("69c4e0d86a7b0430d8cdb78070b4c55a")).hex() == "00112233445566778899aabbccddeeff"
xor = lambda a, b: bytes(x ^ y for x, y in zip(a, b))

# --- the 4096-bit group: 2^4096 - 2^4032 - 1 + 2^64 * (floor(2^3966 pi) + 240904), per RFC 3526
def pi_bits(n):
    s = 1 << (n + 64)
    def atan(x):
        t = s // x; tot = t; k = 3; sg = -1
        while t: t //= x * x; tot += sg * (t // k); sg = -sg; k += 2
        return tot
    return (4 * (4 * atan(5) - atan(239))) >> 64
N = 2**4096 - 2**4032 - 1 + 2**64 * (pi_bits(3966) + 240904)
pad = lambda v: v.to_bytes(512, "big")
Hh = lambda *a: hashlib.sha512(b"".join(a)).digest()
num = lambda b: int.from_bytes(b, "big")

class Peer:
    def __init__(s, c): s.c, s.buf, s.open, s.lock = c, b"", None, threading.Lock()
    def raw(s, n):
        while len(s.buf) < n:
            d = s.c.recv(65536)
            if not d: raise EOFError
            s.buf += d
        r, s.buf = s.buf[:n], s.buf[n:]
        return r
    def encrypt_from_here(s, key, iv):
        s.aes, s.iv_in, s.iv_out, s.seq_in, s.seq_out, s.open, s.plain = AES(key), iv, iv, 0, 0, True, b""
    def read(s, n):
        while len(s.plain) < n:
            ln = struct.unpack(">H", s.raw(2))[0]; ct = s.raw(ln); pt = b""
            for i in range(0, ln, 16): pt += xor(s.aes.dec(ct[i:i + 16]), s.iv_in); s.iv_in = ct[i:i + 16]
            assert hashlib.sha1(struct.pack(">I", s.seq_in) + pt[:-20]).digest() == pt[-20:], "client record failed its check"
            s.seq_in += 1
            k = struct.unpack(">H", pt[:2])[0]; s.plain += pt[2:2 + k]
        r, s.plain = s.plain[:n], s.plain[n:]
        return r
    def send(s, m, tamper=False):
        with s.lock:
            for o in range(0, len(m), 30000):
                b = m[o:o + 30000]; pt = struct.pack(">H", len(b)) + b; pt += bytes(-(len(pt) + 20) % 16)
                pt += hashlib.sha1(struct.pack(">I", s.seq_out) + pt).digest(); s.seq_out += 1
                ct = b""
                for i in range(0, len(pt), 16): s.iv_out = s.aes.enc(xor(pt[i:i + 16], s.iv_out)); ct += s.iv_out
                if tamper: ct = ct[:20] + bytes([ct[20] ^ 1]) + ct[21:]
                s.c.sendall(struct.pack(">H", len(ct)) + ct)

def login(p):
    p.c.sendall(b"RFB 003.889\n"); assert p.raw(12) == b"RFB 003.889\n"
    p.c.sendall(bytes([4, 30, 33, 36, 35]) if MODE != "weak" else bytes([1, 30]))
    assert p.raw(1) == b"\x24"
    m = p.raw(struct.unpack(">I", p.raw(4))[0]); n = struct.unpack(">H", m[4:6])[0]; print("account:", m[6:6 + n].decode())
    salt, rounds, k = os.urandom(32), 50000, num(Hh(pad(N), pad(5)))
    pw = PASSWORD if MODE != "wrong" else b"something else"
    x = num(Hh(salt, Hh(b":", hashlib.pbkdf2_hmac("sha512", pw, salt, rounds, 128))))
    v = pow(5, x, N); b = num(os.urandom(64)); B = (k * v + pow(5, b, N)) % N
    opts = b"mda=SHA-512,replay_detection,conf+int=ChaCha20-Poly1305,kdf=SALTED-SHA512-PBKDF2"
    f = b"\0" + struct.pack(">H", 512) + pad(N) + b"\0\1\5" + bytes([32]) + salt + struct.pack(">H", 512) + pad(B) + struct.pack(">QH", rounds, len(opts)) + opts
    p.c.sendall(struct.pack(">II", len(f) + 4, len(f)) + f)
    m = p.raw(struct.unpack(">I", p.raw(4))[0])[4:]
    A = m[2:514]; M1 = m[515:579]
    S = pow(num(A) * pow(v, num(Hh(A, pad(B))), N), b, N); K = Hh(pad(S))
    if M1 != Hh(xor(Hh(pad(N)), Hh(pad(5))), Hh(b""), salt, A, pad(B), K):
        print("password refused"); p.c.sendall(struct.pack(">I", 1)); return None
    M2 = Hh(A, M1, K) if MODE != "imposter" else os.urandom(64)
    f = bytes([64]) + M2 + b"\0" + b"\0\0" + bytes(4)
    p.c.sendall(struct.pack(">II", len(f) + 4, len(f)) + f + bytes(4))
    print("password accepted")
    return hashlib.sha256(K).digest()[:16]

rect = lambda x, y, w, h, e, body=b"": struct.pack(">HHHHi", x, y, w, h, e) + body
update = lambda *r: struct.pack(">BBH", 0, 0, len(r)) + b"".join(r)
def picture(x, y, w, h, z, t=0):
    COL = [(40, 40, 230), (60, 200, 60), (230, 120, 40), (40, 210, 230)]  # B, G, R
    rows = []
    for j in range(y, y + h):
        c = COL[(j * 4 // H + t) % 4]
        rows.append(b"".join(bytes(c if i // 64 % 2 else (c[0] // 3, c[1] // 3, c[2] // 3)) + b"\0" for i in range(x, x + w)))
    d = z.compress(b"".join(rows)) + z.flush(zlib.Z_SYNC_FLUSH)
    return rect(x, y, w, h, 6, struct.pack(">I", len(d)) + d)

def serve(c):
    p = Peer(c); wrap = login(p)
    if not wrap: return
    assert p.raw(1) == b"\x81"
    accept = bytearray(16)
    for t in (0x10, 0x12, 0x0a, 0x21): accept[t // 8] |= 0x80 >> t % 8
    name = b"\0\0" + struct.pack(">I", 0x52) + bytes(accept) + b"stand-in"
    p.c.sendall(struct.pack(">HH", W, H) + bytes([32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0]) + struct.pack(">I", len(name)) + name)
    assert p.raw(66)[0] == 0x21; assert p.raw(4) == b"\x0a\0\0\1"; assert p.raw(8)[0] == 0x15
    assert p.raw(12).hex() == "120000010001000100000001"; assert p.raw(8).hex() == "1200000200010000"
    key, iv = os.urandom(16), os.urandom(16); a = AES(wrap)
    p.c.sendall(b"\x14\0\0\4\0\1\0\4" + update(rect(0, 0, 0, 0, 0x44F, struct.pack(">I", 1) + a.enc(key) + a.enc(iv))))
    p.encrypt_from_here(key, iv)
    z = zlib.compressobj(); aes = AES(key); names = {1: "move/up", 3: "down"}
    def later():
        try:
            for t in range(1, 40):
                time.sleep(0.25)
                p.send(update(picture(128, 200, 256, 100, z, t)), tamper=MODE == "tamper" and t == 3)
        except OSError: pass
    while True:
        t = p.read(1)[0]
        if t == 0: assert p.read(19)[3:].hex() == "20180001" + "00ff00ff00ff" + "100800" + "000000"
        elif t == 2:
            n = struct.unpack(">xH", p.read(3))[0]; e = struct.unpack(">%di" % n, p.read(4 * n)); assert 6 in e and 0x451 in e
            rec = struct.pack(">ddI", 2.0, 1.0, 77) + struct.pack(">8h", 0, 0, H // 2, W // 2, 0, 0, H, W) + struct.pack(">I", 1) + bytes(16)
            lay = struct.pack(">HHHHHIIH", 1, W // 2, H // 2, W, H, 0xFFFFFFFF, 4, 1) + rec
            shape = zlib.compress(b"\xff\xff\xff\0" * 256 + b"\xff" * 256)
            p.send(update(rect(0, 0, 0, 0, 0x451, struct.pack(">H", len(lay)) + lay), rect(4, 4, 16, 16, 0x450, struct.pack(">II", 9, len(shape)) + shape)))
        elif t == 3:
            inc, x, y, w, h = struct.unpack(">BHHHH", p.read(9)); print("asked for picture", w, h, "whole" if not inc else "changes")
            p.send(update(picture(0, 0, W, H, z))); threading.Thread(target=later, daemon=True).start()
        elif t == 9: p.read(15)
        elif t == 0x0D: p.read(7)
        elif t == 0x10:
            fl = p.read(1)[0]; b = aes.dec(p.read(16))
            if b[0] == 0xFF: print("key %s sym=%x code=%d flags=%d" % ("down" if b[1] else "up  ", num(b[2:6]), num(b[14:16]), fl))
            elif b[10] == 0xFF: print("pointer buttons=%d at %d,%d" % (b[11], num(b[12:14]), num(b[14:16])))
            else: print("BAD INPUT BLOCK", b.hex())
        elif t == 0x17:
            b = p.read(57); print("scroll points=%d,%d at %d,%d" % (*struct.unpack(">ii", b[25:33]), *struct.unpack(">HH", b[53:57])))
        else: print("UNKNOWN MESSAGE 0x%02x" % t); return

s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", PORT)); s.listen(1); s.settimeout(30)
c, _ = s.accept(); c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1); c.settimeout(30)
try: serve(c)
except (EOFError, ConnectionError): print("client left")
