# orvios

A lightweight, modular macOS menu bar utility hub.

**orvios** keeps a single icon in your menu bar. Click it to reveal a floating utility bar with individual icons for each utility — click a utility icon to open its inline controls, or Option-click / right-click to toggle it on the spot.

## Included Utilities

### Force Click → Middle Click
Maps Force Touch **Stage 2 Force Click** on a MacBook or Magic Trackpad to a native **middle click** (open links in a new tab, close browser tabs, etc.).

- Zero latency on normal left clicks and drags.
- Swallows Stage 2 pressure events so macOS Look Up / Quick Look does not pop up.
- Cancels the pending left-click on release so links do not also navigate the current tab.
- Configurable trigger timing (**On Force Click** vs **On Release**), drag tolerance, modifier key preservation (e.g. `Shift + Force Click`), optional extra haptic feedback, and per-app exclusions.
- Self-healing `CGEventTap` with automatic Accessibility permission detection.

## Updating

**orvios** checks the rolling `latest` GitHub Release automatically and can update itself directly from the menu bar:

- Click the menu bar icon and open the `⋯` menu (or right-click the menu bar icon) → **Check for Updates…** / **Install Update**.
- When an update is available, an inline banner appears in the floating utility bar with a one-click **Update** button that verifies the SHA-256 checksum, replaces `orvios.app`, and relaunches automatically.
- Automatic update checks can be toggled in **Settings → General → Updates**.

## Requirements

- macOS 14.0 (Sonoma) or later
- Force Touch trackpad with **Force Click and haptic feedback** enabled in **System Settings → Trackpad**
- **Accessibility** permission granted to `orvios` in **System Settings → Privacy & Security → Accessibility**

## Building on macOS

Run the unit tests:

```bash
swift test
```

Build and package a universal `build/orvios.app` (`arm64` + `x86_64`):

```bash
bash scripts/bundle-app.sh
```

Build an Apple Silicon-only binary (`arm64`):

```bash
ARCH=arm64 bash scripts/bundle-app.sh
```

Optional persistent code signing (preserves macOS Accessibility permission across in-app updates): set `ORVIOS_CODESIGN_IDENTITY` locally, or configure `MACOS_CERT_P12` (base64 `.p12`) and `MACOS_CERT_PASSWORD` in GitHub Actions repository secrets.

Install into `/Applications`:

```bash
cp -R build/orvios.app /Applications/
open /Applications/orvios.app
```

## Architecture

- `Sources/OrviosCore/` — Pure Swift domain models and deterministic engines (unit-tested with `swift test`).
- `Sources/Orvios/Core/` — `OrviosUtility` protocol and `UtilityRegistry`.
- `Sources/Orvios/UI/MenuBar/` — Single `NSStatusItem` (`StatusBarController`), floating `UtilityBarPanel`, icon dock strip (`UtilityBarView`), and tile controls (`UtilityIconTileView`).
- `Sources/Orvios/UI/Settings/` — Sidebar settings window automatically populated from registered utilities.
- `Sources/Orvios/Utilities/` — Self-contained utility modules.

### Adding a New Utility

1. Create a folder under `Sources/Orvios/Utilities/<UtilityName>/`.
2. Implement an `@Observable` class conforming to `OrviosUtility` (providing `descriptor`, `isEnabled`, `healthState`, lifecycle methods, `makePopoverView`, and `makeSettingsView`).
3. Register an instance inside `AppDelegate.registerUtilities()`.

It will automatically appear as a new icon in the revealed menu bar utility strip, in the status icon right-click menu, and in the Settings sidebar.
