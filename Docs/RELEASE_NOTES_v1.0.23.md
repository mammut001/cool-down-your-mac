# Cool Down Pro v1.0.23 (build 34)

## Everything is in the menu bar

- Cool Down Pro no longer has a window or a Dock icon. Click the fan icon in the menu bar. One panel holds four tabs: **Status**, **Heat**, **Curve** and **Settings**. Opening the app from Finder shows nothing new.
- The panel is opaque, with larger and darker text.
- **Quit** is at the bottom of Settings (⌘Q while the panel is open). Closing the panel leaves fan control running.
- Confirmations for fan-control setup and curve presets now appear inside the panel.

## New: Heat tab

- Total system power in watts, and the CPU power of your own apps.
- The apps currently blocking sleep, and for how long.
- A summary of the last time the screen was off: how long the Mac stayed awake and which apps used the CPU.
- The busiest apps, with helper processes grouped under their app and iOS Simulator processes under one entry.

Per-app power covers CPU cores only and macOS does not expose it for system processes. Apps that quit while the screen was off are not counted.

## Updates

- Scheduled update checks now start when the app launches.

## Verification

- 131 unit tests passed locally and the PR's Build & Test CI passed.
- On an M5 Pro with two fans, the signed build kept fan control with no lease expiry or write errors.
- The screen-off summary was exercised with a simulated one-minute period, not a real lid close.
- The administrator password step of helper installation from the new panel was not exercised. Intel runtime behavior remains untested.

**DMG SHA-256:** `fdaa86a8870a453035c3ec8d812aadc47ee8b7361d2ef29a5af0cb2888ac73db`

## Install

1. Download `CoolDownPro.dmg` and drag **CoolDownPro** to **Applications**, or accept the in-app update.
2. Launch the app, then click the fan icon in the menu bar. New installs choose **Enable Fan Control…** once; macOS asks for an administrator password.

Updating from 1.0.22 does not require a helper repair.

Requires macOS 14 or later. Universal Apple Silicon and Intel binaries are included.
