// Crypto primitives for the Sendspin Noise layer.
//
// iOS 8 has no public X25519 or ChaCha20-Poly1305, so both are implemented here in
// portable C. SHA-256 and HMAC come from CommonCrypto. Every function is checked
// against the RFC test vectors by tools/mac/crypto_test.c (`make test`).

#ifndef SS_CRYPTO_H
#define SS_CRYPTO_H

#include <stddef.h>
#include <stdint.h>

#define SS_KEY_LEN 32
#define SS_TAG_LEN 16
#define SS_HASH_LEN 32

// Cryptographically secure random bytes (SecRandomCopyBytes, falling back to /dev/urandom).
// Returns 0 on success.
int ss_random(uint8_t *out, size_t len);

// X25519 (RFC 7748). Returns 0, or -1 when the result is all zeros (a low-order point).
int ss_x25519(uint8_t out[32], const uint8_t scalar[32], const uint8_t point[32]);
void ss_x25519_public(uint8_t pub[32], const uint8_t priv[32]);
void ss_x25519_keygen(uint8_t priv[32], uint8_t pub[32]);

// ChaCha20 (RFC 8439): XOR `len` bytes with the keystream starting at block `counter`.
void ss_chacha20(uint8_t *out, const uint8_t *in, size_t len, const uint8_t key[32],
                 const uint8_t nonce[12], uint32_t counter);
// Poly1305 one-time authenticator.
void ss_poly1305(uint8_t tag[16], const uint8_t *msg, size_t len, const uint8_t key[32]);

// AEAD_CHACHA20_POLY1305 (RFC 8439 2.8). `out` gets len + 16 bytes (ciphertext || tag).
void ss_aead_seal(uint8_t *out, const uint8_t key[32], const uint8_t nonce[12],
                  const uint8_t *ad, size_t adlen, const uint8_t *pt, size_t len);
// `in` is ciphertext || tag (inlen >= 16); `out` gets inlen - 16 bytes. Returns 0 if authentic.
int ss_aead_open(uint8_t *out, const uint8_t key[32], const uint8_t nonce[12],
                 const uint8_t *ad, size_t adlen, const uint8_t *in, size_t inlen);

void ss_sha256(uint8_t out[32], const void *data, size_t len);
void ss_sha256_2(uint8_t out[32], const void *a, size_t alen, const void *b, size_t blen);
void ss_hmac_sha256(uint8_t out[32], const uint8_t *key, size_t keylen, const void *data, size_t len);

int ss_ct_equal(const uint8_t *a, const uint8_t *b, size_t len);   // 1 if equal, constant time
void ss_wipe(void *p, size_t len);

// base64url without padding. Encode returns the string length written (needs 4*ceil(n/3)+1).
size_t ss_b64url_encode(char *out, const uint8_t *in, size_t len);
// Returns decoded length, or -1 on bad input. `out` must hold at least len*3/4 bytes.
long ss_b64url_decode(uint8_t *out, const char *in, size_t len);

#endif
