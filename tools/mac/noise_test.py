"""Interop test: src/core/SSNoise.c as responder, `noiseprotocol` as initiator.

    python3 tools/mac/noise_test.py build/mac/noise_cli

Checks the Sentinel constants from the spec, then runs complete KKpsk2 handshakes
(including a re-handshake whose prologue is the previous handshake hash) and transport
traffic both ways, plus a wrong-PSK handshake that must fail on the initiator.
"""

import hashlib
import json
import os
import subprocess
import sys

from noise.connection import Keypair, NoiseConnection
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
from cryptography.hazmat.primitives import serialization

NAME = b"Noise_KKpsk2_25519_ChaChaPoly_SHA256"


def keypair() -> tuple[bytes, bytes]:
    k = X25519PrivateKey.generate()
    priv = k.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption())
    pub = k.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    return priv, pub


def main() -> int:
    cli = subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def ask(*parts: str) -> str:
        cli.stdin.write(" ".join(p if p else "-" for p in parts) + "\n")
        cli.stdin.flush()
        return cli.stdout.readline().strip()

    fails = 0

    def check(name: str, ok: bool, detail: str = "") -> None:
        nonlocal fails
        if not ok:
            fails += 1
            print(f"FAIL {name} {detail}")

    sentinel = hashlib.sha256(b"sendspin-sentinel-psk-v1").digest()
    check("sentinel psk", sentinel.hex() == "1b5e24dbc1aed95fc2a5a338a90c05df44bd10f5ec1f4cd66cbf86272767b9d3")
    sid = ask("pskid", sentinel.hex())
    check("sentinel psk_id", sid == "185b15f6d2da4909bd1dc156a4ab206103abef0153bcd52d926170b95cf7ce8a", sid)

    def handshake(prologue: bytes, s_priv: bytes, c_priv: bytes, c_pub: bytes, s_pub: bytes,
                  psk_server: bytes, psk_client: bytes, label: str) -> tuple[NoiseConnection | None, str]:
        srv = NoiseConnection.from_name(NAME)
        srv.set_as_initiator()
        srv.set_keypair_from_private_bytes(Keypair.STATIC, s_priv)
        srv.set_keypair_from_public_bytes(Keypair.REMOTE_STATIC, c_pub)
        srv.set_prologue(prologue)
        srv.set_psks(psks=[psk_server])
        srv.start_handshake()
        check(f"{label} init", ask("init", prologue.hex(), c_priv.hex(), s_pub.hex()) == "ok")
        payload1 = json.dumps({"psk_id": "x" * 43, "psk_category": "sn"}).encode()
        msg1 = srv.write_message(payload1)
        got = ask("read1", bytes(msg1).hex())
        check(f"{label} msg1 payload", got == payload1.hex(), got)
        msg2 = ask("write2", psk_client.hex(), b"{}".hex())
        try:
            p2 = srv.read_message(bytes.fromhex(msg2))
        except Exception as exc:  # noqa: BLE001
            return None, f"{type(exc).__name__}"
        check(f"{label} msg2 payload", bytes(p2) == b"{}")
        h = ask("split")
        check(f"{label} handshake hash", h == srv.get_handshake_hash().hex(), h)
        return srv, h

    for round_ in range(20):
        s_priv, s_pub = keypair()
        c_priv, c_pub = keypair()
        check("pub", ask("pub", c_priv.hex()) == c_pub.hex())
        prologue = os.urandom(40 + round_ * 7)
        psk = sentinel if round_ % 2 == 0 else os.urandom(32)
        srv, h = handshake(prologue, s_priv, c_priv, c_pub, s_pub, psk, psk, f"hs{round_}")
        if srv is None:
            check(f"hs{round_} completes", False, h)
            continue
        for i in range(30):
            msg = os.urandom((i * 97) % 2000)
            ct = srv.encrypt(msg)
            check(f"hs{round_} s->c {i}", ask("dec", bytes(ct).hex()) == msg.hex())
            ct2 = ask("enc", msg.hex())
            check(f"hs{round_} c->s {i}", bytes(srv.decrypt(bytes.fromhex(ct2))) == msg)
        # Re-handshake: the new prologue is the previous handshake hash.
        new_psk = os.urandom(32)
        srv2, h2 = handshake(bytes.fromhex(h), s_priv, c_priv, c_pub, s_pub, new_psk, new_psk, f"rehs{round_}")
        check(f"rehs{round_} completes", srv2 is not None, h2)
        if srv2 is not None:
            ct = srv2.encrypt(b"server/activate")
            check(f"rehs{round_} transport", ask("dec", bytes(ct).hex()) == b"server/activate".hex())

    # The wrong PSK must make the initiator reject message 2.
    s_priv, s_pub = keypair()
    c_priv, c_pub = keypair()
    srv, err = handshake(b"p", s_priv, c_priv, c_pub, s_pub, os.urandom(32), os.urandom(32), "wrongpsk")
    check("wrong psk rejected", srv is None, "initiator accepted a mismatched PSK")

    cli.stdin.close()
    cli.wait()
    print("noise: all checks passed" if not fails else f"noise: {fails} FAILED")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
