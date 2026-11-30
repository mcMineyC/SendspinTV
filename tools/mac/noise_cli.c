// Test driver for src/core/SSNoise.c, run by tools/mac/noise_test.py against the
// `noiseprotocol` package (what aiosendspin uses on the server side).
//   init <prologue> <s_priv> <rs>     start a responder handshake
//   read1 <msg>                       -> payload hex | FAIL
//   write2 <psk> <payload>            -> message hex
//   split                             -> handshake hash hex
//   enc <pt> / dec <ct>               transport mode
//   pskid <psk>                       -> psk_id hex
//   pub <priv>                        -> X25519 public key

#include <stdio.h>
#include <string.h>

#include "../../src/core/SSCrypto.h"
#include "../../src/core/SSNoise.h"

static size_t unhex(uint8_t *out, const char *s) {
    if (!s || !strcmp(s, "-")) return 0;
    size_t n = strlen(s) / 2;
    for (size_t i = 0; i < n; i++) sscanf(s + 2 * i, "%2hhx", &out[i]);
    return n;
}

static void hex(const uint8_t *p, size_t n) {
    for (size_t i = 0; i < n; i++) printf("%02x", p[i]);
    printf("\n");
}

int main(void) {
    static char line[1 << 19];
    static uint8_t a[1 << 17], b[1 << 17], c[1 << 17], out[1 << 17];
    ss_handshake hs;
    ss_cipher rx, tx;
    uint8_t s_priv[32], s_pub[32], hash[32];
    while (fgets(line, sizeof(line), stdin)) {
        char *cmd = strtok(line, " \n");
        if (!cmd) continue;
        char *s1 = strtok(NULL, " \n"), *s2 = strtok(NULL, " \n"), *s3 = strtok(NULL, " \n");
        if (!strcmp(cmd, "init")) {
            size_t pl = unhex(a, s1);
            unhex(s_priv, s2); unhex(c, s3);
            ss_x25519_public(s_pub, s_priv);
            ss_hs_init(&hs, a, pl, s_priv, s_pub, c);
            printf("ok\n");
        } else if (!strcmp(cmd, "read1")) {
            size_t n = unhex(a, s1), pl = 0;
            if (ss_hs_read1(&hs, a, n, out, sizeof(out), &pl) != 0) printf("FAIL\n"); else hex(out, pl);
        } else if (!strcmp(cmd, "write2")) {
            unhex(a, s1); size_t pl = unhex(b, s2);
            long n = ss_hs_write2(&hs, a, b, pl, out, NULL);
            if (n < 0) printf("FAIL\n"); else hex(out, (size_t)n);
        } else if (!strcmp(cmd, "split")) {
            ss_hs_split(&hs, &rx, &tx, hash);
            hex(hash, 32);
        } else if (!strcmp(cmd, "enc")) {
            size_t n = unhex(a, s1);
            ss_cipher_encrypt(&tx, a, n, out); hex(out, n + 16);
        } else if (!strcmp(cmd, "dec")) {
            size_t n = unhex(a, s1);
            if (ss_cipher_decrypt(&rx, a, n, out) != 0) printf("FAIL\n"); else hex(out, n - 16);
        } else if (!strcmp(cmd, "pskid")) {
            unhex(a, s1); ss_psk_id(out, a); hex(out, 32);
        } else if (!strcmp(cmd, "pub")) {
            unhex(a, s1); ss_x25519_public(out, a); hex(out, 32);
        } else {
            printf("?\n");
        }
        fflush(stdout);
    }
    return 0;
}
