# 007 · 让音轨先于次要资料出现

P1 · V03 · HIGH · 信息层级 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：001、005。

## 问题与依据

lib/src/screens/work_detail_screen.dart:823：`onPressed: () => unawaited(_playAll()),`

正文与顶栏可同时播放全部，文件区之前的信息过多。

## 目标与开发步骤

1. 本地 :680、:813、:1146 与 lib/src/screens/online_work_detail_screen.dart:774 使用相同阅读顺序：4:3 封面 → 完整标题 → 主播放 → 可用快捷操作 → 一行摘要 → 字幕状态 → 文件 → 作品资料。已有翻译、来源、下载、喜欢、进度、评分、歌单按来源能力显示；路径、评论、销量和长说明移到资料区，不删复制及展开入口。
2. 顶栏快捷播放仅正文按钮滚出上边界后可见；滚回即移交，保留槽位且隐藏项不响应点击和读屏。无可播内容不提供有效动作。摘要优先音轨数和总时长，未知值省略；匹配完整显示“字幕 22/22”，部分或失败给出可点的修复入口。大字时操作换行，不裁标题。
3. 保留文件树 key、封面 Hero 和异步加载生命周期。更新 test/work_detail_lifecycle_test.dart:344 的触发前提为滚过主按钮，保留两入口完整队列断言。

## 边界

沿用 _playAll 和在线原播放回调；不将在线队列套用本地同目录规则。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

同一作品比较前后首个文件到达距离，普通样本必须缩短；空作品、长标题、字幕部分匹配、反复滚动 20 次及异步刷新后焦点、操作和展开状态正常。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/work_detail_lifecycle_test.dart test/local_file_tree_deep_browse_test.dart test/browse_refresh_regression_test.dart
```

真机在浅深色及 100% / 200% 字号下核对可读性、焦点和触达。

## 实施与验证证据

[018 同作品实测](./evidence/018-device.md)记录 360×700dp 独立详情：相同媒体的首条音轨比已有 1.12.0 正式包提前 66dp，完整露出由两次相同滑动减为一次。下文长说明的旧距离仍只是早期推算。在线详情部分成功的修正见 [018 A](018-review-followup.md)。

- `lib/src/screens/{work_detail_screen,online_work_detail_screen}.dart`：保留封面、标题及翻译，主要播放按钮在已有操作之前；文件区先于路径、评论、销量和说明。保持原文件树 key、字幕预览/导入、下载/本地版、RJ 补录及错误重试入口。汇总只报告实际音轨匹配，不以字幕文件数推算覆盖率；未知时长和评分省略。匹配表示路径关联，不等于已解码每份字幕。原播放范围和起播索引不变。
- `lib/src/widgets/detail_play_handoff.dart`：保留头区；用可见视口的滚动坐标计算正文按钮底边，仅切换两个播放位置的反馈。顶栏固定留槽；正文完全滚过上边界后才移交，滚回即恢复，隐藏操作不响应焦点、点击或读屏。
- `test/work_detail_lifecycle_test.dart`：实际本地和在线页面覆盖按钮临界点（双向）、窗口变宽、20 次离屏重入、音轨队列及部分/完整字幕匹配。375×740 widget 样本首文件偏移为 587dp（100%）/ 783dp（200%）；将同一实际渲染的 35 行说明移回文件前，保守推算至少 1217dp / 3303dp（不是旧构建截图或实测）。

```bash
source tool/dev-env.sh && flutter test --no-pub test/work_detail_lifecycle_test.dart test/local_file_tree_deep_browse_test.dart test/browse_refresh_regression_test.dart test/browse_polish_test.dart test/hotfix_layout_test.dart --reporter expanded > /tmp/rlplayer-007-008-tests.log 2>&1
source tool/dev-env.sh && bash tool/analyze.sh --no-fatal-infos --no-pub > /tmp/rlplayer-007-analyze.log 2>&1
```

联合检查 40 项通过、退出码 0；分析退出码 0，0 error / warning，188 条 info。首次联合检查因 widget 样本中 630dp 的说明没有超过 676dp 视口而失败，资源未收尾导致同文件后续 SQLite 初始化失败；按样本的实际内容高度修正断言后通过。首次日志：`/tmp/rlplayer-007-008-tests-initial.log`。无设备截图：Android/macOS 实际字体、焦点、读屏及操作触达待验收。未改版本、依赖或发布产物。
