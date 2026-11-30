// Test driver for src/core/SSCrypto.c, run on the Mac by tools/mac/crypto_test.py.
// Reads one command per line on stdin and prints one hex result per line:
//   x25519 <scalar> <point>
//   poly <key> <msg>
//   seal <key> <nonce> <ad> <pt>
//   open <key> <nonce> <ad> <ct||tag>        (prints "FAIL" when not authentic)
//   b64 <bytes>                               (prints base64url, no padding)
// "-" stands for an empty hex argument.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../../src/core/SSCrypto.h"

static size_t unhex(uint8_t *out, const char *s) {
    if (!strcmp(s, "-")) return 0;
    size_t n = strlen(s) / 2;
    for (size_t i = 0; i < n; i++) sscanf(s + 2 * i, "%2hhx", &out[i]);
    return n;
}

static void hex(const uint8_t *p, size_t n) {
    for (size_t i = 0; i < n; i++) printf("%02x", p[i]);
    printf("\n");
}

int main(void) {
    static char line[1 << 20];
    static uint8_t a[1 << 18], b[1 << 18], c[1 << 18], d[1 << 18], out[1 << 18];
    while (fgets(line, sizeof(line), stdin)) {
        char *cmd = strtok(line, " \n");
        if (!cmd) continue;
        char *s1 = strtok(NULL, " \n"), *s2 = strtok(NULL, " \n"), *s3 = strtok(NULL, " \n"), *s4 = strtok(NULL, " \n");
        if (!strcmp(cmd, "x25519")) {
            unhex(a, s1); unhex(b, s2);
            if (ss_x25519(out, a, b) != 0) printf("ZERO\n"); else hex(out, 32);
        } else if (!strcmp(cmd, "poly")) {
            unhex(a, s1); size_t n = unhex(b, s2);
            ss_poly1305(out, b, n, a); hex(out, 16);
        } else if (!strcmp(cmd, "seal")) {
            unhex(a, s1); unhex(b, s2); size_t adl = unhex(c, s3), pl = unhex(d, s4);
            ss_aead_seal(out, a, b, c, adl, d, pl); hex(out, pl + 16);
        } else if (!strcmp(cmd, "open")) {
            unhex(a, s1); unhex(b, s2); size_t adl = unhex(c, s3), cl = unhex(d, s4);
            if (ss_aead_open(out, a, b, c, adl, d, cl) != 0) printf("FAIL\n"); else hex(out, cl - 16);
        } else if (!strcmp(cmd, "b64")) {
            size_t n = unhex(a, s1);
            static char enc[1 << 19];
            ss_b64url_encode(enc, a, n);
            long back = ss_b64url_decode(b, enc, strlen(enc));
            if (back != (long)n || memcmp(a, b, n)) printf("ROUNDTRIP-FAIL\n"); else printf("%s\n", enc);
        } else {
            printf("?\n");
        }
        fflush(stdout);
    }
    return 0;
}
