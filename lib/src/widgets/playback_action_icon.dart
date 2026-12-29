import 'package:flutter/material.dart';

import '../utils/ui_tokens.dart';

/// 014：统一播放/暂停形变图标（AnimatedIcons.play_pause）。
///
/// 职责边界：只渲染形变动画；不持有动作、不建语义节点、不读 provider
/// ——语义（下一动作「播放/暂停」）与回调由既有按钮拥有，点击时它们
/// 读取真实 provider，不做乐观切换。
///
/// 动画设计（避免 CurvedAnimation 反向不连续）：
/// - 单一 controller，进度 0(播放形)→1(暂停形)，直接交给 AnimatedIcon
///   绘制（paint 不需要逐帧 widget 重建）。
/// - 目标变化时采样当前相位并 `animateTo` 目标，时长按剩余相位比例
///   缩放（上限 UiMotion.feedback≈160ms）——正反向同一 API，无反向
///   曲线跳变；快速连点持续重定向（retarget），不丢拍。
/// - reduce motion 实时复查（didChangeDependencies）：直接置端点；
///   首次挂载即端点，无入场动画。
class PlaybackActionIcon extends StatefulWidget {
  const PlaybackActionIcon({
    super.key,
    required this.playing,
    this.size = 24,
    this.color,
  });

  /// 目标状态：true = 暂停形（正在播放，下一动作是暂停）。
  final bool playing;
  final double size;
  final Color? color;

  @override
  State<PlaybackActionIcon> createState() => _PlaybackActionIconState();
}

class _PlaybackActionIconState extends State<PlaybackActionIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: UiMotion.feedback,
    value: widget.playing ? 1.0 : 0.0,
  );

  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce != _reduceMotion) {
      _reduceMotion = reduce;
      // 切换到减少动态：立即落到当前目标端点。
      if (reduce) _controller.value = widget.playing ? 1.0 : 0.0;
    }
  }

  @override
  void didUpdateWidget(PlaybackActionIcon old) {
    super.didUpdateWidget(old);
    if (old.playing == widget.playing) return;
    final target = widget.playing ? 1.0 : 0.0;
    if (_reduceMotion || MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      _controller.value = target;
      return;
    }
    // 从当前相位重定向：时长只随剩余相位比例缩放。
    final remaining = (target - _controller.value).abs().clamp(0.0, 1.0);
    _controller.animateTo(
      target,
      duration: Duration(
        milliseconds: (UiMotion.feedback.inMilliseconds * remaining).ceil(),
      ),
      curve: UiMotion.entryCurve,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // AnimatedIcon paints at its own origin even in a larger, tight box.
    return Center(
      widthFactor: 1,
      heightFactor: 1,
      child: AnimatedIcon(
        progress: _controller,
        icon: AnimatedIcons.play_pause,
        size: widget.size,
        color: widget.color,
      ),
    );
  }
}
