import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// 画面舞台当前图片的缩放视图：围绕槽位中心的放大倍数与平移。
@immutable
class ArtworkZoomView {
  const ArtworkZoomView({this.scale = 1.0, this.offset = Offset.zero});

  /// 相对原图的放大倍数，最小 1.0。
  final double scale;

  /// 放大后的画面相对槽位中心的平移（逻辑像素），已夹在边界内。
  final Offset offset;

  bool get isZoomed => scale > 1.0001;

  static const ArtworkZoomView identity = ArtworkZoomView();

  @override
  bool operator ==(Object other) =>
      other is ArtworkZoomView &&
      other.scale == scale &&
      other.offset == offset;

  @override
  int get hashCode => Object.hash(scale, offset);

  @override
  String toString() => 'ArtworkZoomView(scale: $scale, offset: $offset)';
}

/// 画面舞台的双指缩放状态机：只管数值，不碰 Widget。
///
/// 坐标约定：槽位左上角为原点；[ArtworkZoomView.offset] 是放大后的画面
/// 相对槽位中心的平移。画面按 BoxFit.contain 后的实际内容尺寸算边界——
/// 放大后盖得住槽位的轴最多平移到内容边缘贴住槽位边缘；盖不满的轴固定
/// 居中，不会把图片拖到一边露出一块空槽。
class ArtworkZoomController extends ValueNotifier<ArtworkZoomView> {
  ArtworkZoomController() : super(ArtworkZoomView.identity);

  static const double maxScale = 4.0;

  Size _slot = Size.zero;
  double _aspect = 4 / 3;

  double _baseScale = 1.0;
  Offset _baseOffset = Offset.zero;
  Offset _baseFocal = Offset.zero;
  double _gestureAnchor = 1.0;

  Offset get _center => Offset(_slot.width / 2, _slot.height / 2);

  Size get _contentSize {
    if (_slot.isEmpty) return Size.zero;
    final aspect = _aspect.isFinite && _aspect > 0
        ? _aspect
        : _slot.width / _slot.height;
    return applyBoxFit(BoxFit.contain, Size(aspect, 1), _slot).destination;
  }

  /// 槽位尺寸变了（旋转、进出沉浸）：平移按比例换算并重新夹紧。
  void setSlotSize(Size size) {
    if (size == _slot || size.isEmpty) return;
    final prev = _slot;
    _slot = size;
    final v = value;
    if (!v.isZoomed) return;
    if (prev.isEmpty) {
      value = ArtworkZoomView.identity;
      return;
    }
    final moved = Offset(
      v.offset.dx * size.width / prev.width,
      v.offset.dy * size.height / prev.height,
    );
    value = ArtworkZoomView(scale: v.scale, offset: _clamp(moved, v.scale));
  }

  /// 当前页图片的宽高比（宽 / 高）。未知时按槽位比例当作铺满。
  void setContentAspect(double aspect) {
    if (!aspect.isFinite || aspect <= 0 || aspect == _aspect) return;
    _aspect = aspect;
    final v = value;
    if (v.isZoomed) {
      value = ArtworkZoomView(scale: v.scale, offset: _clamp(v.offset, v.scale));
    }
  }

  /// 一次双指手势开始（onScaleStart，pointerCount ≥ 2）。
  void beginGesture({
    required Size slotSize,
    required Offset focal,
    double? contentAspect,
  }) {
    if (!slotSize.isEmpty && slotSize != _slot) setSlotSize(slotSize);
    if (contentAspect != null && contentAspect.isFinite && contentAspect > 0) {
      _aspect = contentAspect;
    }
    _baseScale = value.scale;
    _baseOffset = value.offset;
    _baseFocal = focal - _center;
    _gestureAnchor = 1.0;
  }

  /// onScaleUpdate：识别器给的 [gestureScale] 是相对手势起点的倍数。
  void updateGesture({required Offset focal, required double gestureScale}) {
    if (_slot.isEmpty || !gestureScale.isFinite || gestureScale <= 0) return;
    final f = focal - _center;
    final raw = _baseScale * (gestureScale / _gestureAnchor);
    if (raw <= 1.0) {
      // 缩到原大：归位，并把此刻的手势位置当作新的 1 倍起点，再张开时
      // 从 1 倍连续放大，而不是等识别器的累计倍数回到 1 才有反应。
      if (value.isZoomed) value = ArtworkZoomView.identity;
      _baseScale = 1.0;
      _baseOffset = Offset.zero;
      _baseFocal = f;
      _gestureAnchor = gestureScale;
      return;
    }
    if (raw >= maxScale) {
      final offset = _clamp(
        f - (_baseFocal - _baseOffset) * (maxScale / _baseScale),
        maxScale,
      );
      value = ArtworkZoomView(scale: maxScale, offset: offset);
      _baseScale = maxScale;
      _baseOffset = offset;
      _baseFocal = f;
      _gestureAnchor = gestureScale;
      return;
    }
    // 捏合起点处的那一点内容始终留在手指下方：内容点
    // p = (f0 - t0) / s0，放大到 s 后 t = f - s * p。
    final ratio = raw / _baseScale;
    final offset = f - (_baseFocal - _baseOffset) * ratio;
    value = ArtworkZoomView(scale: raw, offset: _clamp(offset, raw));
  }

  /// 单指平移（只在已放大时生效）。
  void panBy(Offset delta) {
    final v = value;
    if (!v.isZoomed || delta == Offset.zero) return;
    value = ArtworkZoomView(scale: v.scale, offset: _clamp(v.offset + delta, v.scale));
  }

  /// 回到 1 倍、居中。
  void reset() {
    if (value.isZoomed) value = ArtworkZoomView.identity;
  }

  Offset _clamp(Offset t, double scale) {
    final slot = _slot;
    if (slot.isEmpty) return t;
    final content = _contentSize;
    final maxX = math.max(0.0, (scale * content.width - slot.width) / 2);
    final maxY = math.max(0.0, (scale * content.height - slot.height) / 2);
    return Offset(
      t.dx.clamp(-maxX, maxX).toDouble(),
      t.dy.clamp(-maxY, maxY).toDouble(),
    );
  }
}
