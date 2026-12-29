import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kiko_local/src/services/cover_blur.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 防社死（T-H02 / T-H03）：四项组合语义 + 封面真高斯模糊。
///
/// 这里测的是**生效条件**，因为出问题的方式是"用户以为开了其实没生效"
/// 和"以为关了其实还糊着"——都属于只能靠装机发现的一类。
void main() {
  // store 是单例且构造即读盘：没有 binding 时 SharedPreferences.getInstance
  // 直接抛「Binding has not yet been initialized」。
  TestWidgetsFlutterBinding.ensureInitialized();

  group('总开关压制子项', () {
    test('关总开关时封面不糊、标题不换，哪怕子项都勾着', () {
      const s = PrivacyModeSettings(
        enabled: false,
        blurCover: true,
        maskTitle: true,
        customTitle: '播客',
      );
      expect(s.coverShouldBlur, isFalse);
      expect(s.titleOverride(), isNull);
      expect(s.hidesArtist, isFalse);
    });

    test('开总开关 + 勾模糊 → 封面糊', () {
      const s = PrivacyModeSettings(enabled: true, blurCover: true);
      expect(s.coverShouldBlur, isTrue);
    });

    test('开总开关但取消模糊 → 不糊（子项单独可控）', () {
      const s = PrivacyModeSettings(enabled: true, blurCover: false);
      expect(s.coverShouldBlur, isFalse);
    });
  });

  group('标题与艺术家一起处理', () {
    test('只勾标题替换时艺术家一起隐（露社团名等于没防）', () {
      const s = PrivacyModeSettings(enabled: true, maskTitle: true);
      expect(s.titleOverride(), PrivacyModeSettings.defaultTitle);
      expect(s.hidesArtist, isTrue);
    });

    test('没勾替换时标题与艺术家都原样', () {
      const s = PrivacyModeSettings(enabled: true, maskTitle: false);
      expect(s.titleOverride(), isNull);
      expect(s.hidesArtist, isFalse);
    });

    test('自定义标题空或全空格 → 回落默认「音频」', () {
      expect(
        const PrivacyModeSettings(
          enabled: true,
          maskTitle: true,
          customTitle: '   ',
        ).titleOverride(),
        PrivacyModeSettings.defaultTitle,
      );
      expect(
        const PrivacyModeSettings(
          enabled: true,
          maskTitle: true,
          customTitle: '白噪音',
        ).titleOverride(),
        '白噪音',
      );
    });
  });

  group('store 状态机', () {
    // 单例跨用例共享，且 setMockInitialValues 会重置整个 mock 存储：
    // 每个用例开头清一次，否则前一个用例写的值会决定后一个的起点。
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      PrivacyModeStore.instance.debugReset();
    });

    test('未设过时总开关是关的（防社死要显式开）', () async {
      final store = PrivacyModeStore.instance;
      store.debugReset();
      await store.reloadForTest();
      expect(store.current.enabled, isFalse);
    });

    test('setEnabled 会 notifyListeners（通知栏靠这个重发）', () async {
      final store = PrivacyModeStore.instance;
      store.debugReset();
      await store.reloadForTest();
      var notified = 0;
      void count() => notified++;
      store.addListener(count);
      try {
        await store.setEnabled(true);
        expect(notified, greaterThanOrEqualTo(1));
        expect(store.current.enabled, isTrue);
      } finally {
        store.removeListener(count);
      }
    });

    test('resetTitle 只动标题，不碰总开关与模糊', () async {
      final store = PrivacyModeStore.instance;
      store.debugReset();
      await store.reloadForTest();
      await store.setEnabled(true);
      await store.setBlurCover(false);
      await store.setCustomTitle('随手起的名字');
      await store.resetTitle();
      expect(store.current.customTitle, PrivacyModeSettings.defaultTitle);
      expect(store.current.enabled, isTrue, reason: '其它三项没被顺带改掉');
      expect(store.current.blurCover, isFalse);
    });

    test('改完落盘：新 store 实例读得到', () async {
      await PrivacyModeStore.instance.setEnabled(true);
      await PrivacyModeStore.instance.setCustomTitle('下雨声');
      PrivacyModeStore.instance.debugReset();
      await PrivacyModeStore.instance.reloadForTest();
      expect(PrivacyModeStore.instance.current.enabled, isTrue);
      expect(PrivacyModeStore.instance.current.customTitle, '下雨声');
    });
  });

  group('封面真高斯模糊', () {
    /// 造一张左右两半分明的小图：模糊后边界必须消失。
    Uint8List halfContrastPng({int size = 64}) {
      final image = img.Image(width: size, height: size);
      for (var y = 0; y < size; y++) {
        for (var x = 0; x < size; x++) {
          image.setPixelRgb(x, y, x < size ~/ 2 ? 255 : 0, 0, 0);
        }
      }
      return Uint8List.fromList(img.encodePng(image));
    }

    test('边界被抹平（内容真的糊了，不是原图返回）', () {
      final bytes = halfContrastPng();
      final out = CoverBlur.blurBytesForTest(bytes, maxEdge: 64, radius: 12)!;
      final blurred = img.decodeImage(out)!;
      // 未模糊时边界两侧的灰度是 255 与 0；糊过之后边界附近应出现中间值。
      final mid = blurred.getPixel(
        (blurred.width ~/ 2) - 2,
        blurred.height ~/ 2,
      );
      final midRight = blurred.getPixel(
        (blurred.width ~/ 2) + 2,
        blurred.height ~/ 2,
      );
      expect(mid.r, greaterThan(10), reason: '黑侧被白侧渗亮');
      expect(midRight.r, lessThan(245), reason: '白侧被黑侧拖暗');
    });

    test('先缩边再模糊：长边不超过上限', () {
      final bytes = halfContrastPng(size: 200);
      final out = CoverBlur.blurBytesForTest(bytes, maxEdge: 60, radius: 8)!;
      final image = img.decodeImage(out)!;
      expect(image.width <= 60, isTrue);
      expect(image.height <= 60, isTrue);
      // 方图缩边后仍保持等比（不拉伸变形）。
      expect((image.width - image.height).abs() <= 1, isTrue);
    });

    test('垃圾字节返回 null，不抛异常', () {
      expect(
        CoverBlur.blurBytesForTest(
          Uint8List.fromList(List.filled(32, 7)),
          maxEdge: 64,
          radius: 8,
        ),
        isNull,
      );
    });

    test('空字节返回 null（调用方据此不挂封面）', () {
      expect(
        CoverBlur.blurBytesForTest(Uint8List(0), maxEdge: 64, radius: 8),
        isNull,
      );
    });
  });
}
