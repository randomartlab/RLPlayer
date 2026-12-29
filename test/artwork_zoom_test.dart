import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/widgets/player/artwork_zoom.dart';

void main() {
  const slot = Size(320, 240);
  const center = Offset(160, 120);

  ArtworkZoomController make({double? aspect}) {
    final c = ArtworkZoomController();
    c.setSlotSize(slot);
    if (aspect != null) c.setContentAspect(aspect);
    return c;
  }

  void pinch(
    ArtworkZoomController c, {
    Offset focal = center,
    required double scale,
  }) {
    c.beginGesture(slotSize: slot, focal: focal);
    c.updateGesture(focal: focal, gestureScale: scale);
  }

  test('初始为原大，单指平移无效', () {
    final c = make(aspect: 1.0);
    expect(c.value.isZoomed, isFalse);
    c.panBy(const Offset(50, 50));
    expect(c.value, ArtworkZoomView.identity);
  });

  test('围绕中心张开 3 倍：无平移', () {
    final c = make(aspect: 1.0);
    pinch(c, scale: 3.0);
    expect(c.value.scale, closeTo(3.0, 1e-9));
    expect(c.value.offset, Offset.zero);
  });

  test('偏离中心的捏合把焦点下的内容点留在原地', () {
    final c = make(aspect: 1.0);
    // 中心右侧 20px 处放大 2 倍：内容点 p=(20,0) → t = 20 - 2*20 = -20。
    const focal = Offset(180, 120);
    pinch(c, focal: focal, scale: 2.0);
    expect(c.value.scale, closeTo(2.0, 1e-9));
    expect(c.value.offset.dx, closeTo(-20.0, 1e-9));
    expect(c.value.offset.dy, closeTo(0.0, 1e-9));
  });

  test('平移被内容边界夹住：正方形内容在宽槽里左右各留 80、上下各留 120', () {
    final c = make(aspect: 1.0); // 内容 240×240，槽 320×240
    pinch(c, scale: 2.0); // 放大后 480×480
    c.panBy(const Offset(1000, 1000));
    expect(c.value.offset, const Offset(80, 120));
    c.panBy(const Offset(-5000, -5000));
    expect(c.value.offset, const Offset(-80, -120));
    c.panBy(const Offset(30, -30));
    expect(c.value.offset, const Offset(-50, -120)); // 纵向已在下边界，再加不动
  });

  test('盖不满的轴固定居中：竖图放大到 2 倍前宽度不能拖动', () {
    final c = make(aspect: 0.75); // 内容 180×240
    pinch(c, scale: 1.5); // 270×360：宽 < 320，高 > 240
    c.panBy(const Offset(500, 1000));
    expect(c.value.offset.dx, 0);
    expect(c.value.offset.dy, 60); // (360-240)/2
    // 从 1.5 倍继续张到 2 倍：360×480，宽高都盖过槽位。
    c.beginGesture(slotSize: slot, focal: center);
    c.updateGesture(focal: center, gestureScale: 2.0 / 1.5);
    expect(c.value.scale, closeTo(2.0, 1e-9));
    c.panBy(const Offset(500, 0));
    expect(c.value.offset.dx, 20); // (360-320)/2
  });

  test('缩回 1 倍归位，重新张开从 1 倍连续放大', () {
    final c = make(aspect: 1.0);
    c.beginGesture(slotSize: slot, focal: center);
    c.updateGesture(focal: center, gestureScale: 2.0);
    expect(c.value.scale, closeTo(2.0, 1e-9));
    c.updateGesture(focal: center, gestureScale: 0.4); // 2×0.4 < 1
    expect(c.value, ArtworkZoomView.identity);
    // 同一手势继续：累计倍数 0.5，相对「归位那一刻的 0.4」放大 1.25 倍。
    c.updateGesture(focal: center, gestureScale: 0.5);
    expect(c.value.scale, closeTo(1.25, 1e-9));
  });

  test('超过 4 倍封顶，回落立即响应', () {
    final c = make(aspect: 1.0);
    c.beginGesture(slotSize: slot, focal: center);
    c.updateGesture(focal: center, gestureScale: 10.0);
    expect(c.value.scale, ArtworkZoomController.maxScale);
    c.updateGesture(focal: center, gestureScale: 5.0); // 4 × 5/10
    expect(c.value.scale, closeTo(2.0, 1e-9));
  });

  test('迟到解析出的宽高比会重新夹紧当前位置', () {
    final c = make(); // 默认 4:3 → 内容铺满 320×240
    pinch(c, scale: 2.0); // 640×480
    c.panBy(const Offset(1000, 1000));
    expect(c.value.offset, const Offset(160, 120));
    c.setContentAspect(1.0); // 实际是方图：内容 240×240 → 放大后 480×480
    expect(c.value.offset, const Offset(80, 120));
  });

  test('槽位尺寸变化按比例换算平移', () {
    final c = make(aspect: 1.0);
    pinch(c, scale: 2.0);
    c.panBy(const Offset(-60, 60));
    expect(c.value.offset, const Offset(-60, 60));
    c.setSlotSize(const Size(640, 480));
    expect(c.value.offset, const Offset(-120, 120));
    expect(c.value.scale, closeTo(2.0, 1e-9));
  });

  test('reset 回原大', () {
    final c = make(aspect: 1.0);
    pinch(c, scale: 2.0);
    c.panBy(const Offset(30, 30));
    expect(c.value.isZoomed, isTrue);
    c.reset();
    expect(c.value, ArtworkZoomView.identity);
    c.reset(); // 幂等
    expect(c.value, ArtworkZoomView.identity);
  });
}
