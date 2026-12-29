# 018 · 源码回归与歌词性能

## A–C：先复现，再修正

- **A/B**：`online_tree_browse_test.dart`、`online_playback_test.dart` 新增回归在实现前 6 项通过、11 项失败。失败覆盖资料加载失败时的播放入口、失效选中项、旧请求推页和误选本地非音频。刷新失败保留旧内容及重试恢复在基线已通过。修复后连同 `work_detail_lifecycle_test.dart` 共 21 项通过。
- **C**：同一控制器换曲、未发 seek 的播放页回归在基线不能自动定位；200% 字号高视口的 1、48、100 行首行不能居中，101 行已通过。用曲目身份恢复跟随并作废旧定位，短列表与长列表统一使用半视口留白。同曲翻译、调轴、改字号时保持手动暂停；两端及快速反向 seek 均验证。跟随、沉浸与播放按钮合计 27 项通过，窗口测量改动后连歌词样式和翻译共 53 项通过。

项目根定向命令：

```bash
source tool/dev-env.sh
flutter test --no-pub --reporter expanded test/online_tree_browse_test.dart test/online_playback_test.dart test/work_detail_lifecycle_test.dart
flutter test --no-pub --reporter expanded test/lyric_follow_test.dart test/audio_immersive_test.dart test/lyric_style_test.dart test/lyric_translation_test.dart test/playback_action_icon_test.dart
```

## D：完整应用 Android profile，同一 AVD 对照

API 36 ARM64、60Hz、竖屏 411.43×914.29dp / 横屏 914.29×411.43dp。用隔离安装身份启动生产 `main()`、播放器及真实字幕加载链路，测试入口只准备内置音频、合成 LRC、译文与动作计时。每档 100 / 1000 / 5000 行各做改前、改后三轮，冷进程启动，恢复相同字号；这里的改前是已包含 C、仍同步测全文的实现，不是 1.12.0 正式 APK。两侧保留同一相邻页预布局，所有轮次在封面首开时已挂载歌词页，所以不关闭无障碍隐式翻页；改为只精确测可见和缓存区/目标邻近行，未测行以估计值定位。没有后台全文任务或旧代次回写。

下表为三轮中位数。「最长 UI 帧」是阶段内 `FrameTiming.buildDuration` 最大值的中位数，非全部阻塞时长。「动作至帧末」是触发到 `endOfFrame` 的代理值，不是触屏到可交互延迟；字号与快速跳转项包含主动输入间隔，旋转含等待原生尺寸变化。各阶段 UI/raster p95、RSS、定位、帧样本数详见 [18 轮原始数据](018-lyric-profile.jsonl)。

| 行数 | 封面首开：动作至帧末 ms | 首次进歌词：动作至帧末 ms | 切回译文：最长 UI 帧 ms | 字号连调：最长 UI 帧 ms | 旋转：最长 UI 帧 ms |
|---:|---:|---:|---:|---:|---:|
| 100 | 57.95 → 46.82 | 16.06 → 36.68 | 12.66 → 14.40 | 23.34 → 25.09 | 32.67 → 41.73 |
| 1000 | 138.88 → 26.45 | 8.44 → 14.42 | 108.34 → 3.63 | 136.72 → 7.59 | 195.86 → 27.21 |
| 5000 | 720.16 → 23.65 | 11.05 → 15.73 | 554.79 → 3.03 | 584.14 → 9.63 | 615.71 → 31.77 |

| 行数 | 快速 seek UI p95 ms | 快速 seek raster p95 ms | 快速 seek 后整进程 RSS MiB |
|---:|---:|---:|---:|
| 100 | 13.54 → 14.90 | 25.81 → 28.33 | 346.47 → 343.98 |
| 1000 | 2.55 → 4.74 | 21.18 → 29.16 | 336.05 → 335.07 |
| 5000 | 5.76 → 4.62 | 26.89 → 32.06 | 338.35 → 341.52 |

5000 行封面首开的最长 UI 帧 706.17 → 10.82ms；所有轮次最终跳到目标下标，歌词行中心误差在 0.001dp 内。初次进入歌词页的独立指标没有下降；整进程 RSS 大体持平，不宣称低于 016。长列表快跳不遍历中间窗口，仍使用懒构建；未测行令滚动范围是估计值，少数超长单行和旋转仍可能掉帧。模拟器的快速 seek raster p95 超过 16.67ms，且没有 Android 真机对照，因此不能判为 D 的发布性能验收通过。

当时在私有暂存副本中用 `flutter pub get --offline` 解析依赖，锁文件与工作区一致。两侧使用同一探针和测试应用身份；替换暂存副本的 `lyric_view.dart` 后分别运行以下构建与采样命令（`$stage` 是当时的暂存目录，不是仓库内的执行入口）：

```bash
source tool/dev-env.sh
flutter build apk --profile --target-platform android-arm64 --target lib/review018_probe.dart --no-pub
# 核验 dev.rlplayer.qa.review018 后，仅在已确认的专用 AVD 安装 profile 构建。
bash "$stage/run-profile.sh" base 100 1000 5000    # 改前
bash "$stage/run-profile.sh" window 100 1000 5000  # 改后重新构建、安装后
```

每轮 `adb shell am force-stop` 后写入行数，再 `adb shell am start -W`，拉取该进程的 JSON 并校验行数、进程号和目标下标。合成 LRC 每 700ms 一行；字样按行号和长度循环生成，配内置 40 秒音频及合成译文。字号序列为 1.1、1.2、1.4、1.2、1.35，间隔 45ms；快速跳转按末行、首行、`Random(16)` 十个目标执行，间隔 50ms。原始 JSONL 已去除进程号及绝对计时时钟；暂存探针和测试包不入仓库。两侧均为完整应用和合成素材；实际音频播放手势另见[设备记录](018-device.md)，定时跳转由探针调用歌词定位而非逐次驱动音频解码器。

## E：冻结后单一清单复验

[历史记录](final-verification.md)的 29 项是准备范围，留存命令只列 23 项。保留历史 +140/+3 与 181 info，不用本轮结果替原日志补证。新清单区分 23 项、原准备遗漏的 6 项和 4 项新增范围（含 `visual_design_test.dart` 与本轮新 `online_playback_test.dart`）；新增于现有文件内的回归也随该文件执行。

从项目根运行 `bash tool/review_followup.sh`；`--plan` 只打印并验证清单。脚本串行调度 Flutter，测试进程 `--concurrency=1`，静态门执行 `bash tool/analyze.sh --no-fatal-infos --no-pub`。实际命令、文件级计数、退出码和源码冻结指纹见 [018-regression.json](018-regression.json)；Flutter 3.44.7 / Dart 3.12.2，冻结输入前后相同（HEAD `098b797` + 工作区快照）。

| 范围 | 结果 | 退出码 |
|---|---|---:|
| 33 文件跨页集（主题测试 6 项包括在内） | 240 通过、0 失败、0 跳过 | 0 |
| 另 1 文件，仅 3 个定向字幕用例 | 逐项各 1 通过 | 0 / 0 / 0 |
| 静态分析 | 0 error、0 warning、179 info | 0 |

[逐项诊断差异](018-analyzer-diff.json)按类别、路径、规则和消息指纹匹配：177 条原位、2 条移位、2 条删除、0 新增。不是全量测试，也没有把定向字幕结果算入主批。
