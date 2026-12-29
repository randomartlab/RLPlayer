# RLPlayer macOS 本机版

当前打包版本 **v1.11.9+2044**（Apple Silicon ARM64），包含备用源与「网络作品跟随切换源」开关。压缩包为 `dist/RLPlayer-v1.11.9-macos-arm64.zip`，同目录附 SHA-256 校验文件；已验证启动、设置界面和包内签名，v1.11.7 压缩包保留供回退。macOS 与 Android 在同一 Flutter 工程中共用在线浏览、本地扫描、搜索、下载、账号歌单、播放历史、字幕库和播放器业务实现，平台差异由原生工程和少量服务适配。

## 运行

本机安装入口：`~/Applications/RLPlayer.app`。工作空间保留 `dist/RLPlayer.app` 和压缩包。

```bash
open "$HOME/Applications/RLPlayer.app"
```

点击「本地库 → 添加音频目录」，可用 Finder 选择 Mac、外置磁盘或已挂载网络磁盘中的文件夹。音频仍读取原文件；作品下载与字幕导入写入各自的保存目录。字幕导入支持 Finder 多选 ZIP 和字幕文件，保留原有递归嵌套、恢复任务和重复导入逻辑。

| 数据 | 默认位置 |
| --- | --- |
| 整部作品下载 | `~/Downloads/RLPlayer/` |
| 中央字幕库 | `~/Music/RLPlayer/Subtitles/`，可在字幕库中更改 |
| 作品数据库、封面缓存、诊断 | `~/Library/Application Support/dev.rlplayer.macos/` |
| 账号凭据 | macOS 登录钥匙串，通过 flutter_secure_storage 保存 |

Mac 是独立安装，需重新选择本机音频目录、导入字幕并登录账号；没有自动读取或搬运 Android 私有数据库。手机里的路径 `/storage/emulated/0/...` 不能直接作为 Mac 路径使用。

## Mac 操作

| 操作 | 快捷键 / 行为 |
| --- | --- |
| 在线 / 本地库 / 搜索 / 我的 | `⌘1` / `⌘2` / `⌘3` / `⌘4` |
| 播放 / 暂停 | `⌘P` |
| 上一曲 / 下一曲 | `⌘←` / `⌘→` |
| 返回 | `⌘[` |
| 设置 | `⌘,` |
| 退出 | `⌘Q` |
| 关闭主窗口 | 音频继续；点击 Dock 图标重新打开 |
| 悬浮歌词 | 在播放器开启；可拖动；再次点击开关关闭 |

窗口默认 1180×780，最小 760×560。Mac 使用侧边导航，并沿用现有详情、歌词、队列、搜索和设置界面。浅色、深色与字体缩放继续使用原有偏好设置。

Mac 音视频使用随应用打包的 libmpv；运行不需要另外安装 ffmpeg、Flutter 或 CocoaPods。增益支持原有 −12～+12dB 范围。系统媒体控制使用 audio_service。原 Android 播放后端和悬浮窗实现按平台保留。

## 从源码构建

本机验证环境：Apple Silicon arm64、macOS 27.2.1、Xcode 27.2、Flutter 3.44.7 / Dart 3.12.2。工程最低部署版本设置为 macOS 12；其他系统和 Intel Mac 未进行实机验收。

```bash
cd kiko_local
bash tool/build-macos.sh
open dist/RLPlayer.app
```

Flutter 默认为 `~/development/flutter`，可设置 `RLPLAYER_FLUTTER_ROOT` 覆盖。脚本需要网络以解析尚未缓存的依赖。项目锁定 Dart 依赖；libmpv 框架由插件 Makefile 下载并校验 SHA-256。

如果没有 CocoaPods，构建脚本会调用 `python3 tool/setup-macos.py`，将校验过的固定版本 gems 安装到项目 `.build-tools/`，兼容系统 Ruby 2.6，无需修改系统 Ruby、全局 shell 或申请 Apple 开发者账号。环境脚本为 bash 语法，直接用 `bash tool/build-macos.sh` 即可。

本机包使用 ad-hoc 签名（Sign to Run Locally），不含 Developer ID、公证或 App Store 发布配置。它是本机可运行交付；公开分发需另做正式签名与发布配置。

## 验证

```bash
bash -c 'source tool/macos-env.sh; flutter test --no-pub'
python3 tool/macos-fixtures.py --ffmpeg /path/to/ffmpeg
bash -c 'source tool/macos-env.sh; flutter test integration_test/macos_migration_test.dart -d macos --no-pub --dart-define=RLPLAYER_EVIDENCE=/tmp/rlplayer-macos-evidence'
```

合成测试素材由 `macos-fixtures.py` 生成，包含音频正弦波和蓝色视频；测试播放音量为零。测试用独立临时数据库，并在完整 UI 测试后移除临时作品、恢复被修改的偏好。

本机集成测试涵盖 M4A/FLAC/OGG/OPUS/WAV/MP3/WMA、MP4/MKV/WebM、带请求头的 HTTP 流播、播放进度/seek/倍速/增益/会话快照、原生 SQLite、本地扫描与同名歌词、ZIP 导入和重导、钥匙串、悬浮歌词、完整生产 UI 与快捷键。实测结果、截图与已知限制见 [迁移交付与验收](../docs/2026-11-24-macOS本机迁移/交付与验收.md)。

真实账号的登录、收藏、云端歌单写入需要用户账号；本轮验证凭据存储和协议回归，未代用户操作真实账号。HTTP/HTTPS 手动系统代理已接入 Dart 请求及音频后端；本机验收时系统代理关闭，PAC、SOCKS、代理运行中切换和网络磁盘断连后的长时间恢复未做实测。
