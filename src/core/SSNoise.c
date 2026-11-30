// See SSNoise.h.

#include "SSNoise.h"
#include "SSCrypto.h"

#include <string.h>

static const char kProtocolName[] = "Noise_KKpsk2_25519_ChaChaPoly_SHA256";

// SHA-256("sendspin-sentinel-psk-v1"), a published constant (spec: Pre-Shared Key).
const uint8_t SS_SENTINEL_PSK[32] = {
    0x1b, 0x5e, 0x24, 0xdb, 0xc1, 0xae, 0xd9, 0x5f, 0xc2, 0xa5, 0xa3, 0x38, 0xa9, 0x0c, 0x05, 0xdf,
    0x44, 0xbd, 0x10, 0xf5, 0xec, 0x1f, 0x4c, 0xd6, 0x6c, 0xbf, 0x86, 0x27, 0x27, 0x67, 0xb9, 0xd3,
};

void ss_psk_id(uint8_t id[32], const uint8_t psk[32]) {
    static const char label[] = "sendspin-psk-id-v1";
    ss_sha256_2(id, label, sizeof(label) - 1, psk, 32);
}

// ---- symmetric state ----------------------------------------------------------------
// HKDF as Noise defines it: temp = HMAC(ck, ikm); out1 = HMAC(temp, 0x01);
// out2 = HMAC(temp, out1 || 0x02); out3 = HMAC(temp, out2 || 0x03).
static void hkdf(const uint8_t ck[32], const uint8_t *ikm, size_t ikmlen,
                 uint8_t o1[32], uint8_t o2[32], uint8_t *o3) {
    uint8_t temp[32], buf[33];
    ss_hmac_sha256(temp, ck, 32, ikm, ikmlen);
    buf[0] = 0x01;
    ss_hmac_sha256(o1, temp, 32, buf, 1);
    memcpy(buf, o1, 32); buf[32] = 0x02;
    ss_hmac_sha256(o2, temp, 32, buf, 33);
    if (o3) {
        memcpy(buf, o2, 32); buf[32] = 0x03;
        ss_hmac_sha256(o3, temp, 32, buf, 33);
    }
    ss_wipe(temp, sizeof(temp));
    ss_wipe(buf, sizeof(buf));
}

static void mix_hash(ss_handshake *hs, const uint8_t *data, size_t len) {
    ss_sha256_2(hs->h, hs->h, 32, data, len);
}

static void init_key(ss_cipher *c, const uint8_t k[32]) {
    memcpy(c->k, k, 32);
    c->n = 0;
    c->has_key = 1;
}

static void mix_key(ss_handshake *hs, const uint8_t *ikm, size_t len) {
    uint8_t ck[32], k[32];
    hkdf(hs->ck, ikm, len, ck, k, NULL);
    memcpy(hs->ck, ck, 32);
    init_key(&hs->c, k);
    ss_wipe(ck, 32); ss_wipe(k, 32);
}

static void mix_key_and_hash(ss_handshake *hs, const uint8_t psk[32]) {
    uint8_t ck[32], th[32], k[32];
    hkdf(hs->ck, psk, 32, ck, th, k);
    memcpy(hs->ck, ck, 32);
    mix_hash(hs, th, 32);
    init_key(&hs->c, k);
    ss_wipe(ck, 32); ss_wipe(th, 32); ss_wipe(k, 32);
}

// ChaChaPoly nonce: 32 zero bits, then the 64-bit counter little-endian.
static void nonce_bytes(uint8_t out[12], uint64_t n) {
    memset(out, 0, 4);
    for (int i = 0; i < 8; i++) out[4 + i] = (uint8_t)(n >> (8 * i));
}

static void encrypt_ad(ss_cipher *c, const uint8_t *ad, size_t adlen, const uint8_t *in, size_t len, uint8_t *out) {
    uint8_t nonce[12];
    nonce_bytes(nonce, c->n);
    ss_aead_seal(out, c->k, nonce, ad, adlen, in, len);
    c->n++;
}

static int decrypt_ad(ss_cipher *c, const uint8_t *ad, size_t adlen, const uint8_t *in, size_t len, uint8_t *out) {
    uint8_t nonce[12];
    nonce_bytes(nonce, c->n);
    if (ss_aead_open(out, c->k, nonce, ad, adlen, in, len) != 0) return -1;
    c->n++;
    return 0;
}

static int dh(uint8_t out[32], const uint8_t priv[32], const uint8_t pub[32]) {
    return ss_x25519(out, priv, pub);
}

// ---- handshake ----------------------------------------------------------------------
void ss_hs_init(ss_handshake *hs, const uint8_t *prologue, size_t plen,
                const uint8_t s_priv[32], const uint8_t s_pub[32], const uint8_t rs[32]) {
    memset(hs, 0, sizeof(*hs));
    // The name is longer than HASHLEN, so h = HASH(name).
    ss_sha256(hs->h, kProtocolName, sizeof(kProtocolName) - 1);
    memcpy(hs->ck, hs->h, 32);
    mix_hash(hs, prologue, plen);
    memcpy(hs->s_priv, s_priv, 32);
    memcpy(hs->s_pub, s_pub, 32);
    memcpy(hs->rs, rs, 32);
    // Pre-messages in pattern order: the initiator's static, then the responder's.
    mix_hash(hs, rs, 32);
    mix_hash(hs, s_pub, 32);
}

int ss_hs_read1(ss_handshake *hs, const uint8_t *msg, size_t len, uint8_t *payload, size_t cap, size_t *plen) {
    if (hs->stage != 0 || len < 32 + 16 || len - 48 > cap) return -1;
    uint8_t shared[32];
    // e (a PSK handshake also mixes e into the key)
    memcpy(hs->re, msg, 32);
    mix_hash(hs, hs->re, 32);
    mix_key(hs, hs->re, 32);
    // es: DH(initiator e, responder s)
    if (dh(shared, hs->s_priv, hs->re) != 0) return -1;
    mix_key(hs, shared, 32);
    // ss
    if (dh(shared, hs->s_priv, hs->rs) != 0) return -1;
    mix_key(hs, shared, 32);
    ss_wipe(shared, 32);
    // payload: DecryptAndHash
    const uint8_t *ct = msg + 32;
    size_t ctlen = len - 32;
    if (decrypt_ad(&hs->c, hs->h, 32, ct, ctlen, payload) != 0) return -1;
    mix_hash(hs, ct, ctlen);
    *plen = ctlen - 16;
    hs->stage = 1;
    return 0;
}

long ss_hs_write2(ss_handshake *hs, const uint8_t psk[32], const uint8_t *payload, size_t plen,
                  uint8_t *out, const uint8_t *eph_priv) {
    if (hs->stage != 1) return -1;
    uint8_t shared[32];
    if (eph_priv) {
        memcpy(hs->e_priv, eph_priv, 32);
        ss_x25519_public(hs->e_pub, hs->e_priv);
    } else {
        ss_x25519_keygen(hs->e_priv, hs->e_pub);
    }
    // e
    memcpy(out, hs->e_pub, 32);
    mix_hash(hs, hs->e_pub, 32);
    mix_key(hs, hs->e_pub, 32);
    // ee
    if (dh(shared, hs->e_priv, hs->re) != 0) return -1;
    mix_key(hs, shared, 32);
    // se: DH(initiator s, responder e)
    if (dh(shared, hs->e_priv, hs->rs) != 0) return -1;
    mix_key(hs, shared, 32);
    ss_wipe(shared, 32);
    // psk
    mix_key_and_hash(hs, psk);
    // payload: EncryptAndHash
    encrypt_ad(&hs->c, hs->h, 32, payload, plen, out + 32);
    mix_hash(hs, out + 32, plen + 16);
    hs->stage = 2;
    return (long)(32 + plen + 16);
}

void ss_hs_split(ss_handshake *hs, ss_cipher *recv, ss_cipher *send, uint8_t hash[32]) {
    uint8_t k1[32], k2[32];
    hkdf(hs->ck, NULL, 0, k1, k2, NULL);
    init_key(recv, k1);     // initiator -> responder
    init_key(send, k2);     // responder -> initiator
    memcpy(hash, hs->h, 32);
    ss_wipe(k1, 32); ss_wipe(k2, 32);
}

void ss_hs_wipe(ss_handshake *hs) { ss_wipe(hs, sizeof(*hs)); }

// ---- transport -------------------------------------------------------------------------
void ss_cipher_encrypt(ss_cipher *c, const uint8_t *in, size_t len, uint8_t *out) {
    encrypt_ad(c, NULL, 0, in, len, out);
}

int ss_cipher_decrypt(ss_cipher *c, const uint8_t *in, size_t len, uint8_t *out) {
    return decrypt_ad(c, NULL, 0, in, len, out);
}
