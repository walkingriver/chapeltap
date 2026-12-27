# First-run testing checklist

ChapelTap was written away from the hardware it targets, so the first
session on a real Mac with a real camera is a verification pass, not a
formality. In rough order of importance:

## Build

- [ ] `./scripts/build-app.sh` completes with the Command Line Tools
      only (no full Xcode).
- [ ] `swift test` passes.
- [ ] CI is green on GitHub (macOS runner: build + test).

## Device resolution (the riskiest assumption)

- [ ] Settings → Diagnostics lists BlackHole 2ch at the same index as
      `ffmpeg -f lavfi -i anullsrc -f audiotoolbox -list_devices true -t 0.1 -`
      (compare carefully; the listing format varies by ffmpeg version).
- [ ] Start a feed and confirm audio arrives in BlackHole (level meter
      in the consuming app), not in speakers or headphones.
- [ ] Connect AirPods (or another audio device), restart the feed, and
      confirm it still lands in BlackHole.
- [ ] If the index is wrong, pin `outputDeviceIndexOverride` in the
      config, confirm that fixes it, and file a bug with the diagnostic
      device list attached.

## Feed behaviour

- [ ] Start against a known-good camera URL; menu icon goes green and
      the level meter moves when someone speaks.
- [ ] Confirm the consuming app (Chrome translation page, Zoom, OBS)
      hears clean audio with BlackHole selected as its input.
- [ ] Pull the network cable / disable Wi-Fi for 30 s, restore it, and
      watch the feed reconnect on its own. Check the restart count and
      the log.
- [ ] Power-cycle the camera mid-feed; same expectation.
- [ ] Leave it running for a full meeting-length session (60–90 min).
      Note any drift, dropouts, or CPU heat.
- [ ] Stop the feed and confirm ffmpeg is gone (`pgrep ffmpeg`) and
      the Mac can sleep again.

## Scanner

- [ ] In a building with a known camera, run Scan and confirm the
      camera is found, labelled with an audio track, and offered with
      the correct stream URL.
- [ ] Add it as a preset from the scan results and start the feed from
      that preset.
- [ ] In a building where the camera is on a different subnet than the
      Wi-Fi, confirm the scan misses it, then add that subnet under
      Settings → Extra scan ranges (e.g. `192.168.50.0/24`) and confirm
      the rescan finds it. If it still misses, check whether the Mac
      can route there at all (`ping` the camera): no route means a
      network issue, not a scanner issue.
- [ ] Confirm the scan completes a /24 in reasonable time and Cancel
      actually cancels.
- [ ] Confirm macOS Local Network permission is requested once and the
      app behaves sensibly if it is denied.
- [ ] Check the scan does not upset the building network (no complaints
      from whoever runs it).

## No camera handy: simulate one locally

You do not need a building camera to test most of ChapelTap. Run a
local RTSP server and publish a webcam (or a synthetic tone) into it;
ChapelTap cannot tell the difference.

1. Install and start [MediaMTX](https://github.com/bluenviron/mediamtx),
   a small RTSP server:

   ```bash
   brew install mediamtx
   mediamtx            # RTSP on port 8554 by default
   ```

2. Publish your webcam and microphone into it. List capture devices
   first (`ffmpeg -f avfoundation -list_devices true -i ""`), then use
   the `video:audio` indexes for your camera and real microphone (not
   BlackHole, or you will build a feedback loop):

   ```bash
   ffmpeg -f avfoundation -framerate 30 -video_size 1280x720 -i "0:0" \
     -c:v libx264 -preset veryfast -pix_fmt yuv420p -g 60 \
     -c:a aac -ar 48000 -ac 2 \
     -f rtsp -rtsp_transport tcp rtsp://localhost:8554/webcam
   ```

   No webcam, or want a known signal? Publish a test pattern and a
   440 Hz tone instead:

   ```bash
   ffmpeg -re -f lavfi -i testsrc=size=640x360:rate=15 \
     -f lavfi -i sine=frequency=440:sample_rate=48000 \
     -c:v libx264 -pix_fmt yuv420p -c:a aac \
     -f rtsp -rtsp_transport tcp rtsp://localhost:8554/test
   ```

3. Add a ChapelTap preset pointing at
   `rtsp://localhost:8554/webcam` (or `/test`) and start the feed.
   The tone version is ideal for verifying the BlackHole device index:
   a steady tone in the consuming app means the whole chain works.

4. Test recovery: kill the publishing ffmpeg and watch ChapelTap's
   watchdog restart against a dead stream, then restart the publisher
   and confirm the feed comes back on its own. Stopping MediaMTX
   simulates a camera vanishing from the network entirely.

An iPhone works too, and needs no MediaMTX: an app such as
[IP Camera Lite](https://apps.apple.com/app/ip-camera-lite/id1013455241)
runs a built-in RTSP server and shows its stream URL on screen. Put
the phone on the same Wi-Fi as the Mac, start its IP Camera Server,
and use the displayed URL as a ChapelTap preset (change the app's
default admin password first, and include the credentials in the
preset URL if authentication is on). Keep the app in the foreground
with Auto-Lock set to Never and the phone on power; iOS suspends
camera apps in the background. The free tier watermarks the video,
which does not matter when only the audio is being tested. Because
the phone is on the Mac's own subnet, this also exercises the
scanner. Alternatively, Larix Broadcaster can publish RTSP into
MediaMTX on the Mac (`rtsp://<mac-lan-ip>:8554/iphone`), with the
same address as the preset.

Note the scanner will not find a `localhost` stream, since it scans
the LAN subnet. Publish to the Mac's LAN address instead
(`rtsp://192.168.x.x:8554/webcam` as the preset URL) if you want to
exercise the scanner; it should see port 8554 open, though the
fingerprint step may not guess a custom path like `/webcam`.

## Presets and config

- [ ] Edit a preset's gain and confirm the level change is audible.
- [ ] Hand-edit `config.json`, relaunch, and confirm the change is
      picked up.
- [ ] Copy the config to a second Mac and confirm presets arrive intact.
