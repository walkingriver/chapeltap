# Architecture

ChapelTap is a Swift Package with two targets:

- **ChapelTapCore** — models, parsing, and subnet arithmetic. No AppKit,
  no CoreAudio, no sockets. Everything here is unit-testable anywhere.
- **ChapelTap** — the menu-bar app: SwiftUI `MenuBarExtra`, the ffmpeg
  supervisor, CoreAudio device resolution, and the LAN scanner.

## The feed

`FeedController` owns one ffmpeg child process:

```
ffmpeg -nostdin -hide_banner -loglevel info \
  -rtsp_transport tcp \
  -timeout <socket µs> -rw_timeout <socket µs> \
  -i <preset stream URL> \
  -vn -ac 2 -ar 48000 \
  -af [volume=<gain>dB,][ebur128=peak=true] \
  -f audiotoolbox -audio_device_index <resolved index> -
```

Design decisions worth knowing:

- **TCP transport.** UDP RTSP on venue Wi-Fi loses packets in ways that
  sound like dropouts and are hard to diagnose live. TCP costs a little
  latency and buys determinism.
- **48 kHz stereo out**, regardless of what the camera sends, because
  that is what browsers and meeting apps expect from a microphone.
- **Level meter via `ebur128`.** Momentary loudness is parsed from
  ffmpeg's stderr. Silence is displayed, never treated as failure:
  rooms are legitimately silent between speakers.
- **Stall detection via the progress clock.** ffmpeg's stats line
  carries `time=HH:MM:SS.ss`. If it stops advancing for the configured
  stall timeout (default 15 s) while the process is alive, the process
  is killed and restarted. This is the failure mode a shell reconnect
  loop cannot see.
- **Backoff** of 2/5/10/20/30 s between restarts, reset after a minute
  of stable audio.
- **Sleep assertion** (`IOPMAssertionTypePreventUserIdleSystemSleep`)
  held while feeding, released on stop.
- **Notifications only after sustained failure** (default 60 s), never
  per reconnect.

## Device resolution

ffmpeg's audiotoolbox output device enumerates CoreAudio devices and
refers to them by position. That position is unstable across hardware
changes, so ChapelTap enumerates the same CoreAudio device list
(`kAudioHardwarePropertyDevices`) and finds the configured device name
(default `BlackHole 2ch`) on every start.

This rests on an assumption: that ffmpeg's index is the position in the
full CoreAudio device list, including input-only devices. That matches
observed `ffmpeg -f audiotoolbox -list_devices true` output, but if a
machine ever disagrees, Settings → Diagnostics shows the device list
ChapelTap sees, and `outputDeviceIndexOverride` in the config file pins
the index manually. Verifying this on real hardware is item one on the
testing checklist.

## The scanner

`CameraScanner` runs only on demand:

1. **ONVIF WS-Discovery** — one multicast Probe to
   239.255.255.250:3702, collect responders for 2 s, parse IPs from
   `XAddrs`.
2. **Bonjour browse** — `_rtsp._tcp`, `_axis-video._tcp`, `_onvif._tcp`
   for ~1.5 s each. Names only; the port scan finds addresses.
3. **TCP connect scan** of the local subnet plus any extra private
   CIDR ranges named in Settings (`additionalScanRanges`, capped at
   1022 hosts each) on ports 554, 8554, 80, 443, 8000, 8080.
   Batches of 64 concurrent probes, 350 ms connect timeout.
4. **RTSP fingerprinting** — `DESCRIBE` against a short list of common
   stream paths, credential-free, stopping at the first path that
   describes a stream with audio, and stopping immediately on a 401.
   The SDP answers the question that matters: does this stream carry
   audio, and what codec?
5. **HTTP title** on port 80 as a brand hint.

Sockets are plain POSIX with explicit timeouts, run off the main actor.
Multicast discovery (ONVIF, Bonjour) cannot cross subnets, so a camera
on a different subnet or VLAN than the Mac's Wi-Fi is invisible to
steps 1-2. The TCP scan can still reach it if the building network
routes between the subnets and the user names that range in Settings;
many buildings segment AV gear, clerk offices, and guest Wi-Fi onto
separate ranges, which is the normal case this exists for. If the
network does not route to the camera subnet at all, no scan setting
helps: the feed itself would not connect either, and the fix is a
network change (or joining the right network), not an app change.
Presets are unaffected either way, since they store the full URL.

## Configuration

One JSON file, `~/Library/Application Support/ChapelTap/config.json`:

```json
{
  "presets": [
    { "id": "…", "name": "Example Chapel",
      "streamURL": "rtsp://192.168.1.50:554/1",
      "gainDB": 0, "notes": "" }
  ],
  "settings": { "outputDeviceName": "BlackHole 2ch", "…": "…" },
  "selectedPresetID": "…"
}
```

Plain JSON is a feature: presets get copied between Macs, pasted into
messages, and fixed by hand under time pressure.

## Logging

`~/Library/Logs/ChapelTap/chapeltap.log`, rotating at ~1 MB. ffmpeg's
diagnostic lines are kept; its per-frame stats and level lines are
parsed and discarded. When a feed misbehaves, the log should answer
whether the camera, the network, or ffmpeg was at fault.
