<div align="center">

<img src="docs/assets/logo.png" width="56" height="56" alt="Kineo" />

# Kineo

为 macOS · Windows · Linux · iOS · Android · Android TV 打造的全平台极简影院端

</div>

<p align="center">
  <img src="docs/assets/01_hero_cover.png" alt="Kineo 全端影院视图" width="100%" />
</p>

## 设计理念与核心特性

**Kineo** 基于 **Flutter + `media_kit`（`libmpv`）** 一套代码构建全平台原生影院体验，融合黑曜石暗色 / 晨雾白画廊双主题美学与原生 4K 硬解实力。

- **全端自适应单壳交互**：桌面端与 Android TV 采用可折叠毛玻璃左栏，支持鼠标悬停、键盘快捷键与遥控器方向键游走；iPhone 与 Android 手机自动切换为底部磨砂导览栏与沉浸竖屏布局。
- **剧照舞台与三向云雾羽化**：右上角 16:9 剧照舞台结合左、下、角三向 100% 丝滑羽化渐变融入 `#0A0B0E` 黑曜石画布，悬停或聚焦海报实时切换高清剧照。
- **原生 `libmpv` 4K 硬解播放器**：全平台原生硬解 MKV / MP4 / M3U8 / H.265 10-bit 4K 原盘与杜比视界 Profile 5，支持自定义 HTTP 请求头透传、多音轨切换、内封与外挂字幕、弹幕与热力图、倍速及精准断点续播。
- **跨平台多源与三盘 4K 极速直链引擎**：内置标准苹果 CMS（JSON / XML）、TVBox JSON 订阅解析、通用 MacCMS 网盘目录站（HTML，全格式抓链与 JS 转义解码）、盘搜聚合及 M3U / TXT 直播源（含 EPG 节目单），支持手机扫码局域网推送与 JSON 导入；支持夸克官方扫码、UC 4K 直链与**零 AppKey 百度网盘双通道引擎**（官码直扫 / 粘贴 Cookie / 局域网推流，自动转存 `/Kineo_Temp` 并定期清理；SVIP 走 PC P2SP 协议解锁高速 CDN 并发原画，普通/VIP 自动切换免限速 `M3U8_AUTO_1080` HLS 代理并自动剥离前置广告）。
- **免 Key 豆瓣高清剧照与可选 TMDB**：开箱免配置拉取豆瓣横版高清剧照、评分与简介，本地 30 天磁盘缓存；填入个人 TMDB Token 后可进一步解锁 1080P 剧照与透明 ClearLogo。
- **拼音首字母实时联想搜片**：在搜索栏输入 2 位及以上拼音首字母（如 `QYN`、`SHWJ`），结合本地片单匹配与直连在线联想接口实时浮现中文片名胶囊，遥控器方向键点选即刻聚搜并落焦首张海报。
- **0.1 秒本地快照秒开**：基于 Stale-While-Revalidate 本地快照缓存，冷启动瞬间呈现首页海报墙，随后后台静默刷新。

## 界面预览

![片库影院墙](docs/assets/02_browse_theater.png)
<sub>片库影院墙 — 顶部频道胶囊与海报墙联动，悬停或聚焦实时切换右上角剧照舞台。</sub>

![无小窗全屏沉浸详情](docs/assets/03_detail_cinema.png)
<sub>全屏沉浸详情页 — 摒弃预览小窗，以全幅羽化剧照承载评分、简介、多线路与分段选集。</sub>

![单壳多源实时聚合搜片](docs/assets/04_search_hub.png)
<sub>单壳聚合搜片 — 多站源并发检索，4K 网盘源自动置顶，点击直入详情并保留当前结果。</sub>

## 平台与安装包

| 平台 | 安装包 | 说明 |
| --- | --- | --- |
| **macOS (Apple Silicon)** | `Kineo-v1.0.18-macos-arm64.dmg` | 拖入「应用程序」即可使用（首次运行若提示未公证，右键选择打开或在系统设置中放行） |
| **Windows (x64)** | `Kineo-v1.0.18-windows-x64.zip` | 便携免安装版，解压后直接运行 `Kineo.exe` |
| **Linux (x64)** | `Kineo-v1.0.18-linux-x64.{tar.gz,deb,AppImage}` | 原生 GTK + `libmpv` 桌面端 |
| **iPhone / iPad (iOS)** | `Kineo-v1.0.18-ios-unsigned.ipa` | 纯净无签名 IPA，可使用自签工具（如 LCSign / AltStore / TrollStore）安装 |
| **Android 手机 / 64 位 TV** | `Kineo-v1.0.18-android-arm64_v8a.apk` | 独立包名 `com.kineo.app`，自带电视桌面横幅 |
| **Android 32 位兼容** | `Kineo-v1.0.18-android-armeabi_v7a.apk` | 适用于 32 位 Android 设备 |

- **空壳说明**：Kineo 为纯本地播放器与界面壳，不内置、不提供任何影视或直播源；首次使用请在「设置」通过订阅链接、粘贴 JSON 或手机扫码局域网推送导入配置，或扫码绑定个人网盘。

## 从源码构建

### 环境要求

- Flutter `3.24+`（推荐最新 `stable`）与 Dart SDK
- macOS / iOS：Xcode + CocoaPods
- Android：JDK 21 + Android SDK
- Windows：Visual Studio 2022（Desktop development with C++）
- Linux：Clang + CMake + Ninja + GTK 3 + `libmpv`

### 常用命令

```bash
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

## 致谢与协议

感谢 [Flutter](https://flutter.dev)、[media_kit / libmpv](https://github.com/media-kit/media-kit) 及开源社区的优秀基础设施。

本项目遵循 [MIT License](LICENSE) 开源协议发布。
