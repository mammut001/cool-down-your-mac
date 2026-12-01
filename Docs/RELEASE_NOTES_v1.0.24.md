# Cool Down Pro v1.0.24 (build 35)

## Updates are visible on the main panel

- The update status now sits at the top of the menu bar panel on every tab. A new release appears as a blue banner with an **Update** button; otherwise the panel shows the installed version, "Up to date" and **Check for Updates**. Before, the only entry was in Settings.
- Opening the panel (at most once an hour) and launching the app quietly read the update feed, so a new release shows up without waiting for the daily check. No Sparkle window opens until you click. Turning off **Check automatically** in Settings turns this off too.
- The banner stays until the update is installed or skipped.

## Verification

- 131 unit tests passed locally and the PR's Build & Test CI passed.
- The banner and the "Up to date" state were exercised against a local update feed with a newer and an older version. On an M5 Pro the signed build kept fan control with no lease expiry or write errors.
- The update download and install step is Sparkle's, unchanged since 1.0.22. Intel runtime behavior remains untested.

**DMG SHA-256:** `@@SHA@@`

## Install

Accept the in-app update, or download `CoolDownPro.dmg` and drag **CoolDownPro** to **Applications**. No helper repair is required.

Requires macOS 14 or later. Universal Apple Silicon and Intel binaries are included.
