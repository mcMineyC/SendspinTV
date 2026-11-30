// Noise_KKpsk2_25519_ChaChaPoly_SHA256, responder side (Sendspin's client is always
// the Noise responder; the server initiates). Follows revision 34 of the Noise spec.
//
//   KKpsk2:
//     -> s
//     <- s
//     ...
//     -> e, es, ss          (message 1, read by us; its payload names the PSK)
//     <- e, ee, se, psk     (message 2, written by us)
//
// The PSK is only needed for message 2, which is what lets the client pick it from
// the psk_id inside message 1's payload.

#ifndef SS_NOISE_H
#define SS_NOISE_H

#include <stddef.h>
#include <stdint.h>

#define SS_NOISE_SUITE "25519_ChaChaPoly_SHA256"
#define SS_NOISE_MAX_MSG 65535

typedef struct {
    uint8_t k[32];
    uint64_t n;
    int has_key;
} ss_cipher;

typedef struct {
    uint8_t ck[32], h[32];
    ss_cipher c;
    uint8_t s_priv[32], s_pub[32], rs[32];
    uint8_t e_priv[32], e_pub[32], re[32];
    int stage;          // 0 = waiting for message 1, 1 = ready for message 2, 2 = done
} ss_handshake;

// Starts a handshake. `prologue` is client/init || server/init as sent, or the previous
// handshake hash for an in-band re-handshake. `rs` is the server's static public key.
void ss_hs_init(ss_handshake *hs, const uint8_t *prologue, size_t plen,
                const uint8_t s_priv[32], const uint8_t s_pub[32], const uint8_t rs[32]);

// Message 1. Writes the decrypted payload to `payload` (capacity `cap`), its length to
// `*plen`. Returns 0, or -1 if the message is malformed or fails authentication.
int ss_hs_read1(ss_handshake *hs, const uint8_t *msg, size_t len, uint8_t *payload, size_t cap, size_t *plen);

// Message 2 with `psk` mixed in. `out` needs 32 + plen + 16 bytes. `eph_priv` may be NULL
// (a fresh ephemeral is drawn); tests pass a fixed one. Returns the message length, or -1.
long ss_hs_write2(ss_handshake *hs, const uint8_t psk[32], const uint8_t *payload, size_t plen,
                  uint8_t *out, const uint8_t *eph_priv);

// After message 2: transport keys (server->client, client->server) and the handshake hash.
void ss_hs_split(ss_handshake *hs, ss_cipher *recv, ss_cipher *send, uint8_t hash[32]);

void ss_hs_wipe(ss_handshake *hs);

// Transport mode, empty associated data. Encrypt writes len + 16 bytes; decrypt writes
// len - 16 bytes and returns 0 when authentic. Both advance the nonce on success.
void ss_cipher_encrypt(ss_cipher *c, const uint8_t *in, size_t len, uint8_t *out);
int ss_cipher_decrypt(ss_cipher *c, const uint8_t *in, size_t len, uint8_t *out);

// psk_id = SHA-256("sendspin-psk-id-v1" || psk)
void ss_psk_id(uint8_t id[32], const uint8_t psk[32]);
extern const uint8_t SS_SENTINEL_PSK[32];

#endif
