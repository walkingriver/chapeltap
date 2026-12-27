# ChapelTap

**Tap a chapel camera's audio into BlackHole, from the menu bar.**

ChapelTap is a small macOS menu-bar app for a specific, recurring job: a
camera on a building's local network carries the room audio over RTSP, and
something on your Mac — a browser-based translation app, Zoom, OBS — needs
that audio as a microphone. [BlackHole](https://existential.audio/blackhole/)
is the virtual audio device in the middle, and
[ffmpeg](https://ffmpeg.org/) is the pump. ChapelTap remembers each
building's camera, starts the pump with one click, notices when it stalls,
and restarts it without being asked.

It was born in church buildings with translation feeds, hence the name,
but nothing in it is church-specific. Any RTSP camera and any virtual
audio device will do.

> **Status: prototype.** The design is complete and the code is fleshed
> out, but it has not yet been through a real meeting on a real Mac.
> Expect rough edges; the [testing checklist](docs/TESTING.md) is the
> list of things to verify first.

## What it does

- **Presets per building.** Name, full RTSP stream URL, optional gain.
  Full URL, not just an IP address, because cameras disagree about paths
  (`/1`, `/stream1`, no path at all) and about credentials. Some cameras
  with RTSP authentication switched off actively reject URLs that carry
  credentials, so a working URL is preserved exactly as written.
- **One-click start/stop** from the menu bar, with a status icon
  (gray stopped, orange reconnecting, green live, red failed), uptime,
  restart count, and a live level meter so you can tell "feed is alive,
  room is quiet" from "feed is dead" without opening another app.
- **Self-recovery, two layers.** If ffmpeg exits, it restarts with
  backoff. If ffmpeg stays alive but its progress clock stops advancing,
  the stream has stalled in a way a shell `while true` loop cannot see,
  so ChapelTap kills and restarts it. A socket timeout handed to ffmpeg
  is a third layer underneath.
- **BlackHole resolved by name, every start.** ffmpeg refers to audio
  devices by index, and that index shifts when AirPods or a phone come
  and go. A hardcoded index eventually feeds the chapel audio into
  somebody's headphones, so ChapelTap looks the device up by name each
  time.
- **On-demand LAN scan.** Arrive at a building whose camera you have not
  preset: *Scan for Cameras* probes your local subnet (plus any extra
  private ranges you name in Settings, for buildings where cameras
  live on another subnet or VLAN), only when you ask. ONVIF discovery and Bonjour first, then a bounded port scan,
  then RTSP fingerprinting that confirms whether each stream actually
  carries an audio track. Results can be added as presets or test-fed
  immediately. No passwords are guessed, ever; a camera that wants
  credentials is labelled, not attacked. See
  [docs/SECURITY.md](docs/SECURITY.md).
- **Sleep prevention** while feeding, the built-in equivalent of
  `caffeinate`.
- **Plain-JSON config** at
  `~/Library/Application Support/ChapelTap/config.json`, so presets can
  be copied between Macs or fixed by hand when a camera's IP changes
  five minutes before a meeting. See
  [examples/config.example.json](examples/config.example.json).

## Requirements

- macOS 14 or later
- [BlackHole 2ch](https://existential.audio/blackhole/)
  (`brew install blackhole-2ch`), or another virtual audio device
- ffmpeg (`brew install ffmpeg`). ChapelTap uses the ffmpeg already on
  your machine rather than bundling one.
- An RTSP camera on the same local network, with an audio track

## Build and run

No Xcode project; the Command Line Tools are enough.

```bash
git clone https://github.com/walkingriver/chapeltap.git
cd chapeltap
./scripts/build-app.sh
open build/ChapelTap.app
```

Or install it:

```bash
cp -R build/ChapelTap.app /Applications/
```

On first launch macOS will ask for Local Network permission (needed to
reach the camera) and notification permission (only used if a feed stays
down). Then:

1. Click the waveform icon in the menu bar.
2. **Scan for Cameras**, or add a preset in Settings with a stream URL
   such as `rtsp://192.168.1.50:554/1`.
3. **Start**, then select **BlackHole 2ch** as the microphone/input in
   Chrome, Zoom, or whatever is consuming the audio.

## The command underneath

Everything ChapelTap does is this, supervised:

```bash
ffmpeg -rtsp_transport tcp \
  -i 'rtsp://192.168.1.50:554/1' \
  -vn -ac 2 -ar 48000 \
  -f audiotoolbox -audio_device_index 0 -
```

If you only ever use one camera and never have a stall, that command in a
terminal is honestly enough. ChapelTap earns its keep when you rotate
between buildings and when a stream dies quietly mid-meeting.

## Documentation

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — how it is put together
  and why
- [docs/TESTING.md](docs/TESTING.md) — first-run verification checklist
- [docs/SECURITY.md](docs/SECURITY.md) — scan behaviour and camera-auth
  notes
- [docs/ROADMAP.md](docs/ROADMAP.md) — what is deliberately not built yet

## Licence

MIT. See [LICENSE](LICENSE).
