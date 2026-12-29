# 017 · 宽屏利用可用宽度分栏

P2 · X02 · MEDIUM · 自适应布局 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：003、007、011。

## 问题与依据

lib/src/screens/main_screen.dart:122：`MediaQuery.of(context).orientation == Orientation.landscape;`

横屏和 macOS 已有侧栏，竖屏平板与分屏仍需按窗口判断。

## 目标与开发步骤

1. 以 LayoutBuilder 可用宽度为准。小于 600dp 底栏单列；600–839dp 侧栏单列；840dp 起若扣除侧栏、铰链后可容纳 320dp 列表、24dp 间隔和 400dp 详情则双栏，否则仍单列。正文最大宽 1040dp。避开 displayFeatures 铰链和安全区。
2. lib/src/screens/works_screen.dart 与在线作品列表保留所选作品及滚动锚点；空选择显示选择提示。双栏返回先清选择，缩窄后仍在当前详情。播放器和播放条跨窗只挂一份，不做窗口尺寸动画。

## 边界

复用 NavigationRail 和原目的地，保留 macOS 键盘与焦点操作。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

599/600、839/840、1200dp、横屏手机、竖屏平板与模拟铰链来回调整；检查焦点、返回、滚动、播放连续性和无重复详情。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/hotfix_layout_test.dart test/work_detail_lifecycle_test.dart test/browse_refresh_regression_test.dart
```

真机在浅深色及 100% / 200% 字号下核对可读性、焦点和触达。

## 实施与验证证据

[018 设备记录](./evidence/018-device.md)补充 macOS 原生 840↔839 和 1200 的尺寸变化、窗口边缘拖动、键盘返回、单播放条、选中详情与播放进度；原生最小宽度 760，599/600 仍仅由 widget 用例覆盖。

- `lib/src/utils/adaptive_viewport.dart` 的 `AdaptiveViewport.resolve` 与 `BrowseViewportScope`：按局部窗口约束、安全区及显示折痕分配栏位。600dp 切侧栏；840dp 起实际容得下 320 + 24 + 400dp 才分栏，正文最大 1040dp。同一计算供 `lib/src/screens/main_screen.dart` 与 `lib/src/widgets/compact_playback_bar.dart` 使用，底栏和播放条对齐、不重复消费底部留白。`lib/main.dart` 仍只建一个播放条宿主。
- `lib/src/screens/works_screen.dart`、`lib/src/screens/online_works_screen.dart`：本地、在线和在线喜欢保留各自列表；同一选中详情随窗口切换，不进出路由。根返回先清选择；紧凑页键盘打开后返回原焦点。嵌入详情禁用封面 Hero，与列表在同一路由时不会冲突。`WorkDetailScreen.onClose`、`OnlineWorkDetailScreen.onClose/onOpenLocal` 只为嵌入打开提供处理，搜索等独立入口保持普通路由。
- `ResponsiveGridHelper.forBrowsePane`：会跨单栏、双栏的主页大网格固定两列、小网格三列；实际封面布局与预取按子栏宽度。Widget 测试在滚动后的真实本地及在线封面墙记录作品 ID，核对缩入双栏后原作品仍可见，不用滚动数值替代。
- `test/adaptive_browse_test.dart`：覆盖 599 / 600 / 839 / 840 / 1200dp、横屏手机、竖屏平板、安全区、窄分屏回退、竖向及横向铰链、200% 字号和减少动态、保留列表/详情/文件树、键盘打开与返回、打开本地版、独立模块进入详情及单播放条状态。

```bash
source tool/dev-env.sh
flutter test --no-pub --timeout 20s test/adaptive_browse_test.dart test/hotfix_layout_test.dart test/work_detail_lifecycle_test.dart test/browse_refresh_regression_test.dart test/main_bottom_navigation_bar_test.dart test/compact_playback_transition_test.dart test/motion_behavior_test.dart test/online_tree_browse_test.dart --reporter expanded >/tmp/rlplayer-017-tests.log 2>&1
bash tool/analyze.sh --no-fatal-infos --no-pub >/tmp/rlplayer-017-analyze.log 2>&1
```

48 项通过；分析退出码 0，无 error / warning，181 条 info。覆盖 Flutter Widget 测试中的模拟窗口、铰链、键盘及播放器路由，未验证实体折叠设备、Android 预测返回、TalkBack、原生窗口拖拽或真实音频连续输出。未改版本、依赖或发包产物。
