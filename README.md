# DriftWall

[简体中文](README.zh-CN.md) · [English](README.md)

> **Upstream Attribution**
>
> **DriftWall** is an open-source macOS wallpaper app built by combining two outstanding open-source projects:
>
> - **[Phosphene](https://github.com/kageroumado/phosphene)** *(MIT License)* — macOS 26+ native `WallpaperExtensionKit` playback engine, wallpaper library UI, Light/Dark pairs, HDR, Shuffle, Collections, and offline `WEBaker` Scene-to-video renderer.
> - **[WallpaperMachine](https://github.com/MMFoundation/WallpaperMachine)** *(GPL-3.0 License)* — pure-Swift Steam Guard QR-code sign-in and native Steam CM/CDN Workshop download protocol (no Steam client, no SteamCMD, no Wine/Sevoflurane).
>
> All core credit for the native wallpaper pipeline and Steam Workshop protocol belongs to the respective upstream authors and communities. Because DriftWall incorporates GPL-3.0 code from WallpaperMachine, this project is licensed under **GNU General Public License v3.0 (GPL-3.0)**.

---

## Why DriftWall?

Many macOS live wallpaper tools either keep a heavy third-party rendering engine running in the background or require installing Windows Steam / Wine / SteamCMD just to download Steam Workshop wallpapers.

**DriftWall** combines the best of both worlds into a clean, pure-Swift macOS app:

| Module | Powered By | What It Brings to DriftWall |
| --- | --- | --- |
| **Native Wallpaper Engine & Library** | [Phosphene](https://github.com/kageroumado/phosphene) | Runs through macOS 26's native `WallpaperExtensionKit` (same pipeline as Apple's Aerials). Plays on both Desktop and Lock Screen with **zero third-party renderer memory after quitting the app**. |
| **Steam QR Sign-In & Workshop Downloader** | [WallpaperMachine](https://github.com/MMFoundation/WallpaperMachine) | Browse/search Wallpaper Engine's Workshop directly inside the app, scan a QR code with the Steam mobile app, and download directly via Steam CM/CDN in pure Swift (`libzstd` + `SWCompression` + `zlib`) — no Rust, no Wine, no SteamCMD. |
| **DriftWall Additions** | DriftWall | Unified **Downloading** queue & status bar progress, guided one-click **Shared Scene Assets** download for Scene baking, **JPG / PNG / HEIC** static image wallpaper support, live active-video detection during **Shuffle**, macOS 26 Liquid Glass Aurora icon, and simplified Chinese localization. |

---

## Features

- **Zero-Bloat Steam Workshop Downloads**
  - Built-in Workshop catalog browser and search.
  - Passwordless **Steam Guard QR-code sign-in** (your Steam account must own *Wallpaper Engine*).
  - Dedicated **Downloading** sidebar queue and bottom status bar progress with byte counts, cancel, and retry controls.
  - Supports mainland China CDN regions; pure Swift decompression with zero Wine or Rust runtime.
- **Native Low-Memory macOS Playback**
  - Wallpapers appear directly under **System Settings → Wallpaper → DriftWall — Video Wallpapers** (and per-collection groups).
  - Once set, you can quit DriftWall completely — macOS's native wallpaper system continues playing smoothly on Desktop, Lock Screen, and Screensaver.
  - Supports **Light/Dark appearance pairs**, **HDR**, **Collections**, **Shuffle** (with live active-wallpaper detection in the menu bar popover and **In Use** view), and automatic pause when fullscreen or occluded.
- **Scene & Static Image Support**
  - **Video wallpapers** (`MP4` / `MOV` / `M4V`) are automatically added to your library right after download.
  - **Scene wallpapers** can be baked offline into seamless, low-memory looping videos from **Ready to Make** after a one-time **Shared Scene Assets** download (no Windows Steam install required).
  - **Static image wallpapers** (`JPG` / `PNG` / `HEIC`) can be added via file chooser or drag-and-drop and work across Lock Screen, Collections, Shuffle, and Light/Dark Pairs with negligible memory/CPU overhead.
- **Clean & Private**
  - Upstream telemetry (`Digoxin`) and upstream auto-updater (`SilentUpdates`) are disabled.

---

## Requirements

- **macOS 26+** (Apple Silicon or Intel)
- A Steam account that owns **Wallpaper Engine** (required by Steam to download Workshop items; not needed if you only import local videos or images)

---

## Installation

### Option 1: Download / Build via GitHub Actions (No Local Xcode Needed)

This repository includes [.github/workflows/build-dmg.yml](.github/workflows/build-dmg.yml):

1. Open the **Actions** tab → **Build DMG** → run the workflow (or download the latest artifact from a run on `main`, or push a `v*` tag to create a Release).
2. Open `DriftWall.dmg` and drag **DriftWall.app** into **Applications**.

### Option 2: Build Locally with Xcode

```bash
xcodebuild build \
  -project DriftWall.xcodeproj \
  -scheme DriftWall \
  -configuration Release \
  -derivedDataPath build \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="-" \
  DEVELOPMENT_TEAM=""

./scripts/package-dmg.sh build/Build/Products/Release/DriftWall.app dist/DriftWall.dmg
```

> **First-launch Gatekeeper note**: Because ad-hoc builds are not notarized by Apple, if macOS blocks the first launch, allow it in **System Settings → Privacy & Security** or run:
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/DriftWall.app
> ```

---

## Quick Start

1. Launch **DriftWall** and open **Workshop** in the sidebar.
2. Click **Download** on any wallpaper — on first use, scan the QR code with the **Steam mobile app** (*Steam Guard → Scan QR Code*).
3. Track progress anytime in the **Downloading** tab or the bottom status bar.
   - **Video wallpapers** appear in **All Videos** automatically once downloaded.
   - **Scene wallpapers** appear in **Ready to Make**; click **Download Shared Scene Assets** once, then click **Make Videos…** to bake them into low-memory videos.
   - **Local videos & static images (`JPG` / `PNG` / `HEIC`)** can be dropped directly onto the window or imported via `+`.
4. Open **System Settings → Wallpaper** and pick your wallpaper (or Shuffle) under **DriftWall — Video Wallpapers**.

> **Network tip**: Steam Workshop downloads require TLS connectivity to `*.steamserver.net` (Steam CM) and `*.steamcontent.com` (Steam CDN). If downloads fail with a TLS error while using a proxy/TUN tool, ensure `*.steamserver.net` is routed through a reachable node rather than a blocked direct route.

---

## Credits & License

DriftWall is released under the **GNU General Public License v3.0 (GPL-3.0)** — see [LICENSE](LICENSE).

- **[Phosphene](https://github.com/kageroumado/phosphene)** by kageroumado — licensed under the MIT License (native macOS `WallpaperExtensionKit` wallpaper extension, library UI, appearance pairs, and `WEBaker` Scene baker).
- **[WallpaperMachine](https://github.com/MMFoundation/WallpaperMachine)** by MMFoundation — licensed under GPL-3.0-only (native Steam Guard QR sign-in and Steam CM/CDN Workshop download protocol).

*Wallpaper Engine is a trademark of Wallpaper Engine Team; Steam is a trademark of Valve Corporation. DriftWall is an independent open-source project and is not affiliated with Valve or Wallpaper Engine Team.*
