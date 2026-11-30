"""Scripted Sendspin server for end-to-end tests of the core (tools/mac/lab.sh).

    python tools/mac/lab_server.py ws://127.0.0.1:8928/sendspin <pairing token> [seconds]

Built on aiosendspin (what Music Assistant uses). It dials the client, approves it for
unpaired playback, streams a tone, and walks through: metadata with progress, album
artwork, controller commands (logged as LAB EVENT lines), a player volume command, a
seek, a scheduled track change, then pairing with the client's token, a reconnect that
must come back on the new long-term PSK, and finally server/unpair.
"""

import asyncio
import logging
import math
import sys
import time

import numpy as np
from PIL import Image

from aiosendspin.models.types import MediaCommand, PairMethod
from aiosendspin.noise import Identity, InMemoryServerPairingStore, TrustedUnpairedClient, decode_psk_token
from aiosendspin.noise.pairing import PairingAttempt
from aiosendspin.server import ClientAddedEvent, ClientConnectedEvent, ClientDisconnectedEvent, SendspinServer
from aiosendspin.server.audio import AudioFormat
from aiosendspin.server.roles.metadata.state import Metadata

URL, TOKEN = sys.argv[1], sys.argv[2]
SECONDS = float(sys.argv[3]) if len(sys.argv) > 3 else 60
RATE = 48000


def log(*a: object) -> None:
    print("LAB", *a, flush=True)


class ApproveAll(InMemoryServerPairingStore):
    async def trusted_unpaired(self, client_id: str) -> TrustedUnpairedClient | None:
        return await super().trusted_unpaired(client_id) or TrustedUnpairedClient(client_id)


def artwork(hue: int) -> Image.Image:
    img = Image.new("RGB", (800, 800))
    px = img.load()
    for y in range(0, 800, 4):
        for x in range(0, 800, 4):
            c = ((x + hue) % 256, (y * 2) % 256, (hue * 3) % 256)
            for dy in range(4):
                for dx in range(4):
                    px[x + dx, y + dy] = c
    return img


async def main() -> None:
    loop = asyncio.get_running_loop()
    server = SendspinServer(loop=loop, identity=Identity.generate(), server_name="Lab Server",
                            pairing_store=ApproveAll())
    await server.start_server(port=8938, advertise_addresses=[], discover_clients=False)
    state: dict = {"stream": None, "group": None, "connects": 0}

    def on_event(_srv: SendspinServer, ev: object) -> None:
        name = type(ev).__name__
        if isinstance(ev, ClientConnectedEvent):
            state["connects"] += 1
            client = server.get_client(ev.client_id)
            sec = getattr(client.connection, "security", None) if client and client.connection else None
            log("connected", ev.client_id, "security:", sec)
        elif isinstance(ev, ClientDisconnectedEvent):
            log("disconnected", ev.client_id)
        elif isinstance(ev, ClientAddedEvent):
            client = server.get_client(ev.client_id)
            if client is None or state["group"] is not None:
                return
            group = client.group
            state["group"] = group
            group.add_event_listener(lambda g, e: log("EVENT", type(e).__name__, getattr(e, "__dict__", "")))
            ctl = group.group_role("controller")
            ctl.set_supported_commands([MediaCommand.PLAY, MediaCommand.PAUSE, MediaCommand.NEXT, MediaCommand.PREVIOUS,
                                        MediaCommand.SEEK, MediaCommand.SEEK_RELATIVE, MediaCommand.VOLUME, MediaCommand.MUTE])
            ctl.set_seek_max_ms(180_000)
            state["stream"] = group.start_stream()
            log("client added", ev.client_id)

    server.add_event_listener(on_event)
    server.connect_to_client(URL)

    async def feed() -> None:
        n = 0
        fmt = AudioFormat(sample_rate=RATE, bit_depth=16, channels=2)
        frames = RATE // 50
        while True:
            stream = state["stream"]
            if stream is None:
                await asyncio.sleep(0.05)
                continue
            t = (np.arange(frames) + n) / RATE
            sig = 0.2 * np.sin(2 * math.pi * 440 * t)
            pcm = (np.repeat(sig, 2) * 32767).astype("<i2").tobytes()
            n += frames
            try:
                stream.prepare_audio(pcm, fmt)
                await stream.commit_audio()
                await stream.sleep_to_limit_buffer(3_000_000)
            except Exception as exc:  # noqa: BLE001
                log("feed:", type(exc).__name__, exc)
                state["stream"] = None
                await asyncio.sleep(0.2)

    feeder = asyncio.create_task(feed())
    t0 = time.monotonic()

    async def at(sec: float) -> None:
        await asyncio.sleep(max(0, t0 + sec - time.monotonic()))

    await at(3)
    group = state["group"]
    if group is None:
        log("FAIL no client")
        return
    meta = group.group_role("metadata")
    meta.set_metadata(Metadata(title="Lab Track One", artist="The Testers", album_artist="The Testers",
                               album="Sync Sessions", year=2026, track=1, track_progress=0, track_duration=180_000,
                               playback_speed=1000))
    await group.group_role("artwork").set_album_artwork(artwork(10))
    log("sent metadata + artwork")

    await at(8)
    client = group.clients[0]
    client.role("player@v1").set_player_volume(33)
    log("sent player volume 33")

    await at(11)
    stream = state["stream"]
    stream.clear()
    meta.seek(90_000)
    log("seeked to 90 s (stream/clear)")

    await at(15)
    now = server.clock.now_us() if hasattr(server.clock, "now_us") else int(time.monotonic() * 1e6)
    meta.set_metadata(Metadata(title="Lab Track Two", artist="Second Act", album="Sync Sessions", year=2026, track=2,
                               track_progress=0, track_duration=200_000, playback_speed=1000), timestamp_us=now + 3_000_000)
    await group.group_role("artwork").set_album_artwork(artwork(150), timestamp_us=now + 3_000_000)
    log("scheduled track two in 3 s")

    await at(22)
    tok = decode_psk_token(TOKEN)
    log("pairing with token for", tok.client_id)
    try:
        await asyncio.wait_for(server.initiate_pairing(
            tok.client_id, PairingAttempt(method=PairMethod.PAIRING_PSK, pairing_psk=tok.pairing_psk, client_id=tok.client_id)), 20)
        log("PAIRED", await server.pairing_store.get(tok.client_id) is not None if hasattr(server.pairing_store, "get") else "")
    except Exception as exc:  # noqa: BLE001
        log("FAIL pairing", type(exc).__name__, exc)

    await at(32)
    conn = server.get_client(tok.client_id).connection
    log("after pairing, security:", getattr(conn, "security", None))
    await conn.disconnect(retry_connection=True)
    log("disconnected to test reconnect on the long-term PSK")

    await at(42)
    c = server.get_client(tok.client_id)
    log("after reconnect, security:", getattr(c.connection, "security", None) if c and c.connection else None)

    await at(46)
    await server.unpair(tok.client_id)
    log("unpaired")

    await at(SECONDS)
    feeder.cancel()
    await server.close() if hasattr(server, "close") else None


logging.basicConfig(level=logging.WARNING)
asyncio.run(main())
