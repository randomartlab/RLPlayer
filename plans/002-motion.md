# 002 · 统一动效与减少动态效果

P0 · M09 · LOW · 节奏与无障碍 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：—。

## 问题与依据

lib/src/utils/ui_tokens.dart:38：`static const Duration primary = Duration(milliseconds: 180);`

搜索、封面翻页与视频字幕滚动各自指定曲线，减少动态效果时不同入口行为不一致。

## 目标与开发步骤

1. 扩展 UiMotion：fast 120、feedback 160、primary 180、exit 140、playerRoute 260，单位 ms。entryCurve = Cubic(0.23,1,0.32,1)，reversalsCurve = Cubic(0.77,0,0.175,1)，离场用同一快速减速曲线，去掉无调用的慢启动配置。保留 lyricScroll 300ms / Curves.easeOut 作为阅读定位例外。
2. 仿 lib/src/widgets/player/lyric_view.dart:271，读取 MediaQuery.disableAnimationsOf(context)。lib/src/screens/search_screen.dart:196、707 搜索收展用 primary / entryCurve，键盘触发或减少动态效果时 jumpTo；316 的键盘避让保持跟随 viewInsets，不叠加第二段延迟。lib/src/screens/video_preview_screen.dart:105 滚动用 primary / entryCurve，减少动态时 jumpTo。
3. lib/src/screens/audio_player_screen.dart:313、431 共用翻页方法；点击页签和封面都检查 hasClients，正常 primary / entryCurve，减少动态时 jumpToPage。手指拖动仍直接跟随。

## 边界

只改 UI 时间；不改防抖、音频进度、字幕时间、网络超时。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

覆盖搜索输入法开合、提交、恢复条件、视频换行及两种翻页入口；减少动态时下一帧到目标，焦点和手动滑动不丢。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/hotfix_layout_test.dart test/lyric_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 实施记录（2026-12-20）

[018 设备记录](./evidence/018-device.md)补充 Android 模拟器完整应用在系统动画倍率为 0 时的视频字幕定位，以及正常速度播放/暂停/返回的 0.1 倍录像。

改动路径：
- lib/src/utils/ui_tokens.dart — UiMotion：fast 120 / feedback 160 / primary 180 / exit 140 / playerRoute 260；entryCurve Cubic(0.23,1,0.32,1)、reversalsCurve Cubic(0.77,0,0.175,1)、exitCurve = entryCurve（去掉 easeInCubic 慢启动）；lyricScroll 300ms / easeOut 保留；lyricFade 保留。
- lib/src/screens/search_screen.dart — `_run({bool keyboard})`：keyboard（TextField.onSubmitted）或 disableAnimations → jumpTo，否则 primary/entryCurve；`_scrollGeneration` 使清空条件（_clearConditions）与重复执行后排队中的滚动回调作废，回调带 mounted/hasClients/generation 守卫；底部弹层 AnimatedPadding → Padding 直接跟随 viewInsets（不叠加第二段键盘动画）。未动画的键盘避让逻辑未改。
- lib/src/screens/video_preview_screen.dart — 字幕滚动 target 按 `_lyricScroll.position.min/maxScrollExtent` 收口（内容尺寸存在即 hasClients）；减少动态 jumpTo，正常 primary/entryCurve。
- lib/src/screens/audio_player_screen.dart — 新增共用 `_showCoverLyricPage(int)`（页签与封面点击共用）：hasClients 为假直接忽略（横屏/沉浸无 PageView，jumpToPage 会断言崩溃），disableAnimations → jumpToPage，否则 primary/entryCurve；封面 onTap 不再自行翻转 _showLyrics，由 PageView.onPageChanged 唯一判定，避免特殊布局状态漂移；手指拖动不受影响。
- test/motion_behavior_test.dart（新增）— 4 个行为回归：播放器页签动画中途可反向不丢输入；减少动态页签+封面点击下一帧直达；搜索键盘提交 jumpTo vs 指针按钮 animateTo 分流；搜索减少动态下一帧直达。真实组件 + noSuchMethod 假 provider，无音频/网络/平台 I/O。

验证命令与结果（项目根 kiko_local/）：
- `flutter test test/motion_behavior_test.dart test/hotfix_layout_test.dart test/lyric_test.dart` → 00:03 +19: All tests passed!
- `bash tool/analyze.sh --no-fatal-infos` → 189 issues，全部 info 且无本次新增（基线 192，净 -3）；无 error/warning。

剩余阻塞 / 设备缺口：
- 视频字幕滚动路径依赖 VideoPlayerController 平台初始化，widget 测试无法真实构造；reduce-motion 视频行为只能真机/桌面集成验证（emulator-5554 / RLPlayer_QA_API36 可用，未安装应用，未做实机验收）。
- 0.1 倍回放、TalkBack、真机输入法开合未验证 —— 需实机验收后才能置"已验收"。
