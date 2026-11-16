# Clarity

Clarity is a compact menu bar app for controlling your Mac's displays. It offers HiDPI virtual screens, a resolution switcher with hidden modes, external-monitor brightness, contrast and volume via DDC, brightness-key control, and extra XDR/HDR brightness on MacBook Pro XDR screens.

## Requirements

An Apple Silicon Mac running macOS 14 or later.

## Install

Open the DMG and drag Clarity to Applications. The standard build is ad-hoc signed and not notarized, so macOS may block it. Right-click the app and choose **Open**, or use **System Settings → Privacy & Security → Open Anyway**. Alternatively, run:

```sh
xattr -dr com.apple.quarantine /Applications/Clarity.app
```

Accessibility permission is needed only for brightness-key control.

## Uninstall

Quit Clarity from its menu bar menu, then move `/Applications/Clarity.app` to the Trash. You can also remove its Accessibility permission in System Settings and delete `~/Library/Preferences/app.clarity.display.plist`.

## Building from source

Install the Xcode Command Line Tools, then run `Scripts/package.sh`. The release ZIP and DMG appear in `dist/`. Use `Scripts/package.sh --universal` to try an Apple Silicon and Intel build; universal builds depend on toolchain support. Set both `DEVELOPER_ID` and `NOTARY_PROFILE` to sign and notarize using a Developer ID identity and an existing notarytool keychain profile.

## Safety

Resolution changes automatically revert after 15 seconds unless confirmed. Quitting the app restores brightness and gamma.
