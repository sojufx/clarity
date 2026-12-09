# Changelog

## 1.0.0

- Clarity brings safe resolution switching, virtual HiDPI displays, hardware and software dimming, monitor contrast and volume, and XDR brightness to the macOS menu bar.
- Includes picture-in-picture and display streaming, arrangement presets, per-app profiles, and automation through the CLI, `clarity://` URLs, and AppleScript.
- Display discovery retains the last valid topology during enumeration errors and tolerates duplicate screen records. Resolution changes respect the shared recovery slot and distinguish nearby refresh rates.
- Presets require a recovery snapshot of the affected displays before changing layouts and skip queued automatic changes after shutdown begins.
- Capture startup and teardown no longer issue overlapping stops. DDC verification reports superseded writes rather than treating another write's read-back as success.
- Malformed automation inputs are rejected before launch. The CLI now reports its version without opening the app.
