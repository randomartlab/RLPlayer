# 016 歌词性能 profile runner（证据留档 · 归档快照，非开箱可跑工程）

日期：2026-12-20。来源：私有暂存区 `/tmp/rlplayer-qa.P9qVSP4n`（016 测量完成后留档）。
**定位**：归档快照（archived）——Dart 源以 `.dart.txt` 存放（避免 `tool/analyze.sh` 把嵌套 Dart 计入项目分析）；复现需要下列前置条件，**不宣称开箱即跑**。

## 组成
- `stage.sh` — 暂存脚本：要求**显式私有工作目录**（脚本所在目录）与**唯一生成的 org 文件**（缺省报错退出）；candidate 从**当前 checkout** 复制活动 Dart，baseline 从**本目录 `baseline-app/` 的 5 个 `.dart.txt` 冻结快照**恢复（不从 checkout 复制 baseline）；两 slot 都以 `fixture/lib/main.dart.txt` 作为 `lib/main.dart`；仓库 lock 仅作离线 seed，构建前必须 `verify-pins.sh`。所有复制均为**从 checkout/归档读出 → 写入暂存区**，不把 build/cache 写回 checkout。`.dart.txt` 在暂存时重命名回 `.dart`。
- `baseline-app/` — 冻结 baseline 快照的最小源集（**5 个 `.dart.txt`**）：`lib/src/models/lyric.dart.txt`、`lib/src/providers/{player_lyric_settings,ui_settings_provider}.dart.txt`、`lib/src/utils/ui_tokens.dart.txt` 与 **`lib/src/widgets/player/lyric_view.dart.txt`（655 行 whole-layout 冻结版，即 012 优化前基线；与当前优化版差异 528 行，已核对非本仓库优化副本）**，另含 `pubspec.yaml`（provider/shared_preferences pin）。macOS 原生脚手架与 `.iml`/重复 README 已移除；测试过的 ARM64 配置单独保留在 `AppleSilicon.xcconfig`（内容仅 `EXCLUDED_ARCHS=x86_64`、`ARCHS=arm64`、`MACOSX_DEPLOYMENT_TARGET=12.0`，无敏感信息）。
- `fixture/lib/main.dart.txt` — 无 I/O 夹具：dart-define `LYRIC_LINES/LYRIC_SEED/LYRIC_SEEK_MS`，合成歌词+译文，输出 `LYRIC_FIXTURE` JSON 事件（mount / seek：buildP95、rasterP95、RSS、expected-vs-actual index）。
- `run-profile.sh` — 校验 bundle 身份（org.slot.lyricProfile）后以 `LYRIC_AUTO=1` 启动 macOS **Profile** 产物（`alarm 35s` 上限），从 stdout 提取 mount+seek 两条事件 → `results/<slot>-<lines>-<round>.jsonl/.log`。
- `verify-pins.sh` — 双 lock 求解结果比对（version/source/sha256；差异如实报告，不认证相等）。
- `AppleSilicon.xcconfig` — 实测过的 macOS ARM64 构建配置（非敏感）。

## 环境要求
- macOS + Flutter 3.44.7（Dart 3.12.2）+ Xcode CocoaPods（macOS Profile 构建，`flutter build macos --profile`）。
- 离线 `flutter pub get --offline`（依赖来自 pub cache）；与仓库 lock 的剪枝差异由 verify-pins.sh 如实报告，不认证相等。
- 隐私：org 唯一串在私有暂存区生成，不入库；无 key.properties/JKS/用户数据。

## 相对复现命令（满足前置后）
```bash
cd <私有工作目录（本归档副本；先生成 Dart 合法的反向域 org（run 前缀 + 去连字符 UUID）：ORG="dev.rlplayerqa.run$(uuidgen | tr -d '-')"; printf '%s\n' "$ORG" > org）>
bash stage.sh /abs/path/to/kiko_local candidate        # 候选：从 checkout 复制活动 Dart
bash stage.sh /abs/path/to/kiko_local baseline         # 基线：从归档 5 个 .dart.txt 冻结快照恢复
cd baseline && flutter pub get --offline && flutter build macos --profile
cd ../candidate && flutter pub get --offline && flutter build macos --profile
cd .. && bash run-profile.sh baseline 100 r1           # 每 run 产出 2 条 JSONL 事件（mount/seek）
bash run-profile.sh candidate 100 r1
bash verify-pins.sh source-pins.lock pubspec.lock      # 构建前必须执行
```
- 运行时环境变量：`LYRIC_LINES`（100/1000/5000，由 run-profile 第 2 参传入）、`LYRIC_SEED`（默认 16）、`LYRIC_SEEK_MS`（默认 50）、`LYRIC_TIMEOUT`（默认 35s）。
- 原始测量结果已存于本目录上层：`lyric-016-baseline.json`、`lyric-016-candidate.json`、`lyric-016-runs.jsonl`（36 条 verbatim 记录）+ `lyric-016-runs-index.json`。

## 已观察限制（归档脚本，validation-only 记录）
- flutter create 生成的 bundle id 后缀为 `.lyric_profile`（下划线），而 `run-profile.sh` 的身份校验期望 `.lyricProfile`——归档脚本在此会拒绝启动（pre-existing 行为，非本次修正范围；复现时以 run-profile 校验为准或将其后缀期望与本机 create 输出对齐）。

## 明确边界
- 归档快照 ≠ 开箱可跑：需 macOS/Xcode、私有工作目录与 org、以及当前 checkout 提供候选侧源文件。
- 本目录不参与 `tool/analyze.sh`（Dart 快照以 `.dart.txt` 存放）。
- 未记录 APK 文件摘要（先前原始核对未读取 shasum；仅证书摘要与 aapt/unzip 结果，见 release-review.md）。
