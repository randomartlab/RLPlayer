# 010 · 让排除和删除可发现

P1 · M07 · MEDIUM · 可发现性 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：001、002。

## 问题与依据

lib/src/screens/search_screen.dart:884：`onLongPress: () => _toggleExclude(i),`

编辑器 :515 已有排除开关；问题是已有条件缺少编辑提示。历史 :1107 单条删除依赖滑动。

## 目标与开发步骤

1. 已添加条件保留长按快捷切换和原删除动作，增加明确“编辑条件”语义及可见编辑图标，点击走 _editCondition，弹层保留“排除”开关。排除状态用文字和图标双重标识。
2. 历史行末加 48dp 删除按钮，和左滑共用 _removeHistory(h)，一次操作只删一条，不触发 _restoreHistory。删除后焦点到下一条或空态，保留整份清空。

## 边界

沿用 InputChip 与 Dismissible；不改查询、AND/OR 或历史持久化格式。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

不使用长按、左滑完成两项任务；再测手势等价、取消编辑、最后一条删除、重开后历史及组合条件。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/search_query_test.dart test/hotfix_layout_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 实施记录（2026-12-20）

[018 设备记录](./evidence/018-device.md)补充 Android 模拟器完整应用的实际 IME、条件编辑、长按排除和指定历史删除；[冻结复验](./evidence/018-verification.md)纳入 `search_actions_test.dart` 和 `search_query_test.dart`。

改动路径：
- lib/src/screens/search_screen.dart —
  - 条件 chip：InputChip 真实 `onPressed = _editCondition`（指针/键盘激活），外层 GestureDetector 长按快捷切换排除；可见 `Icons.edit_outlined` 编辑图标；`Semantics(button, label:'编辑条件：<排除 ><值>')`；删除 X（onDeleted）保留；排除状态文字 + block 图标双重标识；去掉原先空 `onPressed: () {}`（无嵌套惰性吞点击）。
  - 历史：行 ValueKey 稳定（`search_history_<序列化串>`）；行末 48×48 删除按钮（IconButton，`Semantics(button, label:'删除历史：<可读条件>')`）与左滑共用 `_removeHistoryWithFocus(h)`；`if (index < 0) return;` 防滑动/按钮并发重复写；被删行焦点节点在行离树后的下一帧释放；焦点移交下一条，整份清空时落到空态 Focus（`debugLabel: 'search-empty-state'`，不可编辑，指针删除不唤起键盘）；全部自有节点在 dispose 释放。
  - 历史展示：新增 `_decodeHistory` 单一解析器（还原与展示共用；坏段/未知类型/非法百分号转义逐段跳过，不抛异常），`_historyDisplay` 渲染人类可读条件名（`排除 X`、`、` 连接）；prefs 键与 `search_history_v2` schema 逐字不变。
  - 编辑弹层：`mounted` 检查紧随 `warmNetMetas()`；RawAutocomplete 改用外部 controller（以 `initial.displayValue` 播种）+ 外部 focusNode——编辑态既有值真实显示且保存同一值；`sheetFocus` 经 `whenComplete(sheetFocus.dispose)` 随弹层生命周期释放。
  - 002 行为保持：键盘提交 jumpTo / 指针 animateTo、弹层 Padding 直随 viewInsets 均未改动。
- test/search_actions_test.dart（新增，6 用例）— 条件编辑（图标+语义+弹层开关+取消不变+长按快捷切换）；编辑保存排除标记生效（弹层内 Switch/保存 scoped + ensureVisible + 既有值显示）；历史 48dp 热区实测 + 按钮删除（InputChip 为空证明未触发还原）+ 焦点按 IconButton.focusNode 同一性断言 + 左滑等价 + 显式卸载重开持久化只剩乙；最后一条删除 → 空态 + empty-state 焦点 + prefs 恰好清空 + 清空条件后重删无双重持久化；清空整份历史 + 具名删除语义（行内 scope）；组合条件最小验收（AND「且」/ OR 切换经 tooltip「组合条件」弹层）。
- 验证命令与结果（项目根 kiko_local/，唯一 Flutter 命令所有者串行执行）：
  - `dart format lib/src/screens/search_screen.dart test/search_actions_test.dart` 先行；
  - `flutter test --no-pub test/search_actions_test.dart test/search_query_test.dart test/hotfix_layout_test.dart test/motion_behavior_test.dart --reporter expanded` → `00:02 +25: All tests passed!`（EXIT=0，日志 /tmp/rlplayer-010-final.log；首跑曾因 core 并行 012 的 build/native_assets 拷贝竞争失败，属基础设施碰撞非用例失败）。
  - `dart analyze lib/src/screens/search_screen.dart test/search_actions_test.dart` → 0 error / 0 warning（3 条既有 info）。

剩余阻塞 / 设备缺口：
- 真机 0.1 倍回放、TalkBack 编辑/删除读屏、手势等价真机操作未验证（emulator-5554 可用但未安装应用）。
- 查询匹配、AND/OR 逻辑、推荐、后端与偏好 schema 未改动。
