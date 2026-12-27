# Roadmap

Deliberately not built yet, roughly in the order they would earn their
keep:

- **Auto-detect building on launch.** Probe presets (TCP connect to the
  RTSP port) when the app starts or the network changes, highlight the
  reachable one, and optionally auto-start when exactly one answers.
  The setting exists; the probing loop does not.
- **Credentials in the Keychain.** Presets for cameras that require
  auth currently embed credentials in the stream URL, in plain text in
  the config file.
- **Launch at login** via `SMAppService`, for a Mac that lives in one
  building.
- **Bonjour resolution to addresses**, so a Bonjour-discovered camera
  can be offered as a preset even if the port scan misses it.
- **Per-preset output device**, for rooms that feed different virtual
  devices.
- **A "test tone" button** that plays a short tone into the output
  device, to prove the BlackHole → browser leg independently of the
  camera leg when troubleshooting under time pressure.
- **Signed, notarized releases** so the app can be handed to whoever
  runs the next building without a build step.
- **App icon.** Currently the menu bar uses SF Symbols and the bundle
  has no icon.
