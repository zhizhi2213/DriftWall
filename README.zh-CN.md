# DriftWall

[简体中文](README.zh-CN.md) · [English](README.md)

一款简洁、极致省内存的 macOS 动态壁纸软件，将 **Steam 创意工坊扫码直下** 与 **macOS 原生系统墙纸管线** 合二为一：

- **免 Steam 客户端、免 SteamCMD、免 Sevoflurane / Wine**：内置创意工坊浏览与搜索，手机 Steam App 扫码登录后直接下载壁纸（支持大陆 CDN）。
- **极致省内存、用完即关**：视频壁纸下载后自动写入 macOS **「系统设置 → 墙纸」**（与苹果自带航拍壁纸走同一套 `WallpaperExtensionKit` 原生管线）。选好壁纸后直接退出 DriftWall，桌面与锁屏照常流畅播放，**不常驻第三方渲染进程**。
- **也支持 Scene 壁纸离线转视频**：可在设置或详情页一键下载共享 Scene 资源（仅拉取 `assets/`，无需装 Windows 版 Steam），再离线烘焙成无缝循环原生视频。
- **纯净无打扰**：纯 Swift 实现（无 Rust、无 Electron），已关闭上游遥测与上游自动更新。

## 使用流程

1. 打开 DriftWall → 侧边栏进入 **Workshop（创意工坊）**。
2. 浏览或搜索喜欢的壁纸，点击 **Download（下载）**。
3. 首次下载会弹出 Steam 二维码，用手机 Steam App（令牌 → 扫描二维码）扫码确认即可（账号需已购买 Wallpaper Engine）。
4. **Video 类壁纸**下载完成后会自动加入视频库；打开 macOS **系统设置 → 墙纸** 即可选用，之后可以直接退出 DriftWall。

## 云端自动编译打包（无需本地安装 Xcode）

本仓库已配置好 GitHub Actions（[.github/workflows/build-dmg.yml](.github/workflows/build-dmg.yml)）：

1. 将仓库推送到 GitHub。
2. 每次推送到 `main` 或在 **Actions → Build DMG** 手动触发，云端 `macos-26` + Xcode 26 会自动编译并打包生成 `DriftWall.dmg`（在 Artifact 中直接下载）。
3. 推送 `v*` 标签（如 `git tag v1.0.0 && git push --tags`）会自动创建 GitHub Release 并附带 `.dmg` 与 SHA-256 校验文件。

> 首次打开未公证的开源构建版时，若 macOS 提示无法验证开发者，请在「系统设置 → 隐私与安全性」中点击「仍要打开」（或终端执行 `xattr -dr com.apple.quarantine /Applications/DriftWall.app`）。

## 开源致谢与协议

本项目基于 **GNU General Public License v3.0 (GPL-3.0)** 开源，详见 [LICENSE](LICENSE)。

- macOS 原生墙纸扩展、库管理界面与 Scene 离线烘焙器来自 [Phosphene](https://github.com/kageroumado/phosphene)（MIT）。
- Steam 扫码登录与原生 CM/CDN 下载协议来自 [WallpaperMachine](https://github.com/MMFoundation/WallpaperMachine)（GPL-3.0-only）。
