# 016 · 长歌词按测量结果优化

P2 · X01 · MEDIUM · 性能 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：012。

## 问题与依据

lib/src/widgets/player/lyric_view.dart:302：`return SingleChildScrollView(`

Column 全量挂载保障离屏定位，直接换 ListView.builder 会丢失目标行上下文。

## 目标与开发步骤

1. 同机 profile 对比 100、1000、5000 行双语样本，记录首次布局、内存、切行构建数、连续 seek 的 UI/raster p95。先缩小 provider 监听范围，避免按进度重建静态行。
2. 若稳态 p95 仍超过刷新周期，采用按宽度、缩放、译文、样式失效的行高索引，前缀和定位离屏目标，挂载后按实测偏差校正，再启用惰性列表。定位沿用 300ms Curves.easeOut，减少动态直接跳。达标则保留 Column 并记录测量，避免新增索引成本。

## 边界

以 :271 的屏外定位和手动滚动保护为准，不能依赖未挂载的 GlobalKey。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

首尾跨越、随机 seek、旋转、字号和译文变化后误差 ≤一行；比较同机三轮中位数，定位退化则保留原布局。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/lyric_test.dart test/lyric_style_test.dart test/subtitle_overlay_alignment_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 实施与验证证据

[018 D](./evidence/018-verification.md)用同一 Android 模拟器的完整应用复测，确认封面首开、译文、字号连调和旋转时的全文测量成本，改为按视口和跳转目标就近测量。以下仍保留 016 当时的 macOS 基线；Android 真机与栅格帧预算未验收。

- `lib/src/widgets/player/lyric_view.dart`：切行不再重建整个视图。100 行以内保留 Column；较长歌词按宽度、字体样式、缩放、语言环境及显示文本测量行高，以前缀偏移定位离屏行。活跃行只更新自身行高差；挂载后按最新定位代次校正一次。保留手动滚动暂停、点击或同句 seek 恢复、切行颜色和减少动态设置。
- `test/lyric_follow_test.dart`：检查首尾、连续反向 seek、手动暂停与点击恢复、旋转、200% 字号、字号设置及译文切换后的渲染中心（误差 ≤ 1 dp）；原有对比度及控制器换绑用例保留。另以 Widget 测试单独计数，不计入 profile 时间。100 / 1000 / 5000 行的歌词 `Text` 构建数分别为：打开 `200 / 12 / 12`，相邻切行 `2 / 3 / 3`，远端跳转 `40 / 21 / 21`（减少动态；含随可见窗口进入的行）。

仅隔离行更新的 1000 行短测仍超预算（8 次 seek，UI p95 119.90 ms），因此使用惰性布局。冻结 012 基线未重跑。最终比较为同机 macOS arm64 Flutter profile、800 × 544 dp、60 Hz（16.67 ms）、固定依赖，每档 3 个新进程；每次执行 30 次 seek、种子 16、请求间隔 50 ms。表为三轮中位数（基线 → 016）。

|行数|首次布局 ms|连续 seek UI p95 ms|raster p95 ms|首次布局 RSS MiB|预热 RSS MiB|结束 RSS MiB|
|---:|---:|---:|---:|---:|---:|---:|
|100|16.85 → 23.81|4.97 → 6.79|0.67 → 0.85|132.53 → 133.33|142.19 → 131.69|134.16 → 133.97|
|1000|98.04 → 123.84|81.31 → 2.85|0.83 → 0.55|203.22 → 131.61|216.66 → 136.91|209.23 → 140.09|
|5000|533.48 → 603.45|442.00 → 2.93|3.67 → 0.54|519.52 → 136.58|570.47 → 141.17|539.66 → 135.66|

候选版 9/9 轮稳态达标，最后一个目标均已渲染且中心误差为 0 dp。首次布局未改善；长歌词首次打开及影响换行的设置变化仍需同步测量全文，Android 上的耗时未测。

项目根的验证命令：

```bash
source tool/dev-env.sh
flutter test --no-pub test/lyric_follow_test.dart test/lyric_test.dart test/lyric_style_test.dart test/motion_behavior_test.dart --reporter expanded >/tmp/rlplayer-016-tests.log 2>&1
flutter test --no-pub test/subtitle_overlay_alignment_test.dart --name '^(complete work sequence aligns translated titles and codec copies automatically|partial, shifted, duplicate, different-disc and different-edit sequences cannot guess|exact title beats numbered fallback; differing track numbers never fuzzy-match)$' --reporter expanded >/tmp/rlplayer-016-subtitle.log 2>&1
bash tool/analyze.sh --no-fatal-infos --no-pub >/tmp/rlplayer-016-analyze.log 2>&1
```

分别 41 项和 3 项通过；分析退出 0，无 error / warning，183 条 info。字幕仅测对齐，不运行无关的持久化迁移基准。

以下是当时在私有临时工作目录实际执行的候选版 profile 命令（从项目根启动，不构建正式应用）：

```bash
qa=/tmp/rlplayer-qa.P9qVSP4n
repo="$PWD"
bash "$qa/stage.sh" "$repo" candidate > "$qa/stage-016-final.log" 2>&1
source "$repo/tool/macos-env.sh"
cd "$qa/candidate"
export CI=true FLUTTER_SUPPRESS_ANALYTICS=true COCOAPODS_DISABLE_STATS=true XCODE_XCCONFIG_FILE="$qa/AppleSilicon.xcconfig"
flutter pub get --offline > "$qa/pins-016-final.log" 2>&1
bash "$qa/verify-pins.sh" source-pins.lock pubspec.lock >> "$qa/pins-016-final.log" 2>&1
flutter build macos --profile --no-pub > "$qa/build-016-final.log" 2>&1
for lines in 100 1000 5000; do
  for round in 1 2 3; do
    LYRIC_SEEKS=30 LYRIC_SEED=16 LYRIC_SEEK_MS=50 bash "$qa/run-profile.sh" candidate "$lines" "016-r$round"
  done
done
```

实测结果已归档：[基线汇总](./evidence/lyric-016-baseline.json)、[候选版汇总](./evidence/lyric-016-candidate.json)、[原始运行事件](./evidence/lyric-016-runs.jsonl)及[运行索引](./evidence/lyric-016-runs-index.json)，见[证据索引](./evidence/INDEX.md)。上方 `$qa` 是当时的临时工作目录；[脚本及夹具归档](./evidence/lyric-profile/README.md)不是开箱可运行的工作目录，也不代表重新测量。仅隔离行更新的短测原始记录为当时的 `$qa/results/candidate-1000-row-only.jsonl`，不计入归档的三轮正式对比。未运行 Android 真机触控、读屏、实际旋转或 0.1 倍录像检查；未改版本或依赖。
