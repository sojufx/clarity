# Clarity

Clarity is a compact menu bar app for controlling your Mac's displays. It offers HiDPI virtual screens, a resolution switcher with hidden modes, external-monitor brightness, contrast and volume via DDC, brightness-key control, and extra XDR/HDR brightness on MacBook Pro XDR screens.

## Requirements

An Apple Silicon Mac running macOS 14 or later.

## Install

Open the DMG and drag Clarity to Applications. Local builds are not notarized, so macOS may block them. If you trust the build, right-click Clarity and choose **Open** where supported. Otherwise, try opening it normally first, then use **System Settings → Privacy & Security → Open Anyway** if macOS offers that option. Alternatively, run:

```sh
xattr -dr com.apple.quarantine /Applications/Clarity.app
```

Accessibility permission is needed only for brightness-key control.

## Uninstall

Quit Clarity from its menu bar menu, then move `/Applications/Clarity.app` to the Trash. You can also remove its Accessibility permission in System Settings and delete `~/Library/Preferences/app.clarity.display.plist`.

## Building from source

Install the Xcode Command Line Tools, then run `Scripts/package.sh`. The release ZIP and DMG appear in `dist/`. Use `Scripts/package.sh --universal` to try an Apple Silicon and Intel build; universal builds depend on toolchain support. Set both `DEVELOPER_ID` and `NOTARY_PROFILE` to sign and notarize using a Developer ID identity and an existing notarytool keychain profile.

### Stable signing and permissions

Before your first development build or release to friends, run `Scripts/setup-local-signing.sh` once. It creates **Clarity Local Signing**, a self-signed code-signing certificate and private key in your login keychain, and asks macOS to trust it for code signing for your user. Approve any Keychain prompt in macOS. The script is idempotent: it reuses an existing valid identity and refuses to replace a certificate whose private key or trust needs repair. It never asks for your login password in the terminal.

`Scripts/build-app.sh debug .build-permissions` and `Scripts/package.sh` automatically sign the app, bundled CLI, and DMG with that identity when available. An explicit `CLARITY_SIGNING_IDENTITY` or `DEVELOPER_ID` takes priority; a Developer ID works independently of notarization. Without an identity builds fall back to ad-hoc signing with a warning. An unusable existing local identity fails the build instead of silently switching to ad-hoc signing. A self-signed certificate stabilizes TCC identity; it does not provide Apple notarization or remove Gatekeeper warnings on friends' Macs.

**Back up the identity before sharing builds.** In Keychain Access, select **login → My Certificates → Clarity Local Signing**, expand it to verify the private key is present, select the identity, then **File → Export Items… → Personal Information Exchange (.p12)**. Choose a strong export password and store the encrypted `.p12` and password securely outside this repository. Restore by importing that `.p12` into the login keychain of your build Mac and setting the certificate's **Code Signing** trust to **Always Trust** for local signing. Do not export all identities or commit the private key. A `.cer` alone cannot sign updates.

Friends retain Screen Recording and Accessibility grants across updates when the bundle identifier and signing identity stay the same. Keep signing every update with the backed-up identity. Losing/replacing it, or switching from an ad-hoc build to a certificate, requires everyone to grant permissions once again. Ad-hoc signatures bind permissions to a binary's cdhash, which changes when code changes.

For the one-time migration, quit every copy of Clarity. In **System Settings → Privacy & Security**, remove the old Clarity entries from **Screen & System Audio Recording** and **Accessibility**, then add the exact app you run and enable it. For development that is `build/Clarity.app`; keeping it in `/Applications` is recommended for installation but is not required for capture. Click **Relaunch** in Clarity's Streaming or Keyboard settings. The app checks actual ScreenCaptureKit access as well as logging CoreGraphics preflight, and checks Accessibility with `AXIsProcessTrusted()`. No capture audio permission is needed: streams contain video only.

Old copies with the same bundle identifier can confuse System Settings and its **Quit & Reopen** action. In the **+** file chooser, press **⌘⇧G** and enter the full path to the intended `Clarity.app`; selecting the name alone can grant a different copy. Archive/remove obsolete app bundles or unregister each old path with `/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u '/path/to/old/Clarity.app'`, then register the current path with `lsregister -f` using the same tool. Launch the current bundle by its full path. Do not reset permissions on every rebuild.

When updating an installed copy, quit it and replace it in the same location instead of leaving another copy beside it or running from the mounted DMG. Both permission panels show the current bundle path; diagnostics/logs include other registered copies. A successful ScreenCaptureKit/Accessibility check confirms access for that running copy. Public APIs do not reveal which different copy owns a stale grant. For diagnosis, `log stream --predicate 'subsystem == "com.apple.TCC"' --info --debug` can show the `bundle_url` and code requirement that System Settings actually saved; do not infer the target from its displayed name alone.

macOS may additionally ask to let Clarity bypass the system private window picker and directly access your screen. Choose **Allow** to use Clarity's display selector for PiP/streaming. This consent is separate from Accessibility; **Audio Recording Only** is also a different permission and cannot enable media-key handling.

## Safety

Resolution changes automatically revert after 15 seconds unless confirmed. Quitting removes software dimming and restores gamma; hardware brightness and other monitor settings can remain at their last applied values.

## Automation

Clarity includes `Contents/MacOS/clarity-cli` in its app bundle. In **Settings → Automation**, choose **Install command-line tool** to create `/usr/local/bin/clarity` (macOS asks for administrator access only when clicked), or install in `~/.local/bin` without administrator access and add that directory to `PATH`. Installation preserves existing files. Keep Clarity in a stable location before installing the symlink. Run `clarity --version` to check the installed version without starting the app. To uninstall the CLI, remove only the symlink you installed.

```sh
clarity --help
clarity list --json
clarity brightness get --display HP
clarity brightness 50 --display HP
clarity brightness +5 --display cursor
clarity contrast get --display external
clarity volume 25 --display external
clarity mute on --display external
clarity resolution 1440x900 --hidpi --display builtin
clarity hidpi on --display HP
clarity xdr 1.5 --display builtin
clarity dim 20 --display external
clarity main --display builtin
clarity virtual create --name 'Recording screen' --width 3840 --height 2160 --hidpi
clarity virtual list
clarity virtual remove UUID_FROM_LIST
clarity preset save Desk
clarity preset list
clarity preset apply Desk
clarity profiles off
clarity pip start --display builtin
clarity stream start --display builtin --destination HP
clarity stream stop
```

Display selectors accept an ID, persistent key from `list`, case-insensitive name substring, `main`, `builtin`, `external`, or `cursor`. Ambiguous selectors fail instead of choosing a monitor. Percent controls use 0–100; `+5` and `-5` adjust by percentage points. Software dim is 0–90 percent; XDR levels are multipliers constrained by the feature's current cap. Virtual-screen dimensions are backing pixels, so 3840×2160 with HiDPI provides a 1920×1080 maximum logical desktop. Unsupported and read-only controls fail with an explanation. DDC writes wait for hardware read-back before reporting success. Capture and preset apply requests can complete asynchronously; their feature tabs show progress and errors. Screen capture requires Screen Recording permission.

Resolution requests use the Resolution feature's safe transaction path and revert after 15 seconds unless **Keep** is clicked. `--no-confirm` explicitly keeps a safe, verified mode without the countdown. Automation never enables unsafe/private-only external timings or bypasses quarantined modes, even if unsafe modes are visible in Settings. Leaving off `--refresh` prefers the current refresh rate; `--refresh 0` selects variable/system refresh modes. HiDPI linked virtual screens are available only for supported external displays; use `resolution … --hidpi` for the built-in panel.

The bundled CLI (including installed symlinks) launches its enclosing Clarity.app when needed; a standalone copy falls back to `open -b app.clarity.display`. Open the app once so Launch Services can find standalone copies. It uses a length-prefixed JSON Unix socket in `~/Library/Application Support/Clarity/`, with a user-only directory/socket, peer UID validation, bounded messages, and timeouts. Launch requests time out after 10 seconds, readiness after 12 seconds, app commands after 22 seconds, and each complete socket frame after 25 seconds. Output is JSON, including the readable default; `--json` also makes usage, command, and launch/transport errors machine-readable. Exit codes are 0 for success, 1 for command failure, 2 for usage errors, and 3 for launch/transport failure. Commands are sent once; writes are not retried after an uncertain reply.

Run `Scripts/test-automation.sh` for CLT-only parser and socket regression checks without display changes. Packaging includes the CLI and scripting dictionary in the styled DMG; `MACDISPLAY_PACKAGE_BUILD_PATH=.build-auto-package Scripts/package.sh` selects an isolated release build directory.

### URLs, Raycast and Alfred

```sh
open 'clarity://brightness?display=HP&value=50'
open 'clarity://brightness?display=cursor&value=%2B5'
open 'clarity://preset/apply?name=Desk'
open 'clarity://resolution?display=builtin&value=1440x900&hidpi=true'
```

URL query values must be percent-encoded. URLs that change display layout, modes, virtual screens, apply a preset, or toggle profiles require an in-app **Allow** prompt, and resolution changes still get Keep/Revert. URLs cannot pass `no-confirm`. Disable all URL automation in **Settings → Automation**. Malformed URLs are rejected and recorded in the recent command log. CLI and AppleScript remain available when URLs are disabled.

In Raycast, make a Script Command that invokes `~/.local/bin/clarity brightness +5 --display cursor` (or `/usr/local/bin/clarity`). In Alfred, use a **Run Script** workflow with the same command, or an **Open URL** action with one of the URLs above. Quote display names and preset names when embedding them in shell scripts; do not evaluate untrusted workflow input as shell code.

### Shortcuts and AppleScript

This Command Line Tools build ships AppleScript support instead of App Intents: `appintentsmetadataprocessor` and `appintentsnltrainingprocessor` are absent from the CLT, so it cannot produce discoverable `Metadata.appintents` reliably. Every scripting command routes through the same executor as the CLI and URLs.

In Shortcuts, add **Run AppleScript**:

```applescript
tell application "Clarity"
    run clarity command "brightness 50 --display HP"
end tell
```

The result is a JSON string; errors become AppleScript errors. Use `run clarity command "preset apply Desk"` for a desk preset, `"hidpi on --display HP"` for virtual HiDPI, or `"xdr 1.5 --display builtin"` for XDR. A command string is parsed as words with quotes/backslashes, without running a shell.

Alternatively, add **Run Shell Script** with `/usr/local/bin/clarity preset apply Desk` (use an absolute CLI path because Shortcuts' PATH can differ), or **Open URLs** with `clarity://preset/apply?name=Desk`. From Terminal:

```sh
osascript -e 'tell application "Clarity" to run clarity command "list --json"'
```
