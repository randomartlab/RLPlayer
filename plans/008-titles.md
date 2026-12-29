# 008 · 网格查看全名不重排

P1 · V04 · HIGH · 浏览稳定性 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：001。

## 问题与依据

lib/src/widgets/work_browse_bits.dart:46：`maxLines: _expanded ? null : lines,`

长标题按钮占一整行，展开改变网格高度；直接删除会失去区分版本的能力。

## 目标与开发步骤

1. 在 lib/src/widgets/enhanced_work_card.dart 网格调用启用全名弹层策略；BrowseWorkTitle 默认及列表保留原位展开。正常网格三行，大字沿用已有扩行规则。实际溢出才在标题末侧预留“查看全名”图标和 48dp 点击区域，标题区也可打开；封面仍进详情。
2. 沿用现有 TextPainter 和系统文字缩放计算溢出，不形成宽度反馈循环。使用模态底部弹层显示可滚动、可复制的完整原名及可用译名，关闭恢复标题焦点；不修改卡片高度或滚动位置。

## 边界

保留 test/browse_polish_test.dart:434 的原位展开契约，另测网格策略。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

170dp 卡宽、2 倍字体、中日混排同前缀不同后缀：读到最后一字，关闭后相邻卡片坐标不变；短标题无额外动作。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/browse_polish_test.dart test/browse_refresh_regression_test.dart test/hotfix_layout_test.dart
```

真机在浅深色及 100% / 200% 字号下核对可读性、焦点和触达。

## 实施记录（2026-12-20）

[018 冻结复验](./evidence/018-verification.md)纳入 `browse_polish_test.dart` 和 `browse_refresh_regression_test.dart`；留存的 017 历史命令未列这两个文件。

改动路径：
- lib/src/widgets/work_browse_bits.dart — BrowseWorkTitle 增加 `BrowseTitleExpand.modal`（网格）与 `translatedTitle`；默认 inline 路径与列表契约不变。网格：3 行 / 大字沿用既有 ≥1.5×→6 行规则；溢出判定在完整可用宽度上单次排版（maxLines+ellipsis，先读 didExceedMaxLines 再 dispose，无二次排版、无宽度反馈循环）；仅溢出时末侧预留 48×48 命中区（惰性字形 Icon read_more 20dp + 视觉 Tooltip「查看全名」，excludeFromSemantics），标题区与图标区同为唯一外层 InkWell 动作/焦点（`_actionFocus`）；单一语义节点 `Semantics(container:true, button, label:'查看全名：<实际标题>', onTap)` + ExcludeSemantics，无嵌套可聚焦按钮；短标题无动作，父级点击直达详情。模态：70% 高可滚动、SelectableText 完整原名 + 可用译名（空/同名不出现），打开瞬间捕获不可变标题快照，关闭后焦点回到标题动作。
- lib/src/widgets/enhanced_work_card.dart — 网格卡（medium/compact）传入 modal 策略与 NetMeta.netTitleTrans 译名（去重：空/同名不传）；列表卡不变。
- lib/src/screens/online_works_screen.dart — OnlineWorkBrowserCard 网格卡同策略，译名取 OnlineWork.titleTranslation；标题样式改主题角色（titleSmall/labelMedium）；列表行不变。封面加载与隐私策略未触碰。
- test/browse_polish_test.dart — 3 个网格回归：170dp/200% 中日同前缀不同后缀（标题区与图标区分别打开、语义节点 SemanticsAction.tap 激活、完整原名 SelectableText 含末尾字、邻卡坐标关闭前后不变）；焦点回到标题动作 + 键盘 Enter 再开 / Esc 关闭 + 短标题无动作且父级 onTap 直达；译名展示与可复制（两个 SelectableText）。既有 200% 原位展开契约用例保留并通过。

验证命令与结果（项目根 kiko_local/）：
- `source tool/dev-env.sh && flutter test test/browse_polish_test.dart test/browse_refresh_regression_test.dart test/hotfix_layout_test.dart` → 00:05 +29: All tests passed!（EXIT=0，日志 /tmp/rlplayer-008-tests.log）
- `dart analyze lib/src/widgets/work_browse_bits.dart test/browse_polish_test.dart` → 0 error / 0 warning（仅既有 3 条 info）。

剩余阻塞 / 设备缺口：
- 真机浅/深色 × 100%/200% 字号可读性、焦点与触达未验证（emulator-5554 可用但未安装应用）。
- 009 由 core 独立暂存，本卡未触碰封面加载/隐私策略。
