# 006 · 目录展开与独立播放热区

P0 · M03 M08 · MEDIUM · 层级和触控 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：001、002。

## 问题与依据

lib/src/widgets/file_tree_view.dart:430：`? (expanded ? Icons.expand_more : Icons.chevron_right)`

箭头与文件夹瞬换。36dp 是内部约束，不代表实测热区，须检查最终语义矩形。

## 目标与开发步骤

1. 用规范化相对路径为目录行设置稳定 key；树形箭头从右向下旋转 0→0.25 圈，文件夹开合交叉淡变，160ms Cubic(0.23,1,0.32,1)。逐层保持右箭头。仅单个目录展开时过渡，批量展开、切模式和键盘操作直接呈现，子行不逐条入场。
2. :495 保留独立 IconButton、20dp 图标与“播放此目录”。目标 48×48dp，优先使用标准密度及 padded，实测不足再调整外层约束。保持目录行与按钮为兄弟节点，分别提供展开状态和带目录名的播放语义。无音轨不显示播放。

## 边界

沿用 _expandedDirs、UiRadii.list 和 WorkFileRow.dense；不改队列、翻译、自动展开及在线样式。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

测语义框和边缘点击，断言播放不进目录；快速开合相邻目录无串行动画。11 层、L12、空目录、2 倍字体及展开全部均可读。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/local_file_tree_deep_browse_test.dart test/file_browser_diagnostics_test.dart test/tree_and_editions_test.dart test/main_folder_identify_test.dart test/work_detail_lifecycle_test.dart test/playback_helpers_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 实施记录（2026-12-20）

改动路径：
- lib/src/widgets/file_tree_view.dart —
  - 目录行 key 沿用规范化 `treePath(relativePath)`（稳定，跨模式保留），箭头/文件夹图标加 `ValueKey('arrow-<key>')` / `ValueKey('folder-icon-<key>')` 供测试定位；
  - 树形箭头 `AnimatedRotation` 0→0.25 圈（右→下），文件夹 `AnimatedSwitcher` open/outlined 交叉淡变，时长 `_rowAnimationDuration(key)`：仅当（a）本次 setState 由**指针** onTapDown→onTap 触发（`_pointerArmedKey` 区分键盘/SemanticsAction）、（b）`_animatedDirKey == key`（单个目录）、（c）`!MediaQuery.disableAnimationsOf(context)` 时为 160ms `UiMotion.feedback` / `UiMotion.entryCurve`，否则 Duration.zero 直接呈现。逐层模式保持右箭头不旋转；
  - 批量路径（展开全部 / 收起全部 / 切模式）一律清空 `_animatedDirKey`，零动画、无逐行入场；无新增 AnimationController（全隐式动画，快速开合可 retarget）；
  - 播放按钮：去掉 compact 密度与 36dp tight 约束，`visualDensity.standard` + `constraints minWidth/minHeight 48`，实测热区 ≥48×48（测试断言 48×48 通过）；20dp 图标与 tooltip「播放此目录」原样保留；外层 `Semantics(button, label: '播放此目录：<目录名>')` 与目录行兄弟分离；无音轨仍不显示按钮；
  - 目录行新增 `Semantics(button, onTap, hint: 已展开/已收起)`（逐层模式无 hint），展开状态进入行语义，CopyableText 复制操作保留；点播放不进入/不折叠目录（原有行为未变）。
- test/local_file_tree_deep_browse_test.dart — 新增 2 个交互回归：
  1) 48dp 播放热区：尺寸断言 + 边缘点击（topLeft+1dp）触发 onFolderPlay 且不进入目录；行 hint 已收起/播放语义带目录名（'A'）；语义激活翻转行 hint 已展开（键盘路径证据）；
  2) 单目录 160ms 过渡仅在指针触发时出现（60ms 处 duration==160ms、turns==0.25）；快速开合相邻目录最终状态各自正确（无串行动画）；键盘 SemanticsAction.tap 零时长下一帧到位（duration==Duration.zero）；减少动态下指针触发零时长；展开全部零动画。每次注入 `UniqueKey()` 重置 State，避免展开集合残留。

验证命令与结果（项目根 kiko_local/）：
- `flutter test test/local_file_tree_deep_browse_test.dart test/file_browser_diagnostics_test.dart test/tree_and_editions_test.dart test/main_folder_identify_test.dart test/work_detail_lifecycle_test.dart test/playback_helpers_test.dart` → 00:16 +30: All tests passed!
- `dart analyze lib/src/widgets/file_tree_view.dart test/local_file_tree_deep_browse_test.dart` → No issues found!

评审修正（2026-12-20 第二轮）：
- 箭头基准图标统一为 Icons.chevron_right（原 expand_more 基准 + 0.25 圈会造成视觉反向）；展开时才旋转：LTR +0.25 圈（右→下），RTL -0.25 圈（左→下），用 Directionality.of 判定；逐层模式保持右箭头不旋转。
- 目录行整体加稳定 key `ValueKey('dir-row-<规范化路径>')`（KeyedSubtree），兄弟插入不再引起子树复用旋转；arrow/folder-icon 测试 key 保留。
- InkWell 新增 onTapCancel：仅当 `_pointerArmedKey == key` 时清武器（滚动接管不误串）。
- 行语义改为 `Semantics(container:true, button, expanded, hint, onTap)`：真实 expanded 语义属性 + 可读 hint 并存，container 合并后代为单一节点，onTap 无重复。
- 播放按钮 Tooltip 加 excludeFromSemantics: true，「播放此目录」文案保留在 tooltip 与独立 Semantics label（带目录名），不再经 tooltip 产生重复标签。
- 测试更新：断言渲染图标基准（arrow 内 chevron_right/20dp、无 expand_more）、RTL 展开为 -0.25 圈且时长 160ms；原有 48dp 热区/边缘点击播放不进目录/键盘与减少动态零时长等全部保留。

复验（项目根 kiko_local/）：
- `flutter test test/local_file_tree_deep_browse_test.dart test/file_browser_diagnostics_test.dart test/tree_and_editions_test.dart test/main_folder_identify_test.dart test/work_detail_lifecycle_test.dart test/playback_helpers_test.dart` → 00:16 +30: All tests passed!
- `dart analyze lib/src/widgets/file_tree_view.dart test/local_file_tree_deep_browse_test.dart` → No issues found!

剩余阻塞 / 设备缺口：
- 0.1 倍回放、TalkBack 实际开合/播放读屏、2 倍字体真机核验未做（emulator-5554 / RLPlayer_QA_API36 可用但未安装应用）；
- 003 残留修正（限导航组件与测试，未触碰 core 持有的 main.dart/MainScreen）：选中着色层移至 Stack 最底层（不再盖住图标/文字）；选中文本对比按填充+primary 12% 着色合成后的最坏底色校验（tintedFills）；玻璃条内加 Material(transparency) 保证 InkWell 焦点/按压可见；TextPainter 改用 Directionality.of + Localizations.localeOf 实测。复跑 `flutter test test/visual_design_test.dart test/hotfix_layout_test.dart test/main_bottom_navigation_bar_test.dart` → 00:01 +8 / 合并集 00:06 +42 All tests passed!；`dart analyze` No issues found。
