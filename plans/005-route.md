# 005 · 统一播放器路由

P0 · M02 · HIGH · 入口与返回 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：004。

## 问题与依据

lib/main.dart:769：`settings: const RouteSettings(name: 'AudioPlayer'),`

实际入口使用 MaterialPageRoute；lib/src/widgets/mini_player.dart:395 的旧过渡不是现行路径。lib/src/screens/playlists_screen.dart:370 另有未命名入口。

## 目标与开发步骤

1. 在 lib/src/screens/audio_player_screen.dart 提供唯一命名路由工厂，保留 AudioPlayer 名称、Navigator 所属层及平台返回手势。优先使用 MaterialPageRoute，平台接管预测返回时不叠加自定义退出。常规进入 260ms，透明度 0→1、向上 8dp 到位；返回 180ms 到原位；均用 Cubic(0.23,1,0.32,1)，减少动态和快捷键入口直接到位。
2. 迁移 lib/main.dart:767、lib/src/screens/ 下 history_tab.dart:84、online_work_detail_screen.dart:548、playlists_screen.dart:292 和 :370、server_playlists_tab.dart:456、work_detail_screen.dart:549。保留每处 playTracks / playAll 顺序。防重复 push，不吞其他合法路由。
3. 用语言服务确认 MiniPlayer、PlayerStateData 无外部使用再移除旧实现；保留 mini_player_visibility.dart。

## 边界

以现有 RouteSettings 和观察器为准；预测返回冲突时使用系统过渡，禁止双转场。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

逐一从七处打开，核对只推一层，队列和初始索引不变；预测返回取消仍在播放器，完成后播放条只出现一次。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/work_detail_lifecycle_test.dart test/playback_helpers_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 实施与验证证据

[018 设备记录](./evidence/018-device.md)补充 Android 模拟器完整应用的七个入口、队列及返回观察。边缘短滑后留在播放器和长滑返回有录像；未采集 Android 真机预测返回取消与提交回调。

- `lib/src/screens/audio_player_screen.dart` 的 `AudioPlayerScreen.open` 统一命名及入口。Android 保留 Flutter SDK 的 `MaterialPageRoute` 预测返回检测器；iOS 沿用平台返回手势。桌面自定义过渡采用 260ms / 180ms、8dp 与淡变；减少动态和键盘触发跳过自定义过渡。`DesktopShortcuts` 不变。
- 七处调用点沿用原 Navigator、队列顺序和起播索引：`lib/main.dart`、`lib/src/screens/{history_tab,online_work_detail_screen,playlists_screen,server_playlists_tab,work_detail_screen}.dart`（本地歌单两处）。同步更新 `integration_test/macos_migration_test.dart` 的打开方式，未运行该设备集成测试。
- `lib/src/widgets/mini_player_visibility.dart` 按 Navigator 记录只属于播放器的挂载状态，直到 `route.completed` 才释放；`lib/src/widgets/compact_playback_bar.dart` 的唯一 `PlaybackBarHost` 使用该状态，取消预测返回和拒绝重复打开不会提前显示播放条。普通路由仍可正常打开。删除 `lib/src/widgets/mini_player.dart` 及 `lib/src/providers/audio_provider.dart` 中仅供旧播放条调用的开关，更新 `DEVELOPMENT.md`。已搜索源码、测试和集成测试中的导入与符号；当前工具会话 Dart LSP 不可用（`dart` 不在语言服务的 PATH）。
- `test/motion_behavior_test.dart` 使用真实播放器路由与播放条，验证两套 Navigator 独立、重复推栈、插入普通页、退场期间保持隐藏、退场后只恢复一条、桌面过渡/快速进入，以及模拟 `flutter/backgesture` 的取消与提交。`test/compact_playback_transition_test.dart` 随宿主签名更新；`work_detail_lifecycle_test.dart` 仍验证实际本地队列和索引。测试没有逐个模拟七种入口或证明原生手势事件交付。

```bash
source tool/dev-env.sh && flutter test --no-pub test/work_detail_lifecycle_test.dart test/playback_helpers_test.dart test/compact_playback_transition_test.dart test/motion_behavior_test.dart test/playback_session_test.dart --reporter expanded > /tmp/rlplayer-005-tests.log 2>&1
source tool/dev-env.sh && bash tool/analyze.sh --no-fatal-infos --no-pub > /tmp/rlplayer-005-analyze.log 2>&1
```

最终 31 项测试通过；分析退出码 0，无 error / warning，189 条 info。未安装应用、启动设备或改动版本/依赖。待实机：逐一核对七处入口、Android 原生预测返回取消/提交、macOS 键盘焦点与 0.1 倍回放。
