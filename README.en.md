[简体中文](README.md) | [繁體中文](README.zh-TW.md) | [English](README.en.md)

<p align="center"><img src="Resources/AppIcon.png" width="128" alt="ShiftIME"></p>

# ShiftIME

**Tap `Shift` to switch between Chinese and English on your Mac, just like on Windows.** [Download the latest release](https://github.com/TW527E/ShiftIME/releases/latest)

<p align="center"><img src="docs/demo-pinyin.webp" width="720" alt="Tapping Shift to switch between Pinyin and English in WeChat"></p>

ShiftIME is a lightweight, event-driven, native macOS enhancement for switching input sources. It runs in the background, appears in the menu bar by default, and stays out of the Dock by default.

## Features

### Shift input-source toggle

- Tap `Shift` by itself to switch from the current input source to the most recently used English input source (with Windows-style hold-duration threshold defaulting to 350 ms and configurable Left / Right / Either Shift side).
- When English is active, tap `Shift` again to restore the previously used input source.
- Supports multi-source zero-focus-steal switching via macOS's native system hotkey (`observedPreviousID` MRU tracking + `.cghidEventTap`), enabling reliable Pinyin composition in Muse, WebKit, and Catalyst apps while protecting Finder inline rename, Popovers, and Spotlight.
- After a switch, macOS 14 or later shows its own input source indicator next to the text cursor. On macOS 12 and 13, ShiftIME shows one in the center of the screen instead, which can be turned off in Settings.
- Legacy focus-handoff compatibility mode is off by default and can be enabled in Settings if needed.
- Typing uppercase letters, modifier shortcuts, Shift-clicking, and Shift-scrolling do not trigger a switch.

### Shift + Space Pinyin width toggle

- Press `Shift + Space` in an Apple Pinyin input source to toggle the system full-width/half-width punctuation mode.
- No HUD is displayed.
- Apple Pinyin – Traditional and Pinyin – Simplified are supported.
- **Apple Zhuyin is deliberately excluded.** In Zhuyin and all other input sources, `Shift + Space` passes through unchanged.

The two shortcuts can be enabled or disabled independently in Settings.

### Remote-app and game bypass

- `Shift` and `Shift + Space` pass through by default in common remote-desktop, streaming, and game applications so ShiftIME does not intercept them.
- Automatic detection covers common remote apps, the macOS game category, and Steam, GOG, and Epic game paths.
- Add other apps to the Settings list and control the `Shift` and `Shift + Space` bypasses independently.
- Newly added apps bypass both shortcuts by default; the menu-bar menu can also add the current app quickly.

## Other settings & UI

- Redesigned Menu Bar SwiftUI popover (quick pause, live active input source, one-click current-app bypass) and 3-tab native SwiftUI Preferences (`一般` / `應用程式` / `權限與測試`).
- Supports Launch at Login (`SMAppService.mainApp`), a live test sandbox, and switch latency telemetry.
- Floating Permission Guide with macOS 27.3+ vs legacy permission model detection, `SecCode` CDHash stale-after-update detection, drag-to-`NSOpenPanel` card, Finder reveal, and one-click path copy.
- Show the menu bar icon (enabled by default) and Dock icon (disabled by default); if both are hidden, open ShiftIME again from Finder to return to Settings.

## Requirements and permissions

- macOS 12 Monterey or later.
- On macOS 12, enable Accessibility and Input Monitoring under System Preferences → Security & Privacy → Privacy.
- On macOS 13 or later, enable both under System Settings → Privacy & Security.

| macOS version | Processor | Test status |
|---|---|---|
| 27.3.1 | Apple Silicon | Main development and daily-use environment |
| 12.7.6 | Intel | Settings window, login item and relaunch checked with a test build; `Shift` switching not yet tested |
| 15, 26 | Apple Silicon, Intel | Launch tested automatically on every build; `Shift` switching not yet tested |
| Other versions, 12 or later | Apple Silicon, Intel | Expected to work, not individually tested |

The first launch displays Settings and the current permission state.

### First launch and updates

The DMG on the Releases page is ad-hoc signed and not notarized, so macOS blocks the first launch because it cannot verify the developer:

1. Drag ShiftIME to Applications, open it once and click **Done** on the warning.
2. Open System Settings → Privacy & Security and click **Open Anyway** near the bottom, then confirm. On macOS 12, the button is under System Preferences → Security & Privacy → General.

Each release has a different signing identity, so **after an update macOS usually treats the old Accessibility and Input Monitoring grants as invalid**. If Shift stops working, remove ShiftIME from both lists (`−`), add it again and enable it. The same applies to your own rebuilds.

## Local builds

Building from source requires a Swift 6 toolchain. You can also open `Package.swift` directly in Xcode.

```bash
# Pure-Swift state-machine and input-source classification checks
make test

# Create dist/ShiftIME.app
make app

# Create dist/ShiftIME-2.1.0.dmg
make dmg
```

Build a Universal Binary for both Apple Silicon and Intel:

```bash
BUILD_ARCHS="arm64 x86_64" VERSION=2.1.0 make dmg
```

Other supported build parameters:

```bash
VERSION=2.1.0 BUILD_NUMBER=2 CONFIGURATION=release make app
```

Run all local verification:

```bash
make verify
```

## Installing the DMG

1. Download and open `ShiftIME-<version>.dmg` from [Releases](https://github.com/TW527E/ShiftIME/releases/latest) (or a locally built `dist/ShiftIME-<version>.dmg`).
2. Drag `ShiftIME.app` to the `Applications` shortcut in the disk image.
3. Start ShiftIME from Applications.
4. Grant both keyboard permissions shown in Settings.

Upgrading from ShiftInput: quit and delete `ShiftInput.app` first, otherwise both apps respond to Shift. ShiftIME needs the keyboard permissions granted again, and its settings start from the defaults.

## GitHub Actions

`.github/workflows/build-dmg.yml` runs for:

- Pushes to `main`.
- Pull requests.
- Manual workflow dispatches.

The workflow runs checks, builds an `arm64 + x86_64` Universal Binary, packages and verifies a DMG, uploads it as a GitHub Actions artifact, and checks that it launches on macOS 15 and 26.

To publish a new version, change the semantic version in the root `VERSION` file (for example, `0.3.0`), commit it, and push it to `main`. After a successful build, the workflow automatically creates the matching `v0.3.0` tag and GitHub Release, attaches the DMG, and lists every commit since the previous version in the release notes. Existing version tags are never overwritten.

## Technical design

- Swift 6 (strict concurrency), SwiftUI (preferences window), AppKit (status bar and HUD), Core Graphics, and Text Input Source Services.
- `CGEventTap` intercepts keyboard events only; Shift-click and Shift-scroll are detected from the window server's event counters, so no mouse or scroll event passes through ShiftIME.
- System input-source notifications replace continuous polling.
- Each input-source notification uses one system snapshot to update persistence, Pinyin capability, and UI consistently.
- `TISSelectInputSource` performs input-source changes and the previous source is persisted; each switch is confirmed with the current source ID and selected state, retried a bounded number of times when necessary, and plain text keystrokes and Shift are deferred until confirmation completes, so a capital letter typed right after a switch is not seen by Pinyin as a bare Shift tap that toggles its Chinese/English mode.
- `Shift + Space` is forwarded as Apple's native `Option + Shift + H` command only when Apple Pinyin is detected.
- Foreground-app metadata is refreshed only when the active app changes; remote-app and game bypass checks do not poll windows or processes.
- A timed-out event tap recovers automatically; monitoring stops if permissions are revoked.
- A system-disabled event tap is rebuilt safely; changing shortcut settings needs no rebuild.

## Project layout

```text
.github/workflows/build-dmg.yml  GitHub Actions DMG build
VERSION                          Application and Release version
Sources/ShiftIMECore/          Testable pure-Swift domain logic and coordinator
Sources/ShiftIME/              AppKit / SwiftUI application and system integration
Tests/ShiftIMECoreTests/       Swift Testing unit test suite
Resources/AppIcon.png            1024px application icon master
Scripts/build-app.sh             .app build script
Scripts/generate-app-icon.sh     ICNS iconset generation script
Scripts/create-dmg.sh            DMG packaging script
Scripts/smoke-test-app.sh        App lifecycle and menu-bar check
Makefile
Package.swift
```

## License

[MIT](LICENSE)
