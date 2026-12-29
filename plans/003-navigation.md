# 003 · 统一经典和玻璃导航

P0 · V05 V07 · MEDIUM · 导航与可读性 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：001、002。

## 问题与依据

lib/src/widgets/main_bottom_navigation_bar.dart:68：`labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,`

经典导航隐藏未选标签，玻璃导航用固定灰色，换皮肤会改变识别方式。

## 目标与开发步骤

1. 两套均显示在线、本地库、搜索、我的；经典用 alwaysShow，玻璃沿用原 destination 数据，单个语义节点提供 label、selected 和激活操作。保留更新角标和原选中索引。以最高标签实测高度计算栏高，窄屏大字允许两行，底部安全区只计一次。
2. 保留玻璃设置和强度；替换 :102 的固定色为 surfaceContainer 和 outlineVariant。保留裁剪范围、清晰/朦胧 sigma 上限 6/10，强度为零或高对比时关闭滤镜并使用不透明底色。最亮及最暗封面下文字不达 4.5:1 也改不透明，不做逐帧取样。
3. :157 的选中变化固定槽位，状态层 120ms Cubic(0.23,1,0.32,1)，不移动标签；导航内容立即切换。同步 lib/src/screens/main_screen.dart:162 的预留高度。

## 边界

复用 MainScreen._buildDestinations；保留玻璃选项、角标、滚动位置和侧栏。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

切换皮肤和四个入口，TalkBack 只读一次且仅一项选中；大字、三键/手势导航、播放条共存时最后一项能点击。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/visual_design_test.dart test/hotfix_layout_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 实施记录（2026-12-20）

[018 设备记录](./evidence/018-device.md)补充 Android 模拟器完整应用的 360×700dp、系统大字、经典/玻璃切换及系统三键/手势布局。TalkBack 仍待真机验证。

改动路径：
- lib/src/widgets/main_bottom_navigation_bar.dart — 统一入口数据源 `destinationSpecs` / `buildDestinations([decorate])`（经典、玻璃、横屏 rail 共用一处 label/图标，角标由调用点 decorate 叠加）；经典 NavigationBar 改 alwaysShow、高度用 `contentHeightFor` 实测（图标+间距+两行标签，textScaler 实测，标签样式取 ThemeData labelMedium 含选中加粗最坏情况）；新增 API：
  - `static double MainBottomNavigationBar.contentHeightFor(BuildContext context, {required bool liquidGlass, List<NavigationDestination>? destinations, double miniPlayerHeight = 0})` — 只返回非系统高度（不含 viewPadding.bottom）。底部策略：经典由 NavigationBar 在 bottomNavigationBar 插槽内消费 `MediaQuery.padding.bottom` 一次；玻璃由组件内 `SafeArea(top:false)` 消费一次；全局悬浮层只另加原始 `MediaQuery.viewPaddingOf(context).bottom`。
  - 玻璃填充 `surfaceContainer.withValues(alpha)`（0.6→0.92 × intensity）、边框 `outlineVariant`（删除 #F2F2F7/#1C1C1E 与 isDark 分支）；`Color.alphaBlend` 对白/黑两个保守最坏底色静态校验文字对比：onSurfaceVariant/primary 不足 4.5:1 回退 onSurface，强度为零 / highContrast / 仍不足时整体回退不透明填充并跳过 BackdropFilter 分配（不透明配对同样校验）；sigma = 6/10 × intensity 保留。
  - 每个 glass 目标单一 `Semantics(button/selected/label/onTap, excludeSemantics)`，TalkBack 可经 SemanticsAction.tap 激活；InkWell 原生按压反馈 + 120ms（UiMotion.fast，entryCurve 曲线，减少动态 Duration.zero）选中着色层，标签不移动、无重复涟漪；角标（我的页红点）保留。
- lib/src/screens/main_screen.dart — `_buildDestinations` 改为 `MainBottomNavigationBar.buildDestinations(decorate)`，仅在 index==3 叠加 `_updateBadge`（逻辑不变）。
- lib/main.dart — `_GlobalMiniPlayer` 底部偏移删除 60/78+12 魔数：`viewPadding.bottom + MainBottomNavigationBar.contentHeightFor(context, liquidGlass: glass)`（仅 root 且竖屏时加导航高度），与导航同一计算源。
- test/main_bottom_navigation_bar_test.dart（新增，8 个用例）— 四入口同显与选择（经典/玻璃）、玻璃单语义节点 label+selected+按钮、SemanticsAction.tap 激活、360dp/200% 字号两行实测栏高增长、底部 inset 只计一次（navBox−contentHeightFor==40）且最后一项可点、零强度/高对比无 BackdropFilter、高强度滤镜保留、contentHeightFor 随 textScaler 增长。

验证命令与结果（项目根 kiko_local/）：
- `flutter test test/visual_design_test.dart test/hotfix_layout_test.dart test/main_bottom_navigation_bar_test.dart` → 00:03 +20: All tests passed!
- `dart analyze lib/main.dart lib/src/widgets/main_bottom_navigation_bar.dart lib/src/screens/main_screen.dart test/main_bottom_navigation_bar_test.dart` → 0 error / 0 warning（lib 三文件无任何 issue；测试文件无 issue）。

剩余阻塞 / 设备缺口：
- TalkBack 实机、0.1 倍回放、三键/手势导航与播放条共存、真机大字最后一项可点未验证（emulator-5554 / RLPlayer_QA_API36 可用但未安装应用、未做实机验收）。
- compact_playback_bar.dart 高度与底部留白归 004/017（core 独立处理），本卡未触碰。
