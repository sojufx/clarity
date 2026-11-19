# Clarity — our own BetterDisplay-style menu bar app

macOS menu bar app (Apple Silicon, macOS 14+, dev machine: M3 MacBook on macOS 27) for display control.
Swift Package, no Xcode project. Built with the Command Line Tools only.

## Build & run
- `Scripts/build-app.sh debug <build-path>` → `build/Clarity.app` (uses **Clarity Local Signing** when available,
  otherwise warns and falls back to ad-hoc signing). Run `Scripts/setup-local-signing.sh` once to create the
  code-signing identity in the login keychain; approve Keychain prompts in macOS. Never replace it on rebuild.
  Use your OWN build path
  (e.g. `.build-ddc`) so parallel workers don't clobber each other. Don't commit `build/`.
- Run: `open build/Clarity.app` or run the binary inside it directly to see stdout.
- Logs: `Log.make("category")`, view with `log stream --predicate 'subsystem == "app.clarity.display"'`.
- Friends keep TCC permissions across updates only with the same bundle id and signing identity. Back up
  **Clarity Local Signing** including its private key: Keychain Access → login → My Certificates → select the
  identity → File → Export Items → encrypted `.p12`. Store it outside the repo. Import the `.p12` to restore on
  another build Mac; trust for code signing locally. Losing/replacing it requires friends to re-grant once.
  See README's stable signing section. `CLARITY_SIGNING_IDENTITY` / `DEVELOPER_ID` override local signing.

## Hard toolchain rules
- NO Swift macros: no `@State`, `@Observable`, `@Bindable`, `#Preview`, `@Entry`, `@Model` — the CLT has no
  SwiftUI macro plugin and the build fails. Use `ObservableObject` + `@Published` + `@StateObject`/`@ObservedObject`/
  `@EnvironmentObject`, and `@AppStorage` is fine (property wrapper, not a macro).
- Swift language mode 5. Everything UI-related on the main thread.
- Private Apple APIs are declared in `Sources/CPrivate/include/<YourHeader>.h` (ObjC/C). Optional ObjC shims go in
  `Sources/CPrivate/<Name>.m`. Resolve risky/optional private C symbols with `dlsym` so a missing symbol on a future
  macOS degrades gracefully instead of failing to launch.

## Architecture
- `Core/` — `AppContext` (shared state), `DisplayFeature` protocol, `DisplayManager` (online displays, reconfig
  events via `didReconfigure`), `DisplayInfo` (use `persistentKey` for per-display settings).
- `App/` — menu bar popover (`MenuView`: one card per display; each feature contributes `menuSection(for:)`),
  settings window (each feature contributes `settingsView()` tab), `FeatureRegistry`.
- `Features/<Name>/` — one folder per feature. A feature only edits its own folder and its own CPrivate header/shim.
  Cross-feature access via `context.feature(OtherFeature.self)`.
- Persist settings in UserDefaults with keys prefixed by the feature `id`.
- `stop()` must undo anything that shouldn't outlive the app (gamma tables, overlays, virtual displays are fine to drop).

## Feature owners (v1)
| Feature | Folder | Private header |
|---|---|---|
| HiDPI virtual screens + mirroring | Features/VirtualDisplay | PrivateVirtualDisplay.h |
| Resolution switcher | Features/Resolution | PrivateDisplayModes.h |
| Brightness/contrast/volume (DDC + software dim + keys) | Features/DDC | PrivateDDC.h |
| XDR/HDR extra brightness | Features/XDR | PrivateXDR.h |

## Feature owners (v2)
| Feature | Folder | Notes |
|---|---|---|
| Picture-in-picture + screen streaming | Features/Streaming | ScreenCaptureKit, Screen Recording permission |
| Arrangement presets + per-app profiles | Features/Presets | |
| CLI + URL scheme + Shortcuts/AppleScript | Features/Automation, Sources/ClarityCLI | owns Package.swift changes |

Need a public method on another feature? Don't edit that feature's existing files — add an extension in a NEW file in
that feature's folder named `<Feature>+<YourFeature>.swift` (e.g. `DDCFeature+Presets.swift`), using only internal API.

Shared files (`Core/`, `App/`, `Package.swift`, `CPrivate.h`) — change only if truly necessary, keep the change
minimal and additive, and say so in your final report.

## UX bar
Native, compact, polished. Popover width 340pt. Use SF Symbols, `Slider`, `Menu`, `Toggle`, sections with small
secondary headers. No feature should show UI for displays it cannot control (return nil).
