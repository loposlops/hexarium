/*
 * The small part of OpenSSL's AES API that the engine uses, on top of QEMU's own AES.
 * OpenSSL's license does not mix with QEMU's GPL-2.0-only files, so it is not linked.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef HEXARIUM_AES_H
#define HEXARIUM_AES_H
#include <string.h>
#include "crypto/aes.h"
#define AES_ENCRYPT 1
#define AES_DECRYPT 0

/* As in OpenSSL: in and out may be the same buffer, and ivec is updated for the next call. */
static inline void AES_cbc_encrypt(const unsigned char *in, unsigned char *out, size_t len,
                                   const AES_KEY *key, unsigned char *ivec, const int enc)
{
    unsigned char b[16], next[16];
    for (; len; in += 16, out += 16) {
        size_t n = len < 16 ? len : 16;
        if (enc) {
            memcpy(b, ivec, 16);
            for (size_t i = 0; i < n; i++) b[i] ^= in[i];
            AES_encrypt(b, out, key);
            memcpy(ivec, out, 16);
        } else {
            memcpy(next, in, 16);
            AES_decrypt(in, b, key);
            for (size_t i = 0; i < n; i++) out[i] = b[i] ^ ivec[i];
            memcpy(ivec, next, 16);
        }
        len -= n;
    }
}
#endif
