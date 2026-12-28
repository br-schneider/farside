#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#define SRP_LEN 512
extern const char *srp_modulus_hex(void);
bool srp_group_ok(const uint8_t *n, size_t nlen, const uint8_t *g, size_t glen);
// Apple's variant of SRP-6a over RFC 5054's 4096-bit group. a is 64 random bytes. False if B is unusable.
bool srp_respond(const uint8_t B[SRP_LEN], const uint8_t *salt, size_t salt_len, uint32_t rounds,
                 const char *password, size_t password_len, const uint8_t a[64],
                 uint8_t A[SRP_LEN], uint8_t M1[64], uint8_t M2[64], uint8_t wrap[16]);
