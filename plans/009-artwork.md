# 009 · 封面等待、失败和隐私

P1 · V08 · MEDIUM · 加载反馈 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：001、002。

## 问题与依据

lib/src/screens/audio_player_screen.dart:410：`placeholder: (context, url) => const SizedBox.shrink(),`

播放器等待时无内容；历史黑色样本不能直接判为加载失败。

## 目标与开发步骤

1. lib/src/widgets/enhanced_work_card.dart:242 使用 frameBuilder 区分首帧与同步命中；播放器复用 ArtworkPlaceholder。lib/src/widgets/work_detail_cover.dart:30 保留 Hero、固定比例和裁剪。等待用 surfaceContainerLow 音符占位，失败复用已有错误回退，不额外下载或提取主色。
2. 仅异步首帧以 120ms Cubic(0.23,1,0.32,1) 淡入，禁用图片库重复淡入；缓存命中与减少动态时立即显示。换曲清除旧帧。隐私判定先于图片解析，禁止明图、敏感标题或 Hero 飞行帧泄漏。

## 边界

保留封面缓存宽度、来源回退顺序和隐私模糊实现。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

模拟慢网、失败、缓存命中、连切曲目与隐私切换；首帧前后尺寸不变，无错图及明图闪现。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/cover_fallback_test.dart test/cover_scroll_regression_test.dart test/browse_polish_test.dart test/privacy_mode_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 实施与验证证据

[018 设备记录](./evidence/018-device.md)补充完整应用的受控封面延迟、隐私开启时的播放器封面与媒体元数据、关闭后的标题恢复；不替代公网慢网、锁屏和真机连续切图测试。

- `lib/src/widgets/{artwork_image,library_visuals,enhanced_work_card,work_detail_cover}.dart`、`lib/src/screens/{audio_player_screen,online_works_screen,online_work_detail_screen,work_detail_screen}.dart`：`ArtworkImage` 用同一个 `Image.frameBuilder` 处理等首帧和异步入场；首帧前稳定显示中性音符，异步只走一次 120ms 淡入，内存同步命中及减少动态直接显示。换图不沿用前图，保留本地文件→网络→错误占位的来源顺序。保护中的位图继续使用现有模糊；占位与封面编号在保护下不显示敏感文字。开启封面模糊时飞行层用无文字占位，飞行中切换也生效；不改变浏览页可搜索的作品标题。
- `lib/src/utils/cover_loading.dart`、`lib/src/screens/online_works_screen.dart`：画面解码随实测槽宽，预取用同类 `ResizeImage` 缓存键和对应网格宽度，不先解原图再缩图。在线详情及播放器保留原有解码上限规则。
- `test/artwork_first_frame_test.dart`：受控解码帧与像素采样验证初始占位、淡入进度、同步命中、减少动态、连续切源及迟到帧、失败回退、独立隐私选项。真实 `EnhancedWorkCard`/`WorkCover` 和 `WorkDetailCover` 验证损坏本地图回退、Hero 飞行期间隐私切换、返回后仍模糊及 4:3 边界；网络回退键用本地解码夹具填充，无外网请求。

```bash
source tool/dev-env.sh && flutter test --no-pub test/artwork_first_frame_test.dart test/cover_fallback_test.dart test/cover_scroll_regression_test.dart test/browse_polish_test.dart test/privacy_mode_test.dart test/work_detail_lifecycle_test.dart test/browse_refresh_regression_test.dart --reporter expanded > /tmp/rlplayer-009-tests.log 2>&1
source tool/dev-env.sh && bash tool/analyze.sh --no-fatal-infos --no-pub > /tmp/rlplayer-009-analyze.log 2>&1
```

最终 49 项通过，退出码 0；分析退出码 0，无 error / warning，187 条 info。当前证据为 widget 测试与隔离解码，不等同于原生屏幕验收；真机慢网、播放器实机连切与 0.1 倍录像仍待核对。未改版本或依赖，未安装或出包。
