# Security notes

## The scan

ChapelTap is a guest on networks it does not own, so the camera scan is
deliberately polite:

- **On demand only.** No background or scheduled scanning, ever.
- **Local subnet plus ranges you name**, private address ranges only,
  capped at 1022 hosts per range. Extra ranges are opt-in in Settings
  for buildings where cameras sit on another subnet or VLAN; the scan
  still never leaves private address space, and it will not sweep a
  large network.
- **Bounded concurrency and short timeouts**, with a progress bar and a
  Cancel button.
- **Credential-free probes only.** It sends RTSP `DESCRIBE` requests
  with no credentials and stops probing a host the moment that host
  replies 401. It never guesses, brute-forces, or tries default
  passwords.
- **No exploitation of anything it finds.** A camera that answers is
  listed with its stream URL so the user can add it as a preset. That
  is all.

Even a polite scan can look like reconnaissance to network monitoring.
On a network where that matters, ask first, or enter the camera URL
manually and skip the scan entirely.

## Camera authentication

Many installed IP cameras have RTSP authentication switched off because
they are "only on the LAN". That is common, it is not great, and it is
usually not the ChapelTap user's network to fix. Two practical
consequences are baked into the design:

- Credential-free is the normal path, in presets and in the scanner.
- Some cameras with authentication off **reject** stream URLs that carry
  credentials (the unexpected `Authorization` header makes them return
  errors such as 405). If a preset fails with credentials in the URL,
  try removing them before assuming the camera is down.

If a camera does require credentials, they can be embedded in the
preset's stream URL (`rtsp://user:pass@host/…`), which means they sit
in the JSON config file in plain text. Treat that file accordingly.
Moving credentials to the Keychain is on the roadmap.

## What ChapelTap does not do

- It does not record audio or video.
- It does not send anything off the local network. There is no
  telemetry, no update check, no cloud anything.
- It does not change camera settings. The only RTSP requests it makes
  are `DESCRIBE` (scan) and the stream pull itself (ffmpeg).
