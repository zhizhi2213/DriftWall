# DriftWall

[简体中文](README.zh-CN.md) · [English](README.md)

A lightweight, low-memory macOS live wallpaper app combining **Steam Workshop QR-code downloading** (no Steam client, no SteamCMD, no Wine/Sevoflurane) with **macOS native WallpaperExtensionKit playback** (plays on both desktop and lock screen even after you quit the app).

## What it combines

- **Built-in Steam Workshop browser & QR downloader** (adapted from [WallpaperMachine](https://github.com/MMFoundation/WallpaperMachine)):
  - Browse and search Wallpaper Engine's Steam Workshop directly in the app.
  - Scan a QR code with the Steam mobile app (Steam Guard) to download Workshop wallpapers — no password typed, no Windows Steam / Sevoflurane / SteamCMD needed.
  - Pure Swift decompression (`libzstd` + `SWCompression` + `zlib`), zero Rust runtime, zero Wine overhead.
  - Mainland China CDN support out of the box.
- **macOS native wallpaper pipeline** (built on [Phosphene](https://github.com/kageroumado/phosphene)):
  - Video wallpapers are added directly to **System Settings → Wallpaper** (same pipeline as Apple's built-in Aerials).
  - Quit DriftWall once your wallpaper is set — **zero extra resident memory** from a third-party renderer.
  - Supports Light/Dark pairs, HDR, multi-display/Space selection, fullscreen/occlusion pause, and optional offline baking of Scene wallpapers into looping native videos (via built-in shared Scene assets download).
- **Clean & private**:
  - Upstream telemetry and upstream auto-updater disabled.

## Requirements

- macOS 26+ (Apple Silicon or Intel)
- A Steam account that owns **Wallpaper Engine** (required by Steam to download Workshop items)

## Building via GitHub Actions (No Local Xcode Required)

1. Push this repository to GitHub.
2. Open the **Actions** tab → **Build DMG** → run the workflow (or push a `v1.0.0` tag to publish a GitHub Release).
3. Download `DriftWall-macOS-DMG` from the workflow artifacts, open the `.dmg`, and drag **DriftWall.app** into **Applications**.

> Because ad-hoc builds are not notarized by Apple, on first launch right-click **DriftWall.app** → **Open** (or allow it in **System Settings → Privacy & Security**).

## Credits & License

DriftWall is licensed under **GNU General Public License v3.0 (GPL-3.0)** — see [LICENSE](LICENSE).

- Native macOS wallpaper extension, library UI, and Scene baker from [Phosphene](https://github.com/kageroumado/phosphene) (MIT License).
- Native Steam QR sign-in and Steam CM/CDN download protocol from [WallpaperMachine](https://github.com/MMFoundation/WallpaperMachine) (GPL-3.0-only).

Wallpaper Engine is a trademark of Wallpaper Engine Team; Steam is a trademark of Valve Corporation. DriftWall is an independent open-source project.
