<div align="center">

<img src="docs/assets/logo.svg" width="112" height="112" alt="RLPlayer logo">

# RLPlayer

**开源的原生 Android / macOS 同人音声与 ASMR 管理播放器 —— 本地优先，也能连上你自己的 Kikoeru 兼容站点**

**简体中文** · [English](README.en.md)

[![最新版本](https://img.shields.io/github/v/release/randomartlab/RLPlayer?style=flat-square&label=release&color=2f81f7)](https://github.com/randomartlab/RLPlayer/releases)
[![Android](https://img.shields.io/badge/Android-8.0%2B%20arm64-3ddc84?style=flat-square&logo=android&logoColor=white)](#平台与兼容矩阵)
[![macOS](https://img.shields.io/badge/macOS-Apple%20Silicon-000000?style=flat-square&logo=apple&logoColor=white)](#平台与兼容矩阵)
[![Flutter](https://img.shields.io/badge/Flutter-3.44.x-02569b?style=flat-square&logo=flutter&logoColor=white)](#从源码构建)

[下载最新版](#快速下载与安装) · [特性总览](#特性总览) · [版本速览](#版本速览) · [构建与测试](#从源码构建) · [目录结构](#目录结构) · [路线图](#路线图)

<img src="docs/assets/screenshots/desktop-wide.png" width="900" alt="RLPlayer macOS 桌面端：宽屏分栏，左侧本地库作品列表，右侧作品详情、图片舞台与播放控制">

</div>

RLPlayer 是一个用 Flutter 写的同人音声 / ASMR 作品管理与播放器：Android 上它管你的本地音频库、歌词字幕、在线站点和下载；macOS 上它是同一套业务代码的原生桌面客户端。它的设计出发点是「**本地优先、账号可选**」——不登录也能把本地硬盘 / SD 卡里的音声整理成有封面、有 CV、有标签、能筛选能搜索的库；登录后可以把收藏、五态进度、评分、歌单和 Kikoeru 兼容站点打通。

> [!IMPORTANT]
> **内容与协议边界**
> - 本仓库**不包含、不托管、不分发任何音声作品、字幕或封面资源**；在线内容来自你自行配置并有权访问的 Kikoeru 兼容服务器。
> - 仓库截图使用 QA 夹具数据（占位封面 / 占位标题），不含真实作品内容。
> - 仓库与 kikoeru 系列作者、asmr.one、DLsite 等第三方均无隶属关系；协议名与站点名仅用于说明兼容性。
> - 同人音声内容可能涉及 R18；请自行确认所在地法律与年龄要求。

---

## 平台与兼容矩阵

| 端 | 架构与系统要求 | 播放与界面 | 说明 |
| --- | --- | --- | --- |
| **Android（主端）** | Android 8.0+（API 26+），`arm64-v8a` 单架构 | just_audio（ExoPlayer / Media3 1.6.1）+ audio_service 后台播放；经典 / 玻璃两套底部导航；画面舞台随 PCM 律动 | 当前版本记录为 v1.18.0+4056；Release 提供签名 APK 与 SHA-256 |
| **macOS 桌面端** | Apple Silicon（`arm64`），macOS 带 libmpv 解码 | 共用全部业务代码；侧边导航、宽屏分栏、原生悬浮歌词、Apple 钥匙串、媒体快捷键、关闭窗口继续播放 | 已打包记录为 v1.11.9+2044（`tool/build-macos.sh` 构建）；之后的新功能（画面舞台、PCM 律动等）只验证了 Android |

---

## 快速下载与安装

### Android

前往 **[GitHub Releases 最新版](https://github.com/randomartlab/RLPlayer/releases/latest)** 下载当前版本：

- `RLPlayer-v1.18.0-arm64-release.apk`（包名 `dev.rlplayer.app`，签名 V2）
- `RLPlayer-v1.18.0-arm64-release.apk.sha256`

```bash
# 校验（在下载目录执行）
shasum -a 256 RLPlayer-v1.18.0-arm64-release.apk
# 对比 .sha256 文件内容，应一致
adb install -r RLPlayer-v1.18.0-arm64-release.apk
```

- 覆盖安装兼容上一版本（同签名）；首次安装 Android 会要求「所有文件访问权限」，这是为了扫描你选择的音频根目录。
- **v1.14.3 起应用不再申请麦克风 / `RECORD_AUDIO` 权限**：封面律动改用播放器解码链路的只读 PCM 三通，不再使用系统 Visualizer。
- 更早版本（v1.12.0 – v1.14.4 的 APK、v1.11.7 / v1.11.9 的 macOS 压缩包）放在 GitHub Releases 的归档版本里，详见 [Releases](https://github.com/randomartlab/RLPlayer/releases)。

### macOS

磁盘上已有的打包记录为 `dist/RLPlayer-v1.11.9-macos-arm64.zip`（未推到 Releases），或直接源码构建：

```bash
bash tool/build-macos.sh
open dist/RLPlayer.app
```

macOS 版是独立安装：需重新选择本机音频目录、导入字幕并登录账号；不会自动读取 Android 的数据库。数据默认位置：下载 `~/Downloads/RLPlayer/`，字幕库 `~/Music/RLPlayer/Subtitles/`，应用数据 `~/Library/Application Support/dev.rlplayer.macos/`，凭据进登录钥匙串。详见 [MACOS.md](MACOS.md)。

---

## 版本速览

| 版本 | 构建 | 主题 | 主要变化 |
| --- | --- | --- | --- |
| **v1.18.0** | 4056 | TTS 补全 | ZipVoice HTTP 兜底后端（参考音 + 逐字参考文本 + 语种）；参考音高级处理：谱减降噪、首尾静音裁剪（默认关闭、保留中间停顿）与试听文件生成；ZipVoice 语种选择；设置页按后端能力位条件渲染；Pokka Mini 端侧仍缺推理引擎与模型资产，保持说明态 |
| **v1.17.0** | 4055 | 均衡器与本地洞察 | 十段均衡器 + 4 出厂预设 + 30 自定义预设（Android）；声音书签（打点/备注/跳转）；本地收听统计与一周×24 小时热力图；屏蔽名单（作品/作者）；在线播放会话按主机区分；macOS 包随版发布 |
| **v1.16.0** | 4054 | 中文配音 TTS 与小件 | 中文配音（VoiceBag 本机 HTTP 后端、原声压低滑杆 0–100%、播放页配音开关 + 逐句朗读译文/原文、失败即还原）；A–B 循环、续播询问、锁屏伪装自定义作者/专辑、封面缓存上限与保留期、`.rlplayer` 单机备份导出导入 |
| **v1.15.0** | 4053 | 播放页手势 | 画面槽位（封面 / 插画）支持双指捏合 1–4 倍放大 + 放大后单指拖动看局部；放大时屏蔽外层「封面↔歌词」翻页；切页 / 换作品 / 点当前圆点回归原大；律动、调色、光晕叠加不丢 |
| **v1.14.4** | 4052 | 律动修复 | 切到插画后触发律动会被弹回封面：包络层改为恒定结构（Transform + ColorFiltered 永远存在），PageView 不再被重建 |
| **v1.14.3** | 4051 | 封面律动（PCM） | 播放引擎解码后的真实 PCM 三通；彻底退役 Visualizer 与录音权限；9 种动效基元、9 个内置预设、灵敏度与强度可调；静音 / 纯音 / 垫音不误触发 |
| **v1.14.2** | — | 封面律动初版 | 接通系统 Visualizer 的原型：只要出帧就轻颤，不是节奏驱动；随后被 v1.14.3 的 PCM 方案整体取代 |
| **v1.14.0** | 4048 | 画面舞台 | 播放页「画面模式 + 歌词页」双页签；封面置顶 + 插画多页横滑 + 圆点跳转；底部叠加当前一句歌词；本机文件变更保护 |
| **v1.13.1** | 4047 | 本地库与主题 | 本地库文件变更检测（目录监听 + 周期哈希复核）；播放列表新建 / 添加 / 删除；Telegram 风格主题配色；跨文件夹 / 跨版本歌词匹配归一化；字幕调轴按音轨保存、无 RJ 作品手动关联字幕 |
| **v1.13.0** | 4046 | 视觉与导航 | 统一主题、经典 / 玻璃导航、全屏与迷你播放控制；宽屏分栏保留选中详情与列表位置；在线资料失败时已加载音轨仍可播放 |
| **v1.12.0** | 4045 | 本地库 | 统一筛选与 9 种排序；扫描兼容修复；本地中文标题优先 |
| **v1.11.x** | 4035–4043 | 稳定性 | 字幕导入失败修复与快进（v1.11.4）、导入提速与后台续导（v1.11.3）、文件树 / 歌词匹配（v1.11.2）、封面标签（v1.11.1）、隐私与搜索（v1.11.0）、多源切换（v1.11.9） |
| **v1.8.0 – v1.10.0** | 4025–4034 | 打底 | 本地库 / 在线 / 搜索 / 我的 四 Tab 导航、多 ZIP 字幕导入、账号歌单与整部下载入库、手机适配与代理流播 |

完整历史见 [CHANGELOG.md](CHANGELOG.md)。

---

## 特性总览

### 在线站点与账号（Kikoeru 兼容协议）

- 支持 **Kikoeru 系服务器 / asmr.one** 等兼容站点登录：我的 → 设置 → 服务器与账号；可添加备用源、整行点击切换与测速。
- **账号与作品源解耦**：登录连接选中站点，账号操作使用对应登录会话；Bearer Token 按站点隔离不跨域；可关闭「网络作品跟随切换源」把作品源固定在当前站点。
- 备用源**仅兼容 Kikoeru API**（自建 kikoeru-express 等）；asmr.one 官方前台域名自动转 API 地址；不接受带路径 / 参数的地址。
- **作品标记五态与账号同步**：想听 / 在听 / 听过 / 回味 / 搁置 + 评分 + 评语（`PUT /api/review`）。
- **账号播放列表**：浏览 / 新建 / 加入作品 / 编辑 / 可见范围 / 移除 / 播放全部，兼容 `/api/playlist/get-playlists` 与官方 `/api/playlists` 两种实现。
- **收藏 = 账号标记瀑布**，按五态筛选；喜欢（♥）是本机独立双轨，互不覆盖。
- 作品内页评论区（asmr.one → DLsite 评论兜底，可单条翻译）、相关推荐（同社团，5 分钟会话缓存）。

### 本地库

- 按扫描根目录入库，自动识别 **RJ / BJ / VJ 作品号**，读取 `metadata.json`（标题 / 社团 / CV / 标签）。
- **来源文件夹标签**：作品自动归属扫描根目录，本地库可按「全部 / 已识别 / 未识别 × 来源文件夹 × ♥ 喜欢」组合筛选。
- **9 种排序**：标题、添加时间、作品号、发行日期、时长、音轨数、评分、销量、评价量。
- 扫描后**自动后台补全网络元数据**（asmr.one → DLsite 兜底）；手动补录 RJ（纯数字自动补前缀）、未识别批量补录、增量扫描；不可读子目录与被跳过的音频 / 封面不拖垮整次扫描；重叠根按 rootPath 去重。
- **文件变更保护**：目录事件 + 周期哈希复核（`file_change_guard`）；每根一个递归 watcher（300 ms 防抖 + 写入稳定判定）；播放页开着时新落盘的插画会在秒级被清点并热更新，不打断播放。
- 本地中文标题优先：本地标题为空或只有编号时才用联网标题兜底，联网标题仅作参考。

### 字幕与歌词

- 字幕导入支持：**多选 ZIP、一包多作品、递归嵌套作品 ZIP**；格式覆盖 LRC / VTT / SRT / ASS / SSA / SBV / TTML，以及带时间轴的 TXT；GBK / Shift-JIS 自动转码。
- 大文件安全：分块解压后台 isolate、CRC / 长度 / 内容 hash 校验、不整包读入内存；资源预算 2 GiB 输入 / 25 万条目 / 嵌套 8 层 / 单字幕 8 MiB / 累计解压 4 GiB / 低于 512 MiB 可用空间暂停。
- 导入任务持久化、可检查点恢复、切后台安全暂停；重建采用候选代 + 短事务切换，失败保留旧索引。
- 匹配规则本地 / 在线 / 字幕库共用：双扩展名、全角符号、语言后缀；v1.13.1 起跨文件夹、跨版本（通常版 / 本編 / Disc / 语言目录）归一化；纯音效文件不配字幕；编号偏移给出建议但不自动配。
- 详情页按版本显示字幕覆盖（如 `01_WAV 6/6`）与未匹配原因；无 RJ 作品可手动关联字幕。
- **字幕调轴**按「音轨 × 字幕」保存 offset（内嵌字幕 / 外挂字幕都支持）；播放器可手动重新匹配，不必重建字幕库。
- 播放页：整页滚动歌词（当前句高亮、换曲后恢复跟随、长歌词按可见区域测量布局）、画面模式底部叠加当前一句、双语 / 翻译切换。

### 播放器

- just_audio（Android ExoPlayer / Media3，macOS media_kit + libmpv）；audio_service 后台播放、媒体按键、断点续播、历史。
- 全局**迷你播放条**（封面、曲目、作品信息、独立播放 / 暂停 / 下一曲、进度指示）；手机端可收起成单行。
- 全屏播放页：封面 / 歌词双页签；**画面舞台** 4:3 圆角槽位，封面置顶 + 插画多页横滑 + 页码圆点；底部半透明渐变条叠加当前一句歌词（无当前句留空，不显示占位）；竖屏封面模式画面按屏宽放大（占屏宽约 93%）；长按进入沉浸全屏。
- **歌词驱动的轻颤**：当前句切换触发一次阻尼轻颤（纯音乐 / 间奏 / 暂停静止）。
- **PCM 封面律动（Android，v1.14.3+）**：在 just_audio Android 分叉的 ExoPlayer 音频链路上接只读 PCM 三通（`ForwardingAudioSink.duplicate()`，不改动下游 buffer）；本地 / 网络流 / 缓存流统一覆盖，不二次解码。
  - 判定：有基础音量 + 检测到新起音才触发；安静、轻伴奏、持续垫音不误触发；不同频段（kick / snare / hat）驱动不同动效。
  - **9 种基元**：心跳、呼吸、音箱、律动摇摆、霓虹、涟漪、频谱共振、立体卡片、全景；**9 个预设** = 基元权重表；设置里可选预设、调灵敏度与强度。
  - 隐私：PCM 只在内存环形缓冲用于特征计算，不落盘、不上行、不写日志原文；无麦克风权限；仅「开关开 + 正在播放 + 舞台可见」时运行。
  - 降级：检测到 offload 无 PCM 时提示并退回歌词轻颤。
- **画面槽位双指缩放（v1.15.0）**：1.0–4.0 倍，以槽位中心为基准偏心捏合；放大后单指平移、屏蔽外层翻页；点击当前页圆点 / 切页 / 换作品复位；律动弹跳、调色、光晕与缩放相乘叠加。

### 搜索

- 本地与**全网**双模式；条件常显，多条件 AND / OR 可切换，长按条件切换「排除」。
- 支持 关键词 / RJ 号 / 标签 / 社团 / 声优 条件；本地 + 全站实时补全。
- **CV 合作检索**：输入 `声优A×声优B` 自动拆条件并切 AND，顶部显示「CV 合作检索」。
- 全网组合真分页（每源游标 + 内存过滤，不受「只拉前 40」限制）、高级筛选（评分 ≥ / 全年龄 / R18 / 销量）、实时推荐。
- 双栏大封面 / 列表两种布局，条件随内容滚动，旋转保留搜索状态。

### 文件树与预览

- 音频行点播；歌词 / 字幕 / 图片 / 视频保留扩展名；歌词字幕预览（可翻译）、图片全屏浏览、视频预览播放（本地 / 在线 URL）。
- 字幕与音频按文件名自动匹配；在线优先用本地已有字幕；文件名批量翻译（译文 / 原文切换）。
- 文件树深度优先展开（子项紧跟父目录），主目录定位、译名、长按菜单；保活 + 稳定标识抵抗上方资料异步增减，嵌套展开状态保留。

### 下载与存储

- Android 原生 OkHttp 连接池、256 MiB 分段流播缓存、系统代理；**校验式 Range 续传**、有限重试、整部完成后入库。
- 整部下载保留文件树、同名音轨、字幕与封面；队列持久化；全部文件校验完成后定向入库，不覆盖其他本地作品。
- 在线播放优先读取已下载音频；已导入字幕仍自动匹配；在线 / 本地共享作品号、服务端 ID 与原相对路径。
- **下载即入库**：下载后自动获得本地来源标签；存储统计与缓存清理入口在「我的 → 设置」。

### 「我的」与个性化

- 入口：状态（本机五态）/ 收藏（账号标记瀑布）/ 喜欢（本机双轨）/ 本地库 / 历史 / 播放列表（本地 + 账号）/ 字幕库 / 下载管理（进行中 / 已完成 / 全部）。
- 原「我的」九个入口收进三组（收听 / 作品 / 管理）+「全部入口」，可自定义 Tab 显示 / 隐藏。
- **外观**：浅色 / 深色 / 跟随系统；动态取色（Material You）；Telegram 风格主题配色（可自选强调色并派生整套色板）；界面字体 0.7–1.4、歌词字体 0.7–2.0；底部导航「经典 / 玻璃」两套样式。
- **隐私**：浏览 / 本地 / 在线 / 详情 / 播放器同步模糊封面；播放标题可隐藏；防社死通知封面修复；重启恢复偏好。
- **设置**：网络元数据开关、仅 Wi-Fi、DLsite 代理自检、音频增益（−12 ~ +12 dB，Android 原生 LoudnessEnhancer 增益链）、刷新全部元数据、清空历史、扫描根目录管理、存储统计。

### 异常诊断

- 有界异常提示、完整诊断一键复制、上次异常保留；不把「未收录 / 需权限 / 解析错误」算成镜像连接失败；真实超时 / 连接错误 / 5xx 才触发故障切换。

---

## 从源码构建

环境（本机已验证）：Flutter 3.44.x、JDK 21、Android SDK（API 36）、macOS 构建需 Xcode + CocoaPods。

```bash
# 恢复本机工具链路径（不改全局 shell）
source tool/dev-env.sh

# 依赖
flutter pub get

# Android（arm64 release）
cd android
./gradlew :app:assembleRelease -Ptarget-platform=android-arm64
# 产物：build/app/outputs/flutter-apk/app-release.apk

# macOS（Apple Silicon）
bash tool/build-macos.sh   # 产物 dist/RLPlayer.app
```

- pub.dev 网络不稳时可切镜像：`export PUB_HOSTED_URL=https://pub.flutter-io.cn`、`export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`。
- `third_party/just_audio` 是带 **RLPlayer 分支**的本地依赖（`RLPLAYER_CHANGES.md`：Android PCM Tee、macOS media_kit 适配），由 `pubspec.yaml` 的 `path:` 直接引用，不要替换成 pub 版。
- 测试：

```bash
flutter test --no-pub
```

最近一次全量记录（v1.18.0，2026-12-29）：**770 通过 / 6 跳过 / 0 失败**；`dart analyze lib test` 0 error、0 warning。

---

## 目录结构

```
kiko_local/
├─ lib/
│  ├─ main.dart
│  └─ src/
│     ├─ models/        数据模型（作品、音轨、歌词、搜索条件、律动特征…）
│     ├─ providers/     状态（音频、本地库、字幕库、歌单、主题、下载、设置…）
│     ├─ screens/       页面（在线 / 本地库 / 搜索 / 我的 / 详情 / 播放 / 设置…）
│     ├─ services/      播放内核、数据库、字幕 / 歌词匹配、扫描、律动分析、下载…
│     ├─ widgets/       组件（含 player/ 画面舞台、缩放、歌词编辑）
│     └─ utils/         常量、主题、辅助函数
├─ android/              Android 工程（MainActivity.kt、SubtitleImportService.kt）
├─ macos/                macOS 工程（Runner / Podfile / 构建配置）
├─ third_party/just_audio  带 RLPlayer PCM Tee 的播放插件分支
├─ assets/demo/          演示音轨与歌词
├─ test/                 单元 / 组件测试（699 项）
├─ integration_test/     设备集成测试（真实引擎、手势、迁移）
├─ plans/                迭代计划 001–018 与验收证据
├─ tool/                 构建 / 环境 / 签名 / 模拟器脚本
├─ docs/                 设计文档、截图与 logo 资产
├─ README.md / README.en.md / CHANGELOG.md / DEVELOPMENT.md / MACOS.md
```

> 工作空间里位于仓库之外的同级目录：`docs/`（外部设计文档与历史报告）、`kikoflu-analysis/`（竞品参考源码克隆）、`test-evidence/`（真机 / 模拟器验收原始截图与录屏）、`releases/`（各版本 APK 归档）。它们不进入 Git 仓库。

---

## 路线图

| 优先级 | 方向 | 状态 |
| --- | --- | --- |
| P0 | TTS 中文配音 v1：本机 HTTP 后端（VoiceBag）+ 原声压低 ducking + 播放页配音开关与文本源 | 调研完成，计划中（见 `docs/` 竞品 TTS 分析与功能计划） |
| P1 | 竞品特色功能补齐：Neiro 式体验项（PCM 频谱可视化、睡眠定时、音效均衡等，详见调研文档） | 调研中 |
| P2 | 端侧 Pokka Mini 本地配音 spike | 待评估 |
| P3 | macOS 接入 PCM 律动（AVFoundation / libmpv 原生回调）；iOS 端 | 未排期 |

---

## 贡献与反馈

- Bug / 建议：提 [Issue](https://github.com/randomartlab/RLPlayer/issues)，附版本号（设置里可见）、设备型号、Android 版本、复现步骤；能带日志 / 截图更好。
- 提交代码：从 `main` 切 `feature/*` 分支；改业务代码前先看 `plans/` 与 `docs/` 里同模块的历史决定；保持 `flutter test --no-pub` 通过。
- 提交信息用 Conventional Commits（`feat:` / `fix:` / `release:` 等），版本号改动同时改 `pubspec.yaml` 与 `lib/src/utils/app_constants.dart`（测试会钉住两者一致）。

## 致谢

- [kikoeru](https://github.com/kikoeru-project) 系列：协议与数据模型的设计来源。
- [kikoflu](https://github.com/kikoeru-project/kikoflu)：客户端交互与视觉参考。
- [just_audio](https://github.com/ryanheise/just_audio) / [media_kit](https://github.com/media-kit/media-kit)：播放内核。
- [Neiro](https://github.com/NeiroProjectX/Neiro)：ASMR 播放器竞品参考（功能调研）。
