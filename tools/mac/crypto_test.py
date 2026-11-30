"""Cross-check src/core/SSCrypto.c against the Python `cryptography` package.

    python3 tools/mac/crypto_test.py build/mac/crypto_cli

Runs the RFC 7748 / RFC 8439 vectors plus a few hundred random cases per primitive
(including lengths around the 16- and 64-byte block boundaries). Exits non-zero on
the first mismatch.
"""

import base64
import os
import subprocess
import sys

from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.poly1305 import Poly1305
from cryptography.hazmat.primitives import serialization

RAW = serialization.Encoding.Raw


def main() -> int:
    cli = subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def ask(*parts: str) -> str:
        cli.stdin.write(" ".join(p if p else "-" for p in parts) + "\n")
        cli.stdin.flush()
        return cli.stdout.readline().strip()

    fails = 0

    def check(name: str, got: str, want: str) -> None:
        nonlocal fails
        if got != want:
            fails += 1
            print(f"FAIL {name}\n  got  {got}\n  want {want}")

    # RFC 7748 section 6.1 (Alice and Bob).
    a_priv = "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"
    a_pub = "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"
    b_priv = "5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb"
    b_pub = "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"
    shared = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"
    nine = "09" + "00" * 31
    check("rfc7748 alice pub", ask("x25519", a_priv, nine), a_pub)
    check("rfc7748 bob pub", ask("x25519", b_priv, nine), b_pub)
    check("rfc7748 shared", ask("x25519", a_priv, b_pub), shared)
    check("x25519 low-order point", ask("x25519", a_priv, "00" * 32), "ZERO")

    for i in range(300):
        priv = X25519PrivateKey.generate()
        peer = X25519PrivateKey.generate().public_key()
        sk = priv.private_bytes(RAW, serialization.PrivateFormat.Raw, serialization.NoEncryption())
        pk = peer.public_bytes(RAW, serialization.PublicFormat.Raw)
        if i % 3 == 0:  # the high bit of u must be ignored
            pk = pk[:31] + bytes([pk[31] | 0x80])
            want = priv.exchange(X25519PublicKey.from_public_bytes(pk[:31] + bytes([pk[31] & 0x7F]))).hex()
        else:
            want = priv.exchange(peer).hex()
        check(f"x25519 random {i}", ask("x25519", sk.hex(), pk.hex()), want)
        pub = priv.public_key().public_bytes(RAW, serialization.PublicFormat.Raw).hex()
        check(f"x25519 public {i}", ask("x25519", sk.hex(), nine), pub)

    # RFC 8439 2.5.2 Poly1305.
    check(
        "rfc8439 poly1305",
        ask("poly", "85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b",
            b"Cryptographic Forum Research Group".hex()),
        "a8061dc1305136c6c22b8baf0c0127a9",
    )
    lengths = [0, 1, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 129, 1000, 4096, 65519]
    for i in range(200):
        key = os.urandom(32)
        if i < 4:  # edge-case keys: all-ones r and s exercise the final carries
            key = bytes([0xFF]) * 32 if i % 2 == 0 else bytes(16) + bytes([0xFF]) * 16
        msg = os.urandom(lengths[i % len(lengths)] if i < 100 else (i * 37) % 3000)
        if i % 5 == 0:
            msg = bytes([0xFF]) * len(msg)
        check(f"poly1305 {i} len={len(msg)}", ask("poly", key.hex(), msg.hex()), Poly1305.generate_tag(key, msg).hex())

    # RFC 8439 2.8.2 AEAD.
    key = bytes(range(0x80, 0xA0))
    nonce = bytes.fromhex("070000004041424344454647")
    ad = bytes.fromhex("50515253c0c1c2c3c4c5c6c7")
    pt = (b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip "
          b"for the future, sunscreen would be it.")
    ct = ChaCha20Poly1305(key).encrypt(nonce, pt, ad)
    check("rfc8439 aead tag", ct[-16:].hex(), "1ae10b594f09e26a7e902ecbd0600691")
    for i in range(300):
        key = os.urandom(32)
        nonce = bytes(4) + os.urandom(8)
        ad = os.urandom((0, 0, 1, 13, 32)[i % 5])
        pt = os.urandom(lengths[i % len(lengths)] if i < 150 else (i * 53) % 5000)
        want = ChaCha20Poly1305(key).encrypt(nonce, pt, ad)
        check(f"seal {i} len={len(pt)}", ask("seal", key.hex(), nonce.hex(), ad.hex(), pt.hex()), want.hex())
        check(f"open {i}", ask("open", key.hex(), nonce.hex(), ad.hex(), want.hex()), pt.hex())
        bad = bytearray(want)
        bad[i % len(bad)] ^= 1 << (i % 8)
        check(f"open tampered {i}", ask("open", key.hex(), nonce.hex(), ad.hex(), bytes(bad).hex()), "FAIL")

    for i in range(100):
        data = os.urandom(i % 70)
        check(f"b64url {i}", ask("b64", data.hex()), base64.urlsafe_b64encode(data).decode().rstrip("="))

    cli.stdin.close()
    cli.wait()
    print("crypto: all checks passed" if not fails else f"crypto: {fails} FAILED")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
