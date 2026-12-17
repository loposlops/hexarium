/*
 * A tiny stand-in for the few big-number calls hw/arm/ipod_touch_pke.c makes,
 * so the engine (GPL-2.0) does not have to link OpenSSL (Apache-2.0).
 * Numbers up to 4096 bits. Not constant-time: it emulates a chip, it does not
 * protect anything.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef COMPAT_OPENSSL_BN_H
#define COMPAT_OPENSSL_BN_H
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define CBN_N 130                       /* 32-bit limbs, little-endian */
typedef struct { uint32_t d[CBN_N]; int neg; } BIGNUM;
typedef struct { int unused; } BN_CTX;

static inline BIGNUM *BN_new(void) { return (BIGNUM *)calloc(1, sizeof(BIGNUM)); }
static inline void BN_free(BIGNUM *a) { free(a); }
static inline BN_CTX *BN_CTX_new(void) { return (BN_CTX *)calloc(1, sizeof(BN_CTX)); }
static inline void BN_CTX_free(BN_CTX *c) { free(c); }
static inline int cbn_zero(const BIGNUM *a) { for (int i = 0; i < CBN_N; i++) if (a->d[i]) return 0; return 1; }
static inline void BN_set_negative(BIGNUM *a, int n) { a->neg = n && !cbn_zero(a); }
static inline int BN_one(BIGNUM *a) { memset(a, 0, sizeof(*a)); a->d[0] = 1; return 1; }
static inline int BN_is_odd(const BIGNUM *a) { return a->d[0] & 1; }
static inline int BN_is_one(const BIGNUM *a) { if (a->neg || a->d[0] != 1) return 0; for (int i = 1; i < CBN_N; i++) if (a->d[i]) return 0; return 1; }
static inline int BN_set_bit(BIGNUM *a, int n) { if (n < 0 || n >= CBN_N * 32) return 0; a->d[n / 32] |= 1u << (n % 32); return 1; }

static inline BIGNUM *BN_lebin2bn(const unsigned char *s, int len, BIGNUM *r)
{
    if (len < 0 || len > CBN_N * 4) return NULL;
    if (!r && !(r = BN_new())) return NULL;
    memset(r, 0, sizeof(*r));
    for (int i = 0; i < len; i++) r->d[i / 4] |= (uint32_t)s[i] << (8 * (i % 4));
    return r;
}

static inline int BN_bn2binpad(const BIGNUM *a, unsigned char *to, int len)
{
    for (int i = len; i < CBN_N * 4; i++) if ((a->d[i / 4] >> (8 * (i % 4))) & 255) return -1;
    for (int i = 0; i < len; i++) to[len - 1 - i] = i < CBN_N * 4 ? (a->d[i / 4] >> (8 * (i % 4))) & 255 : 0;
    return len;
}

static inline int cbn_cmp(const uint32_t *a, const uint32_t *b) { for (int i = CBN_N - 1; i >= 0; i--) if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1; return 0; }
static inline void cbn_sub(uint32_t *a, const uint32_t *b) { uint64_t c = 0; for (int i = 0; i < CBN_N; i++) { uint64_t t = (uint64_t)a[i] - b[i] - c; a[i] = (uint32_t)t; c = (t >> 32) & 1; } }

/* r = a * b mod m, result always in 0..m-1 as OpenSSL's BN_mod_mul gives */
static inline int BN_mod_mul(BIGNUM *r, const BIGNUM *a, const BIGNUM *b, const BIGNUM *m, BN_CTX *ctx)
{
    uint32_t w[2 * CBN_N] = {0}, rem[CBN_N] = {0};
    int neg = a->neg ^ b->neg;
    (void)ctx;
    if (cbn_zero(m) || m->d[CBN_N - 1]) return 0;
    for (int i = 0; i < CBN_N; i++) {
        uint64_t c = 0;
        if (!a->d[i]) continue;
        for (int j = 0; j < CBN_N; j++) { uint64_t t = (uint64_t)a->d[i] * b->d[j] + w[i + j] + c; w[i + j] = (uint32_t)t; c = t >> 32; }
        w[i + CBN_N] = (uint32_t)c;
    }
    int top = 64 * CBN_N - 1;
    while (top >= 0 && !((w[top / 32] >> (top % 32)) & 1)) top--;
    for (int i = top; i >= 0; i--) {
        uint32_t c = (w[i / 32] >> (i % 32)) & 1;
        for (int j = 0; j < CBN_N; j++) { uint32_t n = rem[j] >> 31; rem[j] = (rem[j] << 1) | c; c = n; }
        if (cbn_cmp(rem, m->d) >= 0) cbn_sub(rem, m->d);
    }
    memset(r, 0, sizeof(*r));
    memcpy(r->d, rem, sizeof(rem));
    if (neg && !cbn_zero(r)) { uint32_t t[CBN_N]; memcpy(t, m->d, sizeof(t)); cbn_sub(t, r->d); memcpy(r->d, t, sizeof(t)); }
    return 1;
}

/* r = a^-1 mod m. The engine only ever inverts a power of two modulo an odd number: halve k times. */
static inline BIGNUM *BN_mod_inverse(BIGNUM *r, const BIGNUM *a, const BIGNUM *m, BN_CTX *ctx)
{
    int k = -1;
    (void)ctx;
    if (!r || a->neg || !BN_is_odd(m) || m->d[CBN_N - 1]) return NULL;
    for (int i = 0; i < CBN_N * 32; i++) if ((a->d[i / 32] >> (i % 32)) & 1) { if (k >= 0) return NULL; k = i; }
    if (k < 0) return NULL;
    BN_one(r);
    while (k--) {
        uint64_t c = 0;
        if (r->d[0] & 1) for (int i = 0; i < CBN_N; i++) { uint64_t t = (uint64_t)r->d[i] + m->d[i] + c; r->d[i] = (uint32_t)t; c = t >> 32; }
        for (int i = 0; i < CBN_N; i++) r->d[i] = (r->d[i] >> 1) | (i + 1 < CBN_N ? r->d[i + 1] << 31 : 0);
    }
    return r;
}
#endif
