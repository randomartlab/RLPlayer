# 014 · 统一播放暂停反馈

P1 · M06 · MEDIUM · 即时反馈 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：004、005。

## 问题与依据

lib/src/screens/audio_player_screen.dart:565：`audio.isPlaying ? Icons.pause : Icons.play_arrow,`

全屏与 lib/src/widgets/compact_playback_bar.dart:80 均瞬时换图。

## 目标与开发步骤

1. 两处用同一播放图标组件，保留各自按钮尺寸和回调。AnimatedIcons.play_pause 由真实 playing 驱动，播放对应暂停图标。160ms Cubic(0.23,1,0.32,1) 从当前进度正反切换，按下使用原生状态层，不延迟调用。
2. 首次挂载直接设置终值；暂停或失败后跟随 provider，不乐观切换。按钮语义始终为下一动作“播放”或“暂停”，内部图标不重复播报。

## 边界

控制器由图标局部持有并释放；减少动态直接设置终值，不改变音频服务。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

连续点按、外部暂停、加载失败及两入口切换后图标与状态一致；一次点击一次回调。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/hotfix_layout_test.dart test/work_detail_lifecycle_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 实施记录（2026-12-20）

018 补真实 `SemanticsAction.tap` 回归，覆盖全屏及收起播放条的播放/暂停各触发一次。[设备记录](./evidence/018-device.md)补充完整应用的系统媒体键后台暂停和 0.1 倍录像；耳机按键与 TalkBack 仍待真机验证。

改动路径：
- lib/src/widgets/playback_action_icon.dart（新增）— 共享 `PlaybackActionIcon`：单一 `AnimationController`（0=播放形 → 1=暂停形）直接交给 `AnimatedIcons.play_pause` 绘制（paint 不逐帧重建 widget）；`playing` 为真实 provider 状态；目标变化时采样当前相位 `animateTo`（时长 = UiMotion.feedback×剩余相位，曲线 UiMotion.entryCurve，正反向同一 API 无 CurvedAnimation 反向跳变，快速连点持续重定向）；reduce motion 在 `didChangeDependencies` 实时复查并 snap 端点；首次挂载 `value` 即端点无入场动画；controller 局部持有并在 dispose 释放；组件不持有动作/语义/provider。
- lib/src/widgets/compact_playback_bar.dart — `_control` 图标参数放宽为 Widget；播放/暂停控制改用 `PlaybackActionIcon(playing: widget.playing)`；tooltip/语义保持下一动作（「播放」/「暂停」），onToggle 原样（一次点击一次回调），48dp+ 命中区与折叠/展开、下一首控件不变（其余 Icon 显式包装）。
- lib/src/screens/audio_player_screen.dart — 主播放按钮：InkWell（原生状态层）+ `Semantics(button, label: 下一动作, excludeSemantics: true)`（单一节点，内部形变图标不重复播报）+ `PlaybackActionIcon(playing: audio.isPlaying, size:32, color: onPrimary)`；回调仍读真实 provider（不乐观切换），72/56dp 圆形与形状不变。
- test/playback_action_icon_test.dart（新增，6 用例）— 首挂载端点（独立 key 强制新 State）；播放→暂停真实时间进度（中段插值 + 终态端点）；中途反向相位采样连续回端点；reduce motion 直达端点 + 动画中切换立即端点（didChangeDependencies 实时复查）；CompactPlaybackBar 直挂（语义下一动作、一次点击一次回调、60ms 插值中段、往返端点）；全屏 AudioPlayerScreen + 假音频（play/pause 调用计数 1/1/2=每 tap 一次、语义翻转、快速连点重定向不丢拍）。
- 验证命令与结果（项目根 kiko_local/，串行执行）：
  - 专项：`flutter test --no-pub test/playback_action_icon_test.dart` → `00:00 +6: All tests passed!`（EXIT=0，/tmp/rlplayer-014-icon4.log）。
  - 合并回归（9 既有文件 + 本专项，单命令串行）：EXIT=0，`00:05 +67: All tests passed!`，日志 /tmp/rlplayer-014-tests.log（含 hotfix_layout/work_detail_lifecycle/compact_playback_transition/audio_immersive/motion_behavior/lyric_follow/privacy_mode/visual_design/my_groups）。
  - `dart analyze` 上述 4 文件 → No issues found。

剩余阻塞 / 设备缺口：
- 真机 0.1 倍回放（起止帧/中途反向）、外部暂停与加载失败实机核对未做（emulator-5554 可用但未安装应用）。
- 音频服务行为未改动；依赖/版本无变化。
