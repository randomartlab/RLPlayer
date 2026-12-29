# 013 · 沉浸模式只隐藏控制层

P1 · M05 · MEDIUM · 状态切换 · 自动验证通过，待实机

基线 main / 098b797 + 当前工作区；依赖：005、009。

## 问题与依据

lib/src/screens/audio_player_screen.dart:147：`if (_immersive) {`

整页切换可能重建封面，沉浸封面自身还有翻页点击处理。

## 目标与开发步骤

1. 保留单个 Scaffold 和封面实例，用 Stack 分离控制层；进入时控制层 140ms 淡出，恢复 180ms 淡入，均 Cubic(0.23,1,0.32,1)。保持封面比例、居中及隐私保护，隐藏层不参与焦点、语义或点击。
2. 沉浸时封面和空白点击统一退出，屏蔽内部翻页竞争；返回先退出沉浸。保留长按，提供可访问“进入沉浸模式”动作。恢复 PageView 原页，不重新加载音轨。

## 边界

沿用 _immersive 和现有 PageController；减少动态时直接切换。 不新增依赖。若代码已变，先核对现行入口和测试契约再迁移。

## 验收

长按后点封面中心、边缘和系统返回分别只退出一次；旋转、来回切换、换曲都不触发误翻页或重复 Hero。

在下列回归集补齐对应交互用例后，从项目根运行，要求全部通过：

```bash
source tool/dev-env.sh && flutter test test/hotfix_layout_test.dart test/privacy_mode_test.dart
```

真机按正常速度操作，再以 0.1 倍回放检查起止帧和中途反向。开启 MediaQuery.disableAnimations 后自定义动画直接到终态，保留文字、颜色及选中反馈。

## 实施与验证证据

- `lib/src/screens/audio_player_screen.dart`：单个 Scaffold；同一封面/Hero、歌词和 PageController 跨布局复用。控制层独立 140ms 淡出 / 180ms 淡入，反向从当前透明度继续；进入即切断点击、焦点和语义。长按或具名按钮进入，封面或背景点击退出，首次返回只退出沉浸。窄栏保留上一首／播放／下一首，±10 秒移入可横向滚动的辅助操作带；不改队列。
- `test/audio_immersive_test.dart`：覆盖中心／边缘／背景退出、连续反向的中间帧、焦点／语义、歌词页保留、旋转和换曲后封面、首次和再次返回，以及 360×700、700×360、400×350 在 200% 字号下的操作。`test/motion_behavior_test.dart` 改用实际可点击封面验证原翻页路径。

```bash
source tool/dev-env.sh
flutter test --no-pub --timeout 15s test/audio_immersive_test.dart test/motion_behavior_test.dart --reporter expanded >/tmp/rlplayer-013-focus.log 2>&1
flutter test --no-pub test/my_groups_test.dart test/audio_immersive_test.dart test/hotfix_layout_test.dart test/privacy_mode_test.dart test/visual_design_test.dart test/motion_behavior_test.dart test/lyric_follow_test.dart --reporter expanded >/tmp/rlplayer-011-013-tests.log 2>&1
```

专项 13 项通过、退出码 0。早期 011/013 联合运行 45 项通过、6 项失败（均在 011 的 `my_groups_test.dart`），退出码 1；最初超时日志为 `/tmp/rlplayer-011-013-initial.log`。

017 的[跨页记录](./evidence/final-verification.md)保留了 +140、+3 和 181 info；准备清单 29 文件，留存命令 23 文件。018 的[冻结复验](./evidence/018-verification.md)按仓库清单执行，包含 `my_groups_test.dart` 与沉浸回归，两个文件均通过。设备覆盖和待验范围见 [018 设备记录](./evidence/018-device.md)。
