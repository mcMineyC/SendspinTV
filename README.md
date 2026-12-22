# Sendspin player for Apple TV 3

Turns a jailbroken Apple TV 3 (A1427/A1469, Apple TV Software 7.x = iOS 8.4.x, Blackb0x) into a
[Sendspin](https://www.sendspin-audio.com) speaker. Music Assistant (or any Sendspin server) can play to it,
in sync with its other speakers, and the TV shows what's playing.

It's an Objective-C `.frappliance` that runs inside the Apple TV's own UI process, like
[JellyfinTV](../JellyfinTV), whose BackRow groundwork it reuses. Because AppleTV.app loads every appliance
when it starts, the player runs in the background from boot. You don't have to open it.

- **Appliance:** a **Sendspin** icon on the main menu opens the player's status and settings, and Now Playing.
- **Background player:** once the player has a name, it announces itself on the network at every boot
  (`_sendspin._tcp`, port 8928) and waits for a server to connect.
- **Comes forward on its own:** when a server starts playing here (for example, you transfer the queue to this
  Apple TV in Music Assistant), the box wakes if it's asleep, the screensaver is dismissed, and Now Playing opens
  on top of whatever was on screen. A pause and resume of the same music within a minute doesn't do it again.
- **Now Playing:** title, artist, album, year, track number, album artwork, elapsed and remaining time, the
  source (server and group), and this speaker's volume. Colors follow the server's color role.
- **Remote:** play/pause, previous/next and seek control the group through the server, and Up/Down set this
  speaker's volume.
- **System-wide Now Playing:** the player shares what it plays with the other apps on the box that are built on
  [FRKit](https://github.com/mcMineyC/FRKit) (JellyfinTV), and can show and control theirs. Hold Play/Pause on Now Playing,
  then **Sources**. Sources play together unless you turn off **Play Several Sources at Once** there; then starting one
  pauses the others. For Sendspin that pauses the whole group. Now Playing doesn't open by itself while Sendspin,
  Jellyfin or another FRKit app is open; the Sendspin screen shows the track itself.
- **Synchronized playback:** the Sendspin clock filter plus sample-accurate scheduling on the RemoteIO audio
  unit. The scheduler keeps playback within about 0.1 ms of the server's timeline, against the spec's 1 ms
  limit, by dropping or repeating single samples.
- **Security:** current Sendspin protocol (Noise `KKpsk2`, `25519_ChaChaPoly_SHA256`) with unpaired access and
  pairing by token (shown as a QR code).

## Requirements

- Apple TV 3 jailbroken with Blackb0x, with SSH (default login `root` / `alpine`; set `ATV_PASSWORD` if you
  changed it) and beigelist (Kodi's package installs it).
- **Music Assistant 2.10.7 or later**, or another server on the current Sendspin protocol. Older Music Assistant
  versions speak the earlier, unencrypted Sendspin and can't connect. The Home screen says so when one tries.
- The Apple TV and the server on the same network (mDNS discovery).

## Install

From source, on a Mac with the Xcode Command Line Tools and `ldid` (`brew install ldid`):

```
git submodule update --init FRKit  # once: the UI toolkit
tools/setup-sdk.sh               # once: fetches and patches the iOS 9.3 SDK into vendor/sdk
make                             # builds build/SendspinTV.frappliance
make install IP=<apple-tv-ip>    # copies it over, sets the icon, restarts the Apple TV UI
make log IP=<apple-tv-ip>        # follow the log
make uninstall IP=<apple-tv-ip>
```

If you already built JellyfinTV, its patched SDK works too: `ln -s ../JellyfinTV/vendor/sdk vendor/sdk`.

### From a release

Copy `SendspinTV_<version>.deb` from the [releases](https://github.com/mcMineyC/SendspinTV/releases) to the Apple TV and
run `dpkg -i SendspinTV_<version>.deb` there. It restarts the UI. `dpkg -r com.sendspintv` removes the app and keeps its
settings.

`.github/workflows/release.yml` builds that package when a version tag is pushed (`git tag v1.1.0 && git push origin v1.1.0`)
and attaches it to a GitHub release; a suffix (`v1.1.0-beta1`) makes it a prerelease. `packaging/build-deb.sh 1.1.0` builds it
locally, into `out/`. `.github/workflows/build.yml` checks every push to `main` and every pull request, and uploads
`SendspinTV.frappliance.tar.gz` as an artifact.

## First run

1. Open **Sendspin** from the main menu. It asks for a name for this player ("Living Room TV"). That's the
   name the player has in Music Assistant. Once it's saved, the player starts, and from then on it starts with
   the Apple TV.
2. In Music Assistant the Apple TV shows up as a new Sendspin player. Approve it, or just play to it. Or pair
   it: **Pair With a Server…** shows a pairing token and its QR code to enter in the server.
3. Play something to it. Now Playing opens on the TV.

You can leave the app at any time. Music keeps playing, and the player keeps listening.

## Remote

| Where | Button | Action |
|---|---|---|
| Home | Up / Down, Select | Move, choose |
| Home | Play/Pause | Open Now Playing |
| Home | Menu | Back to the main menu (the player keeps running) |
| Now Playing | Select or Play/Pause | Pause / play the group |
| Now Playing | Left / Right | Previous / next track. Hold to seek; the jump is sent on release. |
| Now Playing | Up / Down | This Apple TV's volume ±5 |
| Now Playing | Hold Play/Pause | Options: every source that is playing on this Apple TV, and **Open** the app that plays |
| Now Playing | Menu | Back (the music keeps playing) |
| Volume / Audio Delay | Left/Right, Up/Down | Small / big steps; Select or Menu when done |
| Keyboard | Play/Pause | Done (the Remote app and Bluetooth keyboards can type too) |

Commands the server doesn't offer (`supported_commands` of the controller role) are ignored with a short
message.

## Settings (Home)

- **Player Name:** the name the player has on the network. Changing it reconnects the server.
- **Volume:** this speaker's own volume. The server's group volume moves it too, and it's kept across reboots.
- **Audio Delay:** how much to play early to make up for the TV or receiver. Raise it if this Apple TV sounds
  late next to other speakers. A server can also set it (Music Assistant's per-player sync delay).
- **Show Now Playing When Music Starts:** the foregrounding described above. When it's off, music plays in the
  background.
- **Pair With a Server…:** the pairing token and its QR code.
- **Paired Servers:** forget a pairing.
- **Allow Servers Without Pairing:** Sendspin's "unpaired access". When it's on (the default), an unpaired
  server can play here once its operator approves the player. When it's off, only paired servers can.
- **Player:** turns the background player off (it stays off across reboots) or back on.
- **About:** version, player ID, port, current server, and **Make a New Pairing Token** (invalidates the old one).

## How it works

```
src/core/            portable C / Foundation, also built for the Mac test harness
  SSCrypto.c         X25519, ChaCha20-Poly1305 (iOS 8 has neither), SHA-256/HMAC via CommonCrypto
  SSNoise.c          Noise_KKpsk2_25519_ChaChaPoly_SHA256, responder side; transport; PSK ids
  SSTimeFilter.c     the spec's Kalman clock filter, with a lock-free snapshot for the audio thread
  SSWebSocket.m      RFC 6455 server on BSD sockets + GCD (the server dials the player)
  SSAudio.m          RemoteIO output and the sync scheduler (lock-free rings to the render thread)
  SSService.m        mDNS, sessions, handshake and re-handshake, admission between servers, clock sync,
                     player / controller / metadata / artwork / color roles, Pairing PSK
  SSStore.m          identity key, pairing PSK and records, settings (JSON, mode 0600)
FRKit/               submodule: Now Playing, the now-playing registry, runtime and debug channel
src/ui/              BackRow appliance (main thread)
  SSRuntime.m        starts FRKit (BackRow plumbing, boot-loop guard) and the player at boot
  SSPresenter.m      wakes the box and opens Now Playing when playback arrives; keeps it awake while playing
  SSNowPlaying.m     publishes the player to FRKit's FRKMediaCenter; FRKit's Now Playing screen shows it
  SSHome.m, SSPairScreen.m, SSUI.m (base screen, rows, menu, keyboard, stepper)
```

Protocol notes:

- The player is the WebSocket server. It sends `client/init`, runs the Noise handshake as the responder, picks
  the PSK from the `psk_id` in Noise message 1 (Sentinel, its pairing PSK, or a long-term PSK from a pairing
  record), and falls back to the Sentinel when it doesn't hold the referenced PSK, as the spec requires.
- One server at a time. Between servers the spec's activation ranking applies (`playback` beats `pairing` beats
  idle; when both are idle, the last server that played here wins). If the same server reconnects, it replaces
  its old, stale link.
- It offers one audio format, PCM 48 kHz 16-bit stereo, so the server resamples and never switches formats on
  it. That's about 1.5 Mbit/s, which is fine on a home network. FLAC or Opus would need a decoder the A5 doesn't
  have.
- It reports `required_lead_time_ms` 500, `min_buffer_ms` 250 and `buffer_capacity` 2 MB (about 10 s).
- It accepts any `group_id` string, not only the 43-character form the current spec requires, because servers on
  aiosendspin 10.x (Music Assistant 2.10.7–2.10.13) send UUIDs.
- Of the pairing methods, only Pairing PSK (the one every client must offer) is supported. The code-based
  methods need CPace.

## Troubleshooting

- **Log:** `/var/mobile/Library/Logs/SendspinTV.log`.
- **Settings and keys:** `/var/mobile/Library/Preferences/org.sendspin.atv3.json`. Deleting it gives the player
  a new identity: servers see a new player, and pairings are lost.
- **Boot-loop guard:** if the app crashes while loading, it disables itself after 3 failed starts so the Apple TV
  UI keeps working. Delete `/var/mobile/Library/Caches/SendspinTV.boot` (or reinstall) to re-enable it.
- **"Waiting for a server" and nothing happens:** check that the server is Music Assistant 2.10.7 or later and on
  the same subnet. If a server tried and failed, the reason appears under the status.
- **Out of sync with other speakers:** set **Audio Delay**. HDMI TVs commonly delay sound by tens of
  milliseconds.

## Development

The protocol core builds and runs on the Mac, so most of it can be tested without the Apple TV:

```
python3 -m venv .venv && .venv/bin/pip install 'aiosendspin[server]==11.0.0' sendspin noiseprotocol
make test PY=.venv/bin/python        # crypto vs `cryptography`, Noise vs `noiseprotocol`, token vector
tools/mac/lab.sh .venv               # scripted run against a real aiosendspin server (see below)
tools/mac/e2e.sh .venv song.flac 40  # `sendspin serve` playing a file to the harness
```

`tools/mac/lab_server.py` checks:

- metadata, artwork and colors
- controller commands from the client
- a server volume command
- a seek
- a scheduled track change
- pairing with the client's token, then a reconnect on the new long-term PSK
- `server/unpair`

Logs go to `build/mac/lab/`. The harness renders audio at zero gain unless `SS_AUDIBLE=1` is set, and prints
the sync statistics every 2 s.

On the Apple TV, `touch /var/mobile/Library/Caches/ssdebug` and restart the UI (`tools/redeploy.sh <ip>` does
both) to enable:

- a trace of every protocol message in the log
- `tools/drive.sh <ip> <out.jpg|-> 'key 5' 'wait 2' snap …`: remote presses and screenshots. Action codes:
  1 Menu, 3 Up, 4 Down, 5 Select, 6 Left, 7 Right, 10 Play/Pause. Extra commands: `np` brings Now Playing
  forward, `state` logs the sync statistics.

## Not included

- **AES67.** AES67 is a separate standard: RTP multicast with SAP/SDP discovery and PTP clocking. It isn't part
  of Sendspin, and this player doesn't receive it.
- **Code-based pairing** (static and dynamic pairing codes; these need CPace).
- **Visualizer and source roles.**
- **Waking from deep sleep.** Waking works when the box is asleep but reachable, but the server must be able to
  open a connection to it. Whether a sleeping Apple TV 3 accepts that depends on your network's Bonjour sleep
  proxy. If it doesn't, the first play after a long sleep may need the box woken with the remote.
