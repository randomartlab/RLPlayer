# 001 · 主题、字阶与形状

P0 · V01 V02 V06 · HIGH · 主题一致性 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：—。

## 问题与依据

lib/src/utils/theme.dart:38：`final scheme = original.copyWith(`

所有方案共用蓝灰底，且容器文字被替换为 primary。页面字号和圆角重复定义，改主题时容易只改到部分页面。

## 目标与开发步骤

1. 静态十套配色保留已有强调色和统一中性色，按亮暗把 surface 系列及对应文字、描边归入 AppTheme 私有中性色配置；删除 alphaBlend 合成的主容器，使用各自 primaryContainer / onPrimaryContainer 原配。逐套测对比度，不达标只修色板。系统动态色可用时整套采用传入 ColorScheme，缺失时回退所选静态方案。主题选择和持久化不变。
2. 在 lib/src/utils/theme.dart 复用 headlineSmall 24/700、titleLarge 21/700、titleMedium 16/600、titleSmall 14/600、bodySmall 12/400。保留系统 CJK 回退，时间用等宽数字。文件行 14/1.3 与辅助 11/1.3 用 ThemeExtension，歌词保持用户字号。先迁移 lib/src/screens/works_screen.dart:53 与 lib/src/screens/work_detail_screen.dart:740，再按页面迁移其余手写样式；UiTextStyles 重复项在最后调用迁移后移除。
3. 沿用 lib/src/utils/ui_tokens.dart 的 UiSpacing 4/8/12/16/24。UiRadii 按标签 8、列表 12、封面 16、弹层顶部 28 分级；主按钮 StadiumBorder。通过 ThemeData 具体组件主题设置，不使用不存在的 ThemeData.shapes。普通内容用 surface，分组用 surfaceContainerLow，浮层用 surfaceContainerHigh，分隔用 outlineVariant。

## 边界

以 AppTheme._buildTheme 和现有 TextTheme 为入口，不加字体包，不为换主题重建导航。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

遍历静态亮暗及两套注入动态色；断言动态表面和主容器未被覆盖，检查普通文字 ≥4.5:1、必要图标及边界 ≥3:1；核对大字中文不裁切。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/visual_design_test.dart test/hotfix_layout_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 实施与验证证据

018 冻结复验已纳入 `visual_design_test.dart`（6 项通过）；完整应用的系统大字、亮暗和动态取色选项见 [018 设备记录](./evidence/018-device.md)。

- `lib/src/utils/theme.dart`：`AppTheme._withPresetNeutrals` 只处理静态方案和动态缺失的后备；`_buildTheme` 原样使用注入的动态方案。十套亮暗的 primary / primaryContainer / onPrimaryContainer 都未改色值。墨玉黑浅色的 `onSecondary`、`onTertiary` 换为深色以达到 4.5:1；必要描边用 `outline`，分隔线仍用 `outlineVariant`。`AppTypography` 由 `TextTheme` 派生，文件行的紧凑/常规尺寸保持各自原有契约，时间使用等宽数字。
- `lib/src/utils/ui_tokens.dart`：统一间距与语义圆角，移除已无调用者的 `UiTextStyles`。`lib/src/widgets/work_file_row.dart` 使用真实主容器及成对前景，未改本地深层树、在线树行密度、队列、存储或歌词偏好。
- 调用点（皆为相对于 `lib/src/` 的路径，文件后缀 `.dart`）：`screens/{audio_player_screen,downloads_screen,folder_picker_screen,history_tab,log_screen,lyric_style_sheet,mirror_management_screen,my_screen,online_work_detail_screen,online_works_screen,playlists_screen,privacy_mode_settings_screen,search_screen,settings_screen,subtitle_library_dialogs,subtitle_library_tab,subtitle_preview_screen,work_detail_screen,works_screen}`；`widgets/{account_login_dialog,diagnostic_error_panel,enhanced_work_card,library_visuals,responsive_sheet,work_detail_cover,work_file_row,work_status_sheet,player/subtitle_offset_sheet}`。
- 可复现的 widget 证据：`test/visual_design_test.dart` 在 360×700、200% 字号、关闭动画的测试树内，检查十套亮暗实际 `FilledButton` 和 `WorkFileRow` 的填色、渲染文字和可点按性；另验证两套注入色方案完整等值、静态后备、对比度，以及字幕预览中的实际等宽时间和正文。`test/hotfix_layout_test.dart` 保留竖横屏大字登录、字幕导入和迷你控制的回归。这些不是系统字体、动态取色或动画的设备证据；未保存设备截图。

在项目根运行（Flutter 3.44.7 / Dart 3.12.2）：

```bash
source tool/dev-env.sh && flutter test test/visual_design_test.dart test/hotfix_layout_test.dart test/file_browser_diagnostics_test.dart test/local_file_tree_deep_browse_test.dart test/tree_and_editions_test.dart test/browse_polish_test.dart test/browse_refresh_regression_test.dart test/work_detail_lifecycle_test.dart test/cover_scroll_regression_test.dart test/local_library_filter_sort_test.dart test/local_scan_overlap_test.dart test/download_library_test.dart test/lyric_style_test.dart test/subtitle_offset_test.dart test/privacy_mode_test.dart test/online_list_mode_test.dart --reporter expanded > /tmp/rlplayer-001-tests.log 2>&1
source tool/dev-env.sh && bash tool/analyze.sh --no-fatal-infos > /tmp/rlplayer-001-analyze.log 2>&1
```

最终测试 16 个文件、122 项通过；分析退出码 0，0 error / warning，191 条 info。未运行全套测试。未修改版本、依赖或发布产物，也未向 AVD 安装应用或更改其数据。待独立 QA：Android 系统壁纸取色/CJK 字形及大字、双端高对比与键盘焦点、TalkBack，以及卡内要求的正常速度和 0.1 倍回放。
