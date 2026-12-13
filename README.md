# Pane

A native macOS app for taking screenshots and making them look good. Capture an area, window or display, put it on a background, mark it up and export.

- Capture with a global shortcut (Shift-Cmd-2 by default), or open and paste images
- Ten built-in styles, or your own background, padding, shadow, corner radius and window frame
- Drawing, arrows, lines, shapes, text, highlights, numbered markers and redaction
- Fixed aspect ratios (1:1, 4:3, 3:2, 16:9, 9:16) or a custom size
- PNG and JPEG export
- A local library of past captures, and editable `.shotproject` files

Everything stays on your Mac. The app makes no network requests.

## Build

Requires macOS 14+ and a Swift 5.10+ toolchain.

```sh
scripts/build-app.sh   # builds build/Pane.app
swift test
```

macOS asks for Screen Recording permission on the first capture. Without a signing certificate the build is ad-hoc signed, so the permission has to be granted again after each rebuild.

## Layout

- `Sources/StudioCore`: document model, layout, rendering, project files and the SQLite library. No UI, covered by tests.
- `Sources/ScreenshotStudio`: the AppKit and SwiftUI app.
