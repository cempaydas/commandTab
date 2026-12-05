<p align="center">
  <img src="Resources/AppIcon.png" width="128" alt="CommandTab icon">
</p>

<h1 align="center">CommandTab</h1>

<p align="center">
  A tiny, window-level <kbd>⌘</kbd><kbd>⇥</kbd> switcher for macOS.<br>
  ~100 KB binary · single Swift file · no dependencies
</p>

---

macOS's built-in <kbd>⌘</kbd><kbd>⇥</kbd> switches between **apps**. When an app has several windows open, you can't pick a specific one. CommandTab replaces <kbd>⌘</kbd><kbd>⇥</kbd> with a switcher that lists **every window**, so you can jump straight to the second Chrome window or the third Terminal window.

Inspired by [AltTab](https://github.com/lwouis/alt-tab-macos), but much smaller: no thumbnails, no settings window, no Screen Recording permission.

## Features

- Lists every window, including multiple windows of the same app
- Most recently used windows come first
- Shows minimized windows (marked with `◦`) and windows of hidden apps, and restores them when you select them
- Keyboard: <kbd>⇥</kbd> / <kbd>⇧</kbd><kbd>⇥</kbd> / arrow keys to move, release <kbd>⌘</kbd> to switch, <kbd>Esc</kbd> to cancel
- Mouse: click a row to switch to it
- Mouse: hold the **middle button** (wheel click) and drag left/right to switch desktops (Spaces), one desktop per drag, or drag down to open Mission Control
- Menu bar item with **Launch at Login**, a **Natural Scrolling** toggle, a **Middle-Button Desktop Switching** toggle and **Quit**
- Only needs the Accessibility permission

## Requirements

- macOS 13 Ventura or later
- Xcode or Command Line Tools (`xcode-select --install`)

## Install

```bash
git clone https://github.com/cempaydas/commandTab.git
cd commandTab
./build.sh --install
```

This builds `CommandTab.app`, copies it to `/Applications` and launches it.
Run `./build.sh` without `--install` to build to `build/CommandTab.app` only.

On first launch, grant permission in **System Settings → Privacy & Security → Accessibility**. The app starts working as soon as the permission is granted.

## Usage

| Keys | Action |
| --- | --- |
| <kbd>⌘</kbd><kbd>⇥</kbd> | Open the switcher and select the next window |
| <kbd>⇥</kbd> / <kbd>⇧</kbd><kbd>⇥</kbd> (holding <kbd>⌘</kbd>) | Next / previous window |
| <kbd>←</kbd> <kbd>↑</kbd> / <kbd>→</kbd> <kbd>↓</kbd> | Previous / next window |
| Release <kbd>⌘</kbd> | Switch to the selected window |
| <kbd>Esc</kbd> | Cancel |

| Middle button + drag left / right | Move to the desktop on the left / right (one desktop per drag) |
| Middle button + drag down | Open Mission Control |

A middle click without dragging and an upward middle-button drag (e.g. browser autoscroll) still reach the app as usual. Desktop switching uses the system's **Move left/right a space** shortcuts (default <kbd>⌃</kbd><kbd>←</kbd> / <kbd>⌃</kbd><kbd>→</kbd>), so it respects a custom binding. Drag distance and direction are `swipeThreshold` and `swipeInverted` in `Config`.

When you quit CommandTab, the native macOS <kbd>⌘</kbd><kbd>⇥</kbd> comes back.

## Configuration

Settings are constants in the `Config` enum in [`Sources/CommandTab/main.swift`](Sources/CommandTab/main.swift).
For example, to use <kbd>⌥</kbd><kbd>⇥</kbd> instead of <kbd>⌘</kbd><kbd>⇥</kbd> and keep the native switcher:

```swift
static let modifier: CGEventFlags = .maskAlternate
static let nativeHotKeys: [Int32] = []
```

Then rebuild with `./build.sh --install`.

## How it works

| Piece | API |
| --- | --- |
| Shortcut capture | `CGEventTap` at the session level |
| Disabling the native <kbd>⌘</kbd><kbd>⇥</kbd> | `CGSSetSymbolicHotKeyEnabled` (private) |
| Listing windows | Accessibility API (`kAXWindowsAttribute`) per running app |
| Recency order | `CGWindowListCopyWindowInfo` z-order, matched to windows via `_AXUIElementGetWindow` (private) |
| Focusing a window | `kAXRaiseAction` + `NSRunningApplication.activate` |
| UI | A non-activating `NSPanel` with one custom-drawn view |

## Limitations

- Only lists windows on the **current Space**.
- Uses two private APIs, the same ones AltTab uses. A future macOS update could break them.
- The build is **ad-hoc signed**, so macOS may forget the Accessibility permission after a rebuild. If that happens, remove CommandTab from the Accessibility list and add it again. To avoid this, create a self-signed code-signing certificate in Keychain Access and build with:

  ```bash
  CODESIGN_IDENTITY="My Cert Name" ./build.sh --install
  ```

## Project layout

```
Sources/CommandTab/main.swift   the whole app
build.sh                        builds and signs the .app (optionally installs it)
scripts/make_icon.swift         draws the app icon in code
scripts/make_icon.sh            renders Resources/AppIcon.icns
Resources/                      app icon
```

To regenerate the icon after editing `scripts/make_icon.swift`, run `scripts/make_icon.sh`.

## License

[MIT](LICENSE)
