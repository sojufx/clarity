# Clarity brand assets

Clarity's mark is a bright, rounded monitor on a deep blue-to-violet tile. A soft cyan/white bloom lights the screen and spills beyond its bezel; a small four-point sparkle adds a brightness cue. The tile uses an 824 × 824 unit shape centered on a transparent 1024 × 1024 canvas, with approximately 185-unit continuous-looking corners and a subtle shadow. At 16 and 32 pixels, the bezel is heavier and the sparkle is omitted.

## Regenerate

From the repository root on macOS:

```sh
swift Branding/make-icon.swift
```

Requires Apple's Command Line Tools, AppKit/CoreGraphics, `/usr/bin/iconutil`, and `/usr/bin/tiffutil`. No Xcode project, SwiftUI, third-party packages, downloaded images, or custom fonts are needed. The generator resolves its output directory from its own source path, so it also works when invoked by absolute path. It only writes inside `Branding/`.

All artwork is generated from vector paths, gradients, and macOS system typography. Regeneration preserves the design and pixel dimensions; the system font's rendering can vary between macOS versions. PNGs embed sRGB profiles and correct 1×/2× point sizes. The PDF remains vector artwork.

## Palette

| Role | Hex |
| --- | --- |
| Tile deep blue | `#0B1B4D` |
| Tile middle violet | `#3A1C8C` |
| Tile bright violet | `#6B2BD9` |
| Screen bloom, cyan | `#9AEFFF` |
| Screen bloom, white | `#EDFCFF` |
| Monitor / wordmark | `#F4F8FF` |
| DMG gradient | `#0B1534` → `#211744` → `#382064` |
| DMG caption | `#BCC5E7` |
| Template glyph | `#000000` with transparency |

## Deliverables

- `AppIcon.icns`: packaged macOS app icon.
- `AppIcon.iconset/`: ten PNGs, 16/32/128/256/512 points at 1× and 2×, using Apple's required filenames.
- `AppIcon-1024.png`: preview, identical to `icon_512x512@2x.png`.
- `MenuBarIcon.png`, `MenuBarIcon@2x.png`: transparent 18 × 18 and 36 × 36 pixel template glyphs.
- `MenuBarIcon.pdf`: the same glyph as an 18 × 18 point vector PDF.
- `dmg-background.png`, `dmg-background@2x.png`: 660 × 400 and 1320 × 800 pixel backgrounds.
- `dmg-background.tiff`: combined 72/144 DPI representations, created with `tiffutil -cathidpicheck`.
- `SmallSizePreview.png`: inspection sheet showing native pixels and nearest-neighbor enlargements on a light background; do not package this file.
- `make-icon.swift`: source for all generated artwork.

## DMG layout

Use a Finder icon-view content area of **660 × 400 points**, with the toolbar, sidebar, path bar, and status bar hidden. Set the background picture to the combined `dmg-background.tiff` (typically copied into a hidden `.background` folder in the mounted image). The TIFF's logical size is 660 × 400 points on both standard and Retina displays.

| Finder item | Position, from content top-left |
| --- | --- |
| `Clarity.app` | `{170, 200}` |
| `Applications` alias / symlink | `{490, 200}` |

Use a **128-point icon size**, **12-point labels**, and **no automatic arrangement**. These are the positions to pass to Finder's `set position of item ... to {x, y}`. Set window bounds to provide the specified content size, allowing separately for the macOS title bar. The arrow is centered at `{330, 200}`; the wordmark occupies the top, and the caption is near y=334. Actual app/Applications icons and their Finder labels are intentionally left for packaging to place.

## Menu bar usage

Load the PDF as an `NSImage`, set its size to 18 × 18 points, and **set `isTemplate = true`** so macOS supplies the proper tint in light, dark, and selected states:

```swift
if let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "pdf"),
   let image = NSImage(contentsOf: url) {
    image.size = NSSize(width: 18, height: 18)
    image.isTemplate = true
    statusItem.button?.image = image
}
```

For raster loading, bundle both PNGs with their exact filenames and use AppKit's named-image resource loading to select the appropriate resolution. Apply the same `isTemplate` and point-size settings. The PNGs contain only black RGB values and a variable alpha channel, with no baked-in background.
