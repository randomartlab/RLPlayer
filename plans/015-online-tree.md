# 015 · 在线与本地文件浏览对齐

P2 · V09 · MEDIUM · 跨来源一致性 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：006、007。

## 问题与依据

lib/src/screens/online_work_detail_screen.dart:1157：`final indent = widget.depth.clamp(0, 4) * 16.0;`

在线递归树与本地深层导航差异大，直接转换成本地 FileNode 会丢在线身份。

## 目标与开发步骤

1. 在独立批次从 lib/src/widgets/file_tree_view.dart 抽出纯展示的工具栏、面包屑和目录行，保留数据适配层。在线用原 filePaths 和节点身份，目录状态按作品隔离，刷新失效回最近祖先。
2. 在线显式选用 WorkFileRow.dense，默认值仍 false；统一深度 ≥4 默认逐层、树形最多 6×12dp、深层徽标、双行标题。沿用 160ms Cubic(0.23,1,0.32,1) 箭头反馈；无可靠队列能力不展示目录播放。

## 边界

在线下载、鉴权、预览、字幕、翻译、播放顺序全部沿用原回调，不复用本地磁盘队列。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

补在线同名分支、缺路径、已下载和流式节点对照；两模式点同一行必须得到相同在线资源，切换作品清空旧路径。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/tree_and_editions_test.dart test/file_browser_diagnostics_test.dart test/local_file_tree_deep_browse_test.dart test/browse_refresh_regression_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 实施与验证证据

[018 A/B](018-review-followup.md)补齐部分元数据失败、失效请求及本地非音频替代源的回归与修正。完整应用在回环镜像部分失败时仍能从文件树播放指定音轨，证据见 [018 设备记录](./evidence/018-device.md)。

- `lib/src/widgets/{file_tree_controls,file_tree_view}.dart`：共享模式栏、面包屑、目录行和深度引导；本地保留 `FileNode`、独立目录播放热区和原有队列。`lib/src/screens/online_work_detail_screen.dart` 的 `_OnlineFileTreeState` 保留原 `OnlineFileNode`，深度 ≥4 默认逐层，刷新回最近存活祖先，作品切换清空目录状态。在线显式使用紧凑文件行，不提供目录播放。
- `lib/src/services/{online_file_paths,online_playback}.dart`：浏览可显示无合法资源路径的节点，不把展示键当路径；严格下载验证保持不变。`_playFrom` 按安全原路径在最终可播队列中查索引，失效不改播下一条；整部播放和自然排序不变。
- `test/online_tree_browse_test.dart`：实际在线详情验证树形／逐层、同名分支、本地下载与流播、队列省略无效音轨、非法路径无动作、深目录刷新回退、空目录和换作品。保留 006 的本地回归。

```bash
source tool/dev-env.sh
flutter test --no-pub test/tree_and_editions_test.dart test/file_browser_diagnostics_test.dart test/local_file_tree_deep_browse_test.dart test/browse_refresh_regression_test.dart test/online_tree_browse_test.dart test/work_detail_lifecycle_test.dart test/download_library_test.dart --reporter expanded >/tmp/rlplayer-015-tests.log 2>&1
bash tool/analyze.sh --no-fatal-infos --no-pub >/tmp/rlplayer-015-analyze.log 2>&1
```

36 项通过，退出码 0；分析退出码 0，无 error / warning，183 条 info。测试覆盖 Flutter 布局和回调；未运行真机触控、TalkBack、慢速回放或真实鉴权网络。未改版本、依赖或发版产物。
