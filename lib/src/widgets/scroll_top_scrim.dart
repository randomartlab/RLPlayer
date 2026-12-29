import 'package:flutter/material.dart';

/// 顶栏滚动联动（T-D04）：滚动后在内容顶部显一条 hairline + 渐进遮罩。
///
/// 现状是"半做"：主题里 `scrolledUnderElevation: 1` 只给了极淡一层阴影，
/// 浅色主题下几乎看不见，滚到哪儿没有边界感。
///
/// 用 NotificationListener 抓冒泡上来的滚动通知，**不要求各页交出
/// ScrollController**：在线列表嵌在本页 body 里、自带 controller，
/// 想接进来就得把它一路传上来。一处包裹同时覆盖本地与在线两态。
///
/// 只认垂直方向：页内分类 chips 与视图切换是横向 ListView，它们的滚动
/// 通知同样会冒泡，不判 axis 就会出现"左右拖 chips，顶栏亮起来"。
class ScrollTopScrim extends StatefulWidget {
  const ScrollTopScrim({
    super.key,
    required this.child,
    this.startOffset = 8,
    this.fullOffset = 56,
    this.scrimHeight = 20,
  });

  final Widget child;

  /// 超过这个偏移才开始淡入（留余量避免弹性回弹就亮线）。
  final double startOffset;

  /// 到这个偏移完全不透明。
  final double fullOffset;
  final double scrimHeight;

  /// 偏移 → 不透明度（0..1）。抽出来便于单测。
  static double opacityFor(
    double pixels,
    double startOffset,
    double fullOffset,
  ) {
    final span = fullOffset - startOffset;
    if (span <= 0) return pixels > 0 ? 1 : 0;
    return ((pixels - startOffset) / span).clamp(0.0, 1.0);
  }

  @override
  State<ScrollTopScrim> createState() => _ScrollTopScrimState();
}

class _ScrollTopScrimState extends State<ScrollTopScrim> {
  double _t = 0;

  bool _onScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    final next = ScrollTopScrim.opacityFor(
      notification.metrics.pixels,
      widget.startOffset,
      widget.fullOffset,
    );
    // 只在肉眼可辨的变化上重建：滚动通知每帧都来，不设阈值会把整个 body
    // 子树按帧重建（列表里那是几百张卡片）。
    if ((next - _t).abs() < 0.02) return false;
    setState(() => _t = next);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: Stack(
        children: [
          widget.child,
          // 遮罩 + hairline 都不吃指针：它们压在列表首行上，吃掉点击会让
          // 第一张卡片点不动。
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: widget.scrimHeight,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      scheme.surface.withValues(alpha: 0.9 * _t),
                      scheme.surface.withValues(alpha: 0.0),
                    ],
                  ),
                ),
                child: const SizedBox.expand(),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: widget.scrimHeight,
            child: IgnorePointer(
              child: Container(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.7 * _t),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
