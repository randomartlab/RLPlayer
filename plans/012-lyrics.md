# 012 · 歌词高亮不扰动定位

P1 · M04 · MEDIUM · 阅读焦点 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：001、002。

## 问题与依据

lib/src/widgets/player/lyric_view.dart:359：`style: TextStyle(`

活动行切换同时改变字号、字重和背景；对整列插值字号会反复改变换行和滚动目标。

## 目标与开发步骤

1. 保留 fullActiveFontSize、fullInactiveFontSize、lyricFontScale 与行距，在目标布局一次应用字形。仅前后活动行对文字色、背景色做 160ms Cubic(0.23,1,0.32,1) 过渡；用视图级单一控制器，连续 seek 从当前颜色转向最新行。已播文字在真实背景测 4.5:1，不足则提高不透明度。
2. 布局稳定后复用 :271 的滚动定位，300ms Curves.easeOut；保留手动滚动暂停跟随和点击 seek。减少动态直接定位，保持静态高亮。

## 边界

保留 _keyFor 和 controller.displayText，不对全列挂动画控制器。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

双语换行、长句、大字号、连续 seek 和手动滚动；活动行与时间一致，停稳无二次修正，屏外行仍可定位。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/lyric_test.dart test/lyric_style_test.dart test/subtitle_overlay_alignment_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 验证证据

[018 C](018-review-followup.md)补齐换曲恢复跟随、同曲手动状态保持和 1、48、100、101 行首尾居中；长歌词视口测量与性能边界见 [018 验证记录](./evidence/018-verification.md)。

`lib/src/widgets/player/lyric_view.dart`、`test/lyric_follow_test.dart`。Widget 测试验证亮暗实际文字与背景对比度、切行中途反向、双语长行中心、离屏定位、手动拖动后同句 seek 恢复跟随、200% 字号减少动态及替换控制器和流。保持原歌词字号设置及布局模式；未做 016 性能测量。

```bash
source tool/dev-env.sh
flutter test --no-pub test/lyric_follow_test.dart test/lyric_test.dart test/lyric_style_test.dart test/motion_behavior_test.dart --reporter expanded >/tmp/rlplayer-012-tests.log 2>&1
flutter test --no-pub test/subtitle_overlay_alignment_test.dart --name '^(complete work sequence aligns translated titles and codec copies automatically|partial, shifted, duplicate, different-disc and different-edit sequences cannot guess|exact title beats numbered fallback; differing track numbers never fuzzy-match)$' --reporter expanded >/tmp/rlplayer-012-subtitle.log 2>&1
bash tool/analyze.sh --no-fatal-infos --no-pub >/tmp/rlplayer-012-analyze.log 2>&1
```

分别 35 项与 3 项通过；分析退出码 0，无 error / warning，186 条 info。按名称选取字幕匹配用例，未运行持久化修复或 10 万行迁移基准。未运行设备测试；实际触控及 0.1 倍回放待验收。
