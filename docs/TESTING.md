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
- [ ] Confirm the scan completes a /24 in reasonable time and Cancel
      actually cancels.
- [ ] Confirm macOS Local Network permission is requested once and the
      app behaves sensibly if it is denied.
- [ ] Check the scan does not upset the building network (no complaints
      from whoever runs it).

## Presets and config

- [ ] Edit a preset's gain and confirm the level change is audible.
- [ ] Hand-edit `config.json`, relaunch, and confirm the change is
      picked up.
- [ ] Copy the config to a second Mac and confirm presets arrive intact.
