<div align="center">

<img src="docs/assets/logo.png" width="84" height="84" alt="Kineo Logo" />

# Kineo

**为 macOS · Windows · Linux · iOS · Android · Android TV 打造的原生 4K 极简影院端**

*Cross-platform native 4K cinema player built with Flutter & `libmpv`*

<p>
  <a href="https://github.com/SunXin121/Kineo/releases/latest">
    <img src="https://img.shields.io/github/v/release/SunXin121/Kineo?style=flat-square&color=E50914&label=Release" alt="Latest Release" />
  </a>
  <a href="https://github.com/SunXin121/Kineo/actions/workflows/ci.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/SunXin121/Kineo/ci.yml?style=flat-square&label=CI" alt="CI Status" />
  </a>
  <img src="https://img.shields.io/badge/Flutter-3.24%2B-02569B?style=flat-square&logo=flutter&logoColor=white" alt="Flutter" />
  <img src="https://img.shields.io/badge/Engine-libmpv%204K-6A4C93?style=flat-square" alt="libmpv 4K" />
  <img src="https://img.shields.io/badge/Platforms-macOS%20%7C%20Win%20%7C%20Linux%20%7C%20iOS%20%7C%20Android%20%7C%20TV-2B2D42?style=flat-square" alt="Platforms" />
  <a href="LICENSE">
    <img src="https://img.shields.io/github/license/SunXin121/Kineo?style=flat-square&color=2EA043" alt="MIT License" />
  </a>
</p>

<p>
  <a href="#核心特性">核心特性</a> ·
  <a href="#界面预览">界面预览</a> ·
  <a href="#下载与安装">下载与安装</a> ·
  <a href="#快速上手">快速上手</a> ·
  <a href="#播放器快捷键">快捷键</a> ·
  <a href="#从源码构建">从源码构建</a>
</p>

</div>

<p align="center">
  <img src="docs/assets/01_hero_cover.png" alt="Kineo 全端影院视图" width="100%" />
</p>

> [!NOTE]
> **空壳声明**：Kineo 是一款纯本地开源播放器与界面客户端，不内置、不提供、不托管任何影视或直播片源。首次使用请在应用「设置」中自行导入订阅配置、直播源或登录个人网盘账号。

---

## 核心特性

### 极简全端影院体验
- **一套代码，全端原生自适应**：桌面端（macOS / Windows / Linux）与 Android TV 采用可折叠毛玻璃左导航栏，完整支持鼠标悬停、键盘快捷键与遥控器 2D 方向键焦点漫游；iOS 与 Android 手机自动切换为底部磨砂导航与手势交互。
- **双主题视觉美学**：支持 **黑曜石暗色** 与 **晨雾白画廊** 双主题切换；首页与片库内置 16:9 剧照舞台与三向云雾羽化渐变，悬停或聚焦海报即时切换高清剧照。
- **单壳无缝播放工作流**：播放页无缝嵌入主壳体，保留左侧导航栏与右侧三合一面板（**选集 / 换源 / 弹幕**），支持 `W` / `F` 一键切换沉浸剧场或全屏模式。
- **0.1 秒本地快照秒开**：基于 Stale-While-Revalidate 本地快照机制，冷启动瞬间渲染首页海报墙，随后在后台静默同步最新片单。

### 原生 `libmpv` 4K 硬解引擎
- **全格式 4K 原盘与杜比视界**：基于 `media_kit`（`libmpv`）全平台原生硬解 MKV / MP4 / M3U8、H.265 10-bit 4K 原盘、HDR 及 **Dolby Vision Profile 5**（内置 GLSL 色彩映射着色器）。
- **Linux 深度渲染优化**：自研非阻塞 `EGLImage` + `EGLSyncKHR` 纹理管线，解决 Flutter 3.38+ 在 Wayland / NVIDIA 下的高刷 UI 与弹幕掉帧卡顿，并提供 64 字节对齐双缓冲软解兜底。
- **完整观影增强能力**：内置 M3U8 切片级智能去广告、自定义 HTTP Header 透传、多音轨切换、内封与网盘同目录外挂字幕自动匹配、实时弹幕与密度热力图、倍速播放与精准断点续播。

### 三网盘 4K 直链与多画质智能分路
- **夸克网盘 & UC 网盘**：支持官方扫码登录与原画直链解析，直通 4K 高码率流媒体。
- **零 AppKey 百度网盘双通道引擎**：支持官码直扫、Cookie 导入与局域网推送，自动转存至 `/Kineo_Temp` 并定期自动清理；SVIP 走 PC P2SP 并发加速解锁高速原画，普通/VIP 自动切换免限速 `M3U8_AUTO_1080` HLS 本地代理并剥离前置广告。
- **多清晰度智能拆路与去重**：自动识别同一网盘分享中的多清晰度/多目录版本（如 4K 杜比视界、4K HDR、1080P），拆分为独立清晰度线路并按集号去重，默认优先高画质，换源时自动按集号同步续播进度。

### 多源生态、极速搜片与元数据刮削
- **开放多源兼容**：支持标准苹果 CMS（JSON / XML）、TVBox JSON 订阅、通用 MacCMS 网盘目录站、盘搜聚合及链接有效性检测、短剧专区与 M3U / TXT 直播源（支持 EPG 节目单）。
- **拼音首字母实时联想聚搜**：输入 2 位及以上拼音首字母（如 `QYN`、`SHWJ`）即刻浮现中文片名胶囊，一键并发聚合检索多站源，4K 网盘结果自动置顶。
- **免 Key 豆瓣刮削 + 可选 TMDB**：开箱即可拉取豆瓣片库推荐、高清横版剧照、评分与简介（30 天本地磁盘缓存），并自动为网盘播放历史与收藏回填封面；填入个人 TMDB Token 后可进一步解锁 1080P 剧照与透明 ClearLogo。
- **局域网推送与配置备份**：内置局域网扫码推送服务，手机端可一键向电视/电脑推送订阅地址与网盘凭据；支持完整配置 JSON 的合并或覆盖式导入导出。

---

## 界面预览

### 片库影院墙
![片库影院墙](docs/assets/02_browse_theater.png)
<sub>顶部频道胶囊与海报墙实时联动，悬停或遥控器聚焦海报即可无缝切换右上角剧照舞台。</sub>

### 全屏沉浸详情
![全屏沉浸详情](docs/assets/03_detail_cinema.png)
<sub>摒弃传统预览小窗，以全幅羽化剧照承载评分、演职员、简介、多清晰度线路与分段选集。</sub>

### 单壳多源实时聚搜
![单壳多源实时聚搜](docs/assets/04_search_hub.png)
<sub>多站源与盘搜并发检索，4K 网盘源自动置顶，点击直入详情并保留当前检索结果。</sub>

---

## 下载与安装

前往 [**GitHub Releases**](https://github.com/SunXin121/Kineo/releases/latest) 获取最新预编译安装包（每次发布均附带 `SHA256SUMS.txt` 校验文件）：

| 平台 | 安装包 | 安装说明 |
| --- | --- | --- |
| **macOS (Apple Silicon)** | `Kineo-v1.0.21-macos-arm64.dmg` | 拖入「应用程序」；如首次打开提示未公证，执行 `xattr -dr com.apple.quarantine /Applications/Kineo.app` 或在系统设置中放行 |
| **Windows (x64)** | `Kineo-v1.0.21-windows-x64-setup.exe` / `Kineo-v1.0.21-windows-x64.zip` | 提供标准安装程序（Inno Setup）与绿色便携免安装版（ZIP），按需下载使用 |
| **Linux (x64)** | `Kineo-v1.0.21-linux-x64.{deb,AppImage,tar.gz}` | 原生 GTK 3 + `libmpv` 桌面端；Debian/Ubuntu 推荐 `.deb`，通用发行版推荐 `AppImage` |
| **iOS / iPadOS** | `Kineo-v1.0.21-ios-unsigned.ipa` | 纯净无签名 IPA，可通过 AltStore / SideStore / TrollStore 等自签工具安装 |
| **Android 手机 / 64 位 TV** | `Kineo-v1.0.21-android-arm64_v8a.apk` | 包名 `com.kineo.app`，内置 Android TV 桌面横幅与遥控器适配 |
| **Android 32 位兼容** | `Kineo-v1.0.21-android-armeabi_v7a.apk` | 适用于老旧 32 位 Android 设备或电视盒子 |

---

## 快速上手

1. **导入片源与直播源**：进入「设置」→「站源管理 / 直播源」，支持订阅链接导入、粘贴 JSON 配置，或开启局域网推送用手机扫码发送。
2. **绑定个人网盘（可选）**：进入「设置」→「网盘账号」，扫码登录夸克、UC 或百度网盘，即可在网盘站点与盘搜中直接原画播放。
3. **配置元数据（可选）**：默认免配置启用豆瓣剧照与封面回填；如需 TMDB 1080P 剧照与 ClearLogo，可在「设置」中填入个人 TMDB Read Access Token。
4. **多设备迁移**：在「设置」中导出配置备份 JSON，即可在其他设备按「合并」或「覆盖」模式一键恢复站点、凭据与观影记录。

---

## 播放器快捷键

| 按键 | 功能 |
| --- | --- |
| `Space` / `K` | 播放 / 暂停 |
| `←` / `→` | 快退 / 快进 10 秒 |
| `↑` / `↓` | 沉浸模式下调节音量 ±10% |
| `W` | 切换剧场沉浸模式（隐藏/显示导航与右侧栏） |
| `F` | 切换全屏模式 |
| `M` | 静音 / 取消静音 |
| `D` | 快速开启 / 关闭弹幕 |
| `P` / `[` | 上一集 |
| `N` / `]` | 下一集 |
| `Esc` | 退出全屏 / 沉浸模式，或返回上一页 |

---

## 从源码构建

### 环境要求

- **Flutter**：`3.24+`（推荐最新 `stable` 频道）与对应 Dart SDK
- **macOS / iOS**：Xcode + CocoaPods
- **Windows**：Visual Studio 2022（勾选 *Desktop development with C++*）
- **Android**：JDK 21 + Android SDK
- **Linux（Debian / Ubuntu）**：
  ```bash
  sudo apt-get update
  sudo apt-get install -y \
    clang cmake ninja-build pkg-config desktop-file-utils \
    libgtk-3-dev liblzma-dev libx11-dev libxi-dev libmpv-dev libepoxy-dev
  ```

### 获取代码与编译

```bash
git clone https://github.com/SunXin121/Kineo.git
cd Kineo

flutter pub get
flutter analyze
flutter test

# macOS Release
flutter build macos --release

# Windows Release
flutter build windows --release

# Linux Release
flutter build linux --release

# iOS Unsigned Release
flutter build ios --release --no-codesign

# Android Split APKs (手机 & Android TV)
flutter build apk --release --split-per-abi
```

### 项目结构速览

```text
lib/
├── core/
│   ├── cloud/       # 夸克 / UC / 百度双通道引擎、本地流媒体代理、智能分路与外挂字幕匹配
│   ├── danmaku/     # 弹幕拉取、剧集匹配与渲染数据模型
│   ├── history/     # 跨源/跨画质集号解析与续播匹配器
│   ├── metadata/    # 豆瓣免 Key 刮削与可选 TMDB 剧照/ClearLogo 服务
│   ├── pansou/      # 盘搜聚合、相关性排序与链接存活检测
│   ├── player/      # Dolby Vision Profile 5 着色器与 M3U8 去广告引擎
│   ├── sources/     # 苹果 CMS / TVBox / 网盘站 / 短剧 / 直播 EPG / 局域网推送 / 拼音联想
│   └── storage/     # 本地持久化快照与配置备份导入导出
└── ui/
    ├── pages/       # 首页、片库、搜索、片单历史、直播、短剧、详情、播放器、设置
    ├── shell/       # 全端自适应单壳框架与 TV D-Pad 焦点系统
    └── widgets/     # 海报卡片、剧照舞台、右侧三合一面板、弹幕叠层等通用组件
linux/
└── media_kit_video_override/  # Flutter Linux Wayland / NVIDIA 非阻塞 EGL 渲染补丁
```

---

## 致谢与协议

- 感谢 [Flutter](https://flutter.dev)、[media_kit / libmpv](https://github.com/media-kit/media-kit) 及整个开源社区的优秀基础设施。
- 本项目基于 [MIT License](LICENSE) 开源发布，仅供学习与个人本地媒体播放研究使用，请遵守当地法律法规。
