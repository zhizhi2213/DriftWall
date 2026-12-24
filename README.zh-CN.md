# DriftWall

[简体中文](README.zh-CN.md) · [English](README.md)

> **开源基础与重点声明**
>
> **DriftWall** 基于以下两个优秀的开源项目融合构建，核心底层能力均源自上游项目：
>
> - **[Phosphene](https://github.com/kageroumado/phosphene)**（MIT 协议）—— 提供 macOS 26+ 原生 `WallpaperExtensionKit` 视频墙纸扩展底座、资料库界面、深浅色配对、HDR、随机轮播、合集管理，以及 Scene 场景壁纸离线烘焙引擎（`WEBaker`）。
> - **[WallpaperMachine](https://github.com/MMFoundation/WallpaperMachine)**（GPL-3.0 协议）—— 提供纯 Swift 实现的 Steam Guard 扫码登录与原生 Steam CM/CDN 创意工坊下载协议（免 Steam 客户端、免 SteamCMD、免 Sevoflurane / Wine）。
>
> 本项目向上述两个上游项目的作者与社区致敬。由于融合了 WallpaperMachine 的 GPL-3.0 代码，DriftWall 整体遵循 **GNU General Public License v3.0 (GPL-3.0)** 协议开源。

---

## 为什么做 DriftWall？

macOS 上的动态壁纸方案往往面临两难：要么需要常驻体积庞大、吃内存的第三方渲染引擎，要么为了下载 Steam 创意工坊壁纸必须折腾 Windows 版 Steam / Wine / SteamCMD。

**DriftWall** 将两个开源项目的核心优势合二为一：

| 核心模块 | 源自上游项目 | 带来的体验 |
| --- | --- | --- |
| **原生墙纸播放与资料库** | [Phosphene](https://github.com/kageroumado/phosphene) | 走 macOS 26 原生 `WallpaperExtensionKit` 管线（与苹果自带航拍壁纸一致）。设好壁纸后直接退出 DriftWall，桌面与锁屏照常流畅播放，**零第三方渲染进程常驻内存**。 |
| **Steam 扫码登录与直下** | [WallpaperMachine](https://github.com/MMFoundation/WallpaperMachine) | 应用内直接浏览、搜索创意工坊，手机 Steam App 扫码确认即可原生下载（纯 Swift + `libzstd` / `SWCompression` / `zlib` 解压），**无 Rust、无 Wine、无 SteamCMD**。 |
| **DriftWall 整合增强** | DriftWall | 新增 **「下载中」** 队列与底部状态栏实时进度、**「可制作」** 内一键下载场景共享素材并自动刷新重评、支持 **JPG / PNG / HEIC 静态图片壁纸**、修复 **随机播放** 时实时识别当前壁纸、全新 macOS 26 极光液态玻璃图标及完整简体中文本地化。 |

---

## 主要功能

- **Steam 创意工坊原生扫码直下**
  - 应用内直接浏览与搜索 Wallpaper Engine 创意工坊。
  - 使用手机 **Steam App（Steam 令牌 → 扫描二维码）** 无密码登录即可下载（账号需已购买 Wallpaper Engine）。
  - 侧边栏独立 **「下载中」** 视图 + 底部状态栏实时进度摘要，支持查看已下字节、单条/全部取消与失败重试。
  - 纯 Swift 实现，无需安装 Steam 客户端、SteamCMD 或 Sevoflurane / Wine。
- **macOS 原生低内存播放**
  - 壁纸自动写入 **「系统设置 → 墙纸 → DriftWall — 视频壁纸」**（以及各自定义合集分组）。
  - 支持 **桌面 + 锁屏 + 屏保** 原生播放，退出主程序后仍由系统接管播放，极省内存。
  - 支持 **浅色/深色壁纸配对**、**HDR**、**合集管理**、**随机播放**（托盘预览与「使用中」实时同步当前播到的壁纸），以及全屏/遮挡自动暂停。
- **视频、场景与静态图片全覆盖**
  - **视频壁纸（Video）**：下载完成后自动加入「全部视频」，即下即用。
  - **场景壁纸（Scene）**：下载后会出现在「可制作」中，首次点击顶部横幅 **「下载场景共享素材」**（仅拉取 `assets/`），即可离线烘焙为无缝循环的低内存视频壁纸。
  - **静态图片壁纸（JPG / PNG / HEIC）**：支持通过 `+` 选择器或直接拖拽导入，自动封装为极轻量的 Rec.709 HEVC 单秒双帧文件，可与动态视频混排轮播、支持锁屏甚至同分辨率日夜配对。
- **纯净无打扰**
  - 已关闭上游遥测（`Digoxin`）与上游自动更新（`SilentUpdates`），无多余后台常驻。

---

## 运行环境

- **macOS 26+**（Apple Silicon / Intel）
- 已购买 **Wallpaper Engine** 的 Steam 账号（仅在下载创意工坊壁纸时需要；导入本地视频或静态图片无需登录 Steam）

---

## 安装与编译

### 方式一：GitHub Actions 云端自动编译（无需本地 Xcode）

仓库已内置工作流 [.github/workflows/build-dmg.yml](.github/workflows/build-dmg.yml)：

1. 打开仓库 **Actions → Build DMG**，运行工作流或从 `main` 的构建记录中下载 `DriftWall-macOS-DMG` 产物（推送 `v*` 标签也会自动发布 GitHub Release）。
2. 双击打开 `DriftWall.dmg`，将 **DriftWall.app** 拖入 `Applications`（应用程序）文件夹。

### 方式二：本机 Xcode 编译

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

> **首次打开提示**：开源自编译版本未经 Apple 公证，如系统提示无法验证开发者，请在 **「系统设置 → 隐私与安全性」** 中点击「仍要打开」，或在终端执行：
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/DriftWall.app
> ```

---

## 快速上手

1. 启动 **DriftWall**，切到侧边栏 **「创意工坊」**。
2. 浏览或搜索壁纸并点击 **「下载」**，首次下载按提示用手机 Steam App 扫码确认登录。
3. 在 **「下载中」** 或窗口底部状态栏可随时查看下载进度、取消或重试：
   - **视频壁纸**：下载完自动加入「全部视频」。
   - **场景壁纸**：在「可制作」里一次性下载共享素材后，点「制作视频…」即可离线烘焙。
   - **本地视频 / 静态图片（JPG / PNG / HEIC）**：直接拖进窗口或点击 `+` 导入。
4. 打开 **「系统设置 → 墙纸」**，在 **`DriftWall — 视频壁纸`** 分组下选用喜欢的壁纸或随机播放；选好后可直接退出 DriftWall。

> **网络排查提示**：下载创意工坊壁纸需要能够 TLS 连通 `*.steamserver.net`（Steam CM）与 `*.steamcontent.com`（Steam CDN）。若使用代理软件（TUN 或系统代理）时遇到 `TLS 错误` 或连接超时，请检查分流规则，确保 `*.steamserver.net` 走可连通的代理节点而非被重置的直连线路。

---

## 开源致谢与许可协议

本项目依据 **GNU General Public License v3.0 (GPL-3.0)** 协议发布，详见 [LICENSE](LICENSE)。

- **[Phosphene](https://github.com/kageroumado/phosphene)**（作者：kageroumado，MIT 协议）—— macOS 原生 `WallpaperExtensionKit` 墙纸扩展、资料库界面、深浅色配对与 `WEBaker` 场景离线烘焙器。
- **[WallpaperMachine](https://github.com/MMFoundation/WallpaperMachine)**（作者：MMFoundation，GPL-3.0-only 协议）—— 原生 Steam Guard 二维码登录与 Steam CM/CDN 创意工坊下载协议。

*Wallpaper Engine 是 Wallpaper Engine Team 的商标；Steam 是 Valve Corporation 的商标。DriftWall 为独立开源项目，与上述公司无隶属关系。*
