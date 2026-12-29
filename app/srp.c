// Login type 36. Message layout and Apple's choices of hash inputs follow Marionette's ARDCrypto
// (Copyright 2026 Turing Software, LLC, Apache-2.0), rewritten in C on CommonCrypto.
#include "srp.h"
#include <CommonCrypto/CommonCrypto.h>
#include <string.h>

#define W 64
typedef unsigned __int128 u128;
typedef struct { uint64_t v[W]; } Num; // little-endian limbs

static const char *const HEX =
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74"
    "020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437"
    "4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
    "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05"
    "98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB"
    "9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B"
    "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718"
    "3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33"
    "A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7"
    "ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864"
    "D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E2"
    "08E24FA074E5AB3143DB5BFCE0FD108E4B82D120A92108011A723C12A787E6D7"
    "88719A10BDBA5B2699C327186AF4E23C1A946834B6150BDA2583E9CA2AD44CE8"
    "DBBBC2DB04DE8EF92E8EFC141FBECAA6287C59474E6BC05D99B2964FA090C3A2"
    "233BA186515BE7ED1F612970CEE2D7AFB81BDD762170481CD0069127D5B05AA9"
    "93B4EA988D8FDDC186FFB7DC90A6C08F4DF435C934063199FFFFFFFFFFFFFFFF";
const char *srp_modulus_hex(void) { return HEX; }

static int nib(char c) { return c <= '9' ? c - '0' : c - 'A' + 10; }
static void modulus_bytes(uint8_t out[SRP_LEN]) {
    for (int i = 0; i < SRP_LEN; i++) out[i] = (uint8_t)(nib(HEX[2 * i]) << 4 | nib(HEX[2 * i + 1]));
}
static Num load(const uint8_t *b, size_t n) {
    Num r = {{0}};
    for (size_t i = 0; i < n; i++) r.v[i / 8] |= (uint64_t)b[n - 1 - i] << (8 * (i % 8));
    return r;
}
static void store(const Num *a, uint8_t out[SRP_LEN]) {
    for (int i = 0; i < SRP_LEN; i++) out[SRP_LEN - 1 - i] = (uint8_t)(a->v[i / 8] >> (8 * (i % 8)));
}
static uint64_t sub(Num *r, const Num *a, const Num *b) {
    uint64_t borrow = 0;
    for (int i = 0; i < W; i++) {
        u128 d = (u128)a->v[i] - b->v[i] - borrow;
        r->v[i] = (uint64_t)d;
        borrow = (uint64_t)(d >> 64) & 1;
    }
    return borrow;
}
static uint64_t add(Num *r, const Num *a, const Num *b) {
    u128 c = 0;
    for (int i = 0; i < W; i++) { c += (u128)a->v[i] + b->v[i]; r->v[i] = (uint64_t)c; c >>= 64; }
    return (uint64_t)c;
}
// r = pick ? a : b, without branching on pick.
static void choose(Num *r, uint64_t pick, const Num *a, const Num *b) {
    uint64_t m = 0 - pick;
    for (int i = 0; i < W; i++) r->v[i] = (a->v[i] & m) | (b->v[i] & ~m);
}
static void mont(Num *r, const Num *a, const Num *b, const Num *n, uint64_t n0) {
    uint64_t t[W + 2] = {0};
    for (int i = 0; i < W; i++) {
        u128 c = 0;
        for (int j = 0; j < W; j++) { c += (u128)a->v[j] * b->v[i] + t[j]; t[j] = (uint64_t)c; c >>= 64; }
        c += t[W]; t[W] = (uint64_t)c; t[W + 1] = (uint64_t)(c >> 64);
        uint64_t m = t[0] * n0;
        c = (u128)m * n->v[0] + t[0]; c >>= 64;
        for (int j = 1; j < W; j++) { c += (u128)m * n->v[j] + t[j]; t[j - 1] = (uint64_t)c; c >>= 64; }
        c += t[W]; t[W - 1] = (uint64_t)c; t[W] = t[W + 1] + (uint64_t)(c >> 64);
    }
    Num x, d;
    memcpy(x.v, t, sizeof x.v);
    uint64_t borrow = sub(&d, &x, n);
    choose(r, t[W] | (borrow ^ 1), &d, &x);
}
typedef struct { Num n, one, r2; uint64_t n0; } Field;
static void field(Field *f) {
    uint8_t b[SRP_LEN];
    modulus_bytes(b);
    f->n = load(b, SRP_LEN);
    uint64_t inv = 1;
    for (int i = 0; i < 6; i++) inv *= 2 - f->n.v[0] * inv;
    f->n0 = 0 - inv;
    Num zero = {{0}};
    sub(&f->one, &zero, &f->n); // 2^4096 mod N, as N's top bit is set
    f->r2 = f->one;
    for (int i = 0; i < 4096; i++) {
        Num s, d;
        uint64_t carry = add(&s, &f->r2, &f->r2), borrow = sub(&d, &s, &f->n);
        choose(&f->r2, carry | (borrow ^ 1), &d, &s);
    }
}
static void power(Num *r, const Num *base, const uint8_t *e, size_t elen, const Field *f) {
    Num b, acc = f->one, t;
    mont(&b, base, &f->r2, &f->n, f->n0);
    for (size_t i = 0; i < elen * 8; i++) {
        mont(&acc, &acc, &acc, &f->n, f->n0);
        mont(&t, &acc, &b, &f->n, f->n0);
        choose(&acc, (e[i / 8] >> (7 - i % 8)) & 1, &t, &acc);
    }
    Num unit = {{1}};
    mont(r, &acc, &unit, &f->n, f->n0);
    memset_s(&acc, sizeof acc, 0, sizeof acc);
}

bool srp_group_ok(const uint8_t *n, size_t nlen, const uint8_t *g, size_t glen) {
    uint8_t want[SRP_LEN];
    modulus_bytes(want);
    return nlen == SRP_LEN && !memcmp(n, want, SRP_LEN) && glen > 0 && g[glen - 1] == 5 &&
        load(g, glen > 8 ? 8 : glen).v[0] == 5 && glen <= 8;
}

bool srp_respond(const uint8_t B[SRP_LEN], const uint8_t *salt, size_t salt_len, uint32_t rounds,
                 const char *password, size_t password_len, const uint8_t a[64],
                 uint8_t A[SRP_LEN], uint8_t M1[64], uint8_t M2[64], uint8_t wrap[16]) {
    Field f;
    field(&f);
    Num b = load(B, SRP_LEN), t, zero = {{0}};
    if (!sub(&t, &b, &f.n) || !memcmp(&b, &zero, sizeof b)) return false; // want 0 < B < N

    uint8_t stretched[128], x[64], u[64], k[64], N[SRP_LEN], G[SRP_LEN] = {0}, S[SRP_LEN], K[64], h[64];
    if (CCKeyDerivationPBKDF(kCCPBKDF2, password, password_len, salt, salt_len, kCCPRFHmacAlgSHA512, rounds, stretched, sizeof stretched)) return false;
    modulus_bytes(N);
    G[SRP_LEN - 1] = 5;
    CC_SHA512_CTX c;
    CC_SHA512_Init(&c); CC_SHA512_Update(&c, ":", 1); CC_SHA512_Update(&c, stretched, sizeof stretched); CC_SHA512_Final(h, &c);
    CC_SHA512_Init(&c); CC_SHA512_Update(&c, salt, (CC_LONG)salt_len); CC_SHA512_Update(&c, h, 64); CC_SHA512_Final(x, &c);
    CC_SHA512_Init(&c); CC_SHA512_Update(&c, N, SRP_LEN); CC_SHA512_Update(&c, G, SRP_LEN); CC_SHA512_Final(k, &c);

    Num g = {{5}}, An, gx, kn = load(k, 64), kgx, base, Sn;
    power(&An, &g, a, 64, &f);
    store(&An, A);
    CC_SHA512_Init(&c); CC_SHA512_Update(&c, A, SRP_LEN); CC_SHA512_Update(&c, B, SRP_LEN); CC_SHA512_Final(u, &c);
    power(&gx, &g, x, 64, &f);
    mont(&t, &gx, &f.r2, &f.n, f.n0);
    mont(&kgx, &t, &kn, &f.n, f.n0);
    Num wrapped;
    uint64_t under = sub(&base, &b, &kgx);
    add(&wrapped, &base, &f.n);
    choose(&base, under, &wrapped, &base);

    // e = a + u*x, at most 1025 bits
    Num un = load(u, 64), xn = load(x, 64), en = load(a, 64);
    for (int i = 0; i < 8; i++) {
        u128 carry = 0;
        for (int j = 0; j < 8; j++) { carry += (u128)un.v[i] * xn.v[j] + en.v[i + j]; en.v[i + j] = (uint64_t)carry; carry >>= 64; }
        for (int j = i + 8; carry; j++) { carry += en.v[j]; en.v[j] = (uint64_t)carry; carry >>= 64; }
    }
    uint8_t e[SRP_LEN];
    store(&en, e);
    power(&Sn, &base, e + SRP_LEN - 136, 136, &f);
    store(&Sn, S);
    CC_SHA512(S, SRP_LEN, K);

    uint8_t hn[64], hg[64], he[64];
    CC_SHA512(N, SRP_LEN, hn); CC_SHA512(G, SRP_LEN, hg); CC_SHA512("", 0, he);
    for (int i = 0; i < 64; i++) hn[i] ^= hg[i];
    CC_SHA512_Init(&c); CC_SHA512_Update(&c, hn, 64); CC_SHA512_Update(&c, he, 64); CC_SHA512_Update(&c, salt, (CC_LONG)salt_len);
    CC_SHA512_Update(&c, A, SRP_LEN); CC_SHA512_Update(&c, B, SRP_LEN); CC_SHA512_Update(&c, K, 64); CC_SHA512_Final(M1, &c);
    CC_SHA512_Init(&c); CC_SHA512_Update(&c, A, SRP_LEN); CC_SHA512_Update(&c, M1, 64); CC_SHA512_Update(&c, K, 64); CC_SHA512_Final(M2, &c);
    CC_SHA256(K, 64, h);
    memcpy(wrap, h, 16);
    memset_s(h, sizeof h, 0, sizeof h); memset_s(&gx, sizeof gx, 0, sizeof gx); memset_s(&t, sizeof t, 0, sizeof t); memset_s(&kgx, sizeof kgx, 0, sizeof kgx);
    memset_s(&base, sizeof base, 0, sizeof base); memset_s(&wrapped, sizeof wrapped, 0, sizeof wrapped); memset_s(&Sn, sizeof Sn, 0, sizeof Sn);
    memset_s(stretched, sizeof stretched, 0, sizeof stretched); memset_s(x, sizeof x, 0, sizeof x); memset_s(K, sizeof K, 0, sizeof K);
    memset_s(S, sizeof S, 0, sizeof S); memset_s(e, sizeof e, 0, sizeof e); memset_s(&en, sizeof en, 0, sizeof en); memset_s(&xn, sizeof xn, 0, sizeof xn);
    return true;
}
