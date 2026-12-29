import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/widgets/scroll_top_scrim.dart';

/// 顶栏遮罩的淡入曲线（T-D04）。
void main() {
  group('opacityFor', () {
    test('startOffset 之前完全不透明为 0（弹性回弹不该亮线）', () {
      expect(ScrollTopScrim.opacityFor(0, 8, 56), 0);
      expect(ScrollTopScrim.opacityFor(8, 8, 56), 0);
      expect(
        ScrollTopScrim.opacityFor(-12, 8, 56),
        0,
        reason: 'iOS 风格回弹会出现负偏移，不能算出负不透明度',
      );
    });

    test('线性淡入，fullOffset 处封顶 1', () {
      expect(ScrollTopScrim.opacityFor(32, 8, 56), closeTo(0.5, 0.001));
      expect(ScrollTopScrim.opacityFor(56, 8, 56), 1);
      expect(
        ScrollTopScrim.opacityFor(9999, 8, 56),
        1,
        reason: '超出上限必须夹住，否则颜色 alpha 会越界报错',
      );
    });

    test('区间退化（full<=start）时二选一，不出现除零', () {
      expect(ScrollTopScrim.opacityFor(0, 8, 8), 0);
      expect(ScrollTopScrim.opacityFor(1, 8, 8), 1);
      expect(
        ScrollTopScrim.opacityFor(10, 8, 2),
        1,
        reason: '配置反了也不能 NaN —— NaN 不透明度会让整块遮罩画不出来',
      );
    });
  });
}
