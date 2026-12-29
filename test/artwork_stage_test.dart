import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kiko_local/src/models/lyric.dart';
import 'package:kiko_local/src/providers/player_lyric_settings.dart';
import 'package:kiko_local/src/providers/ui_settings_provider.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/models/audio_features.dart';
import 'package:kiko_local/src/services/audio_motion_controller.dart';
import 'package:kiko_local/src/utils/artwork_pages.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/widgets/player/artwork_stage.dart';
import 'package:kiko_local/src/widgets/player/lyric_view.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

late Directory _dir;

String _png(String name) {
  final file = File('${_dir.path}/$name');
  file.writeAsBytesSync(img.encodePng(img.Image(width: 8, height: 8)));
  return file.path;
}

Widget _wrap(Widget child) => MultiProvider(
  providers: [
    ChangeNotifierProvider.value(value: PrivacyModeStore.instance),
    ChangeNotifierProvider(create: (_) => PlayerLyricSettingsProvider()),
    ChangeNotifierProvider(create: (_) => UiSettingsProvider()),
  ],
  child: MaterialApp(
    theme: AppTheme.lightTheme(null),
    home: Scaffold(body: Center(child: child)),
  ),
);

/// 画面舞台的变换层常驻（元素位置稳定，翻页器不被重建）；「静止」指它回到
/// 单位矩阵——与原图完全重合。
bool _pulseAtRest(WidgetTester tester) {
  final f = find.byKey(const ValueKey('artwork_stage_pulse'));
  if (f.evaluate().isEmpty) return true;
  final m = tester.widget<Transform>(f).transform;
  return m == Matrix4.identity();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  setUpAll(() {
    _dir = Directory.systemTemp.createTempSync('rl-artwork-stage-');
  });
  tearDownAll(() {
    if (_dir.existsSync()) _dir.deleteSync(recursive: true);
  });

  testWidgets('四个画面页可左右滑动，末张停住不回卷，圆点可点跳转', (tester) async {
    final pages = [
      for (final name in ['a.png', 'b.png', 'c.png', 'd.png'])
        ArtworkPage.file(_png(name), isCover: name == 'a.png'),
    ];
    var changed = 0;
    int? lastIndex;
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 400,
          child: ArtworkStage(
            pages: pages,
            lyricController: LyricController(),
            onPageChanged: (i) {
              changed++;
              lastIndex = i;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pager = find.byKey(const ValueKey('artwork_stage_pager'));
    expect(tester.getSize(pager).width, 320);
    expect(find.bySemanticsLabel('第 1 张，共 4 张'), findsOneWidget);

    await tester.fling(pager, const Offset(-260, 0), 1200);
    await tester.pumpAndSettle();
    expect(lastIndex, 1);
    expect(find.bySemanticsLabel('第 2 张，共 4 张'), findsOneWidget);

    await tester.fling(pager, const Offset(260, 0), 1200);
    await tester.pumpAndSettle();
    expect(lastIndex, 0);

    // 在第一张继续右滑：停在第一张。
    await tester.fling(pager, const Offset(260, 0), 1200);
    await tester.pumpAndSettle();
    expect(lastIndex, 0, reason: '首张右滑不得回卷或跳到别的页');

    // 一路滑到末张，再多滑一次仍停在末张。
    for (var i = 0; i < 4; i++) {
      await tester.fling(pager, const Offset(-260, 0), 1200);
      await tester.pumpAndSettle();
    }
    expect(lastIndex, 3);
    expect(find.bySemanticsLabel('第 4 张，共 4 张'), findsOneWidget);

    // 点圆点直接跳回第一张。
    await tester.tap(find.bySemanticsLabel('第 1 张，共 4 张'));
    await tester.pumpAndSettle();
    expect(lastIndex, 0);
    expect(changed, greaterThan(0));
  });

  testWidgets('只有一页时不显示圆点，也不响应水平滑动', (tester) async {
    final pages = [ArtworkPage.file(_png('solo.png'), isCover: true)];
    int? lastIndex;
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 400,
          child: ArtworkStage(
            pages: pages,
            lyricController: LyricController(),
            onPageChanged: (i) => lastIndex = i,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('第 1 张，共 1 张'), findsNothing);
    await tester.fling(
      find.byKey(const ValueKey('artwork_stage_pager')),
      const Offset(-260, 0),
      1200,
    );
    await tester.pumpAndSettle();
    expect(lastIndex, isNull);
  });

  testWidgets('叠加歌词只显示当前句：无当前句留空、不回落 ♪ 或专辑名', (tester) async {
    final controller = LyricController()
      ..lyrics = Lyrics.parse('[00:01.00]第一句歌词\n[00:03.00]第二句歌词');
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 300,
          child: ArtworkStage(
            pages: [ArtworkPage.file(_png('lyric.png'), isCover: true)],
            lyricController: controller,
            fallbackLabel: 'RJ000000',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第一句歌词'), findsNothing);
    expect(find.text('♪'), findsNothing);
    expect(find.text('RJ000000'), findsNothing);

    controller.locateTo(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('第一句歌词'), findsOneWidget);

    controller.locateTo(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('第二句歌词'), findsOneWidget);
    expect(find.text('第一句歌词'), findsNothing);

    // 回到首句之前（行间空隙）：整条留空。
    controller.locateTo(Duration.zero);
    await tester.pumpAndSettle();
    expect(find.text('第二句歌词'), findsNothing);
    expect(find.text('♪'), findsNothing);
  });

  testWidgets('隐私模式打开时叠加歌词整条隐藏', (tester) async {
    final controller = LyricController()
      ..lyrics = Lyrics.parse('[00:01.00]敏感歌词')
      ..locateTo(const Duration(seconds: 2));
    final privacy = PrivacyModeStore.instance;
    await privacy.setEnabled(false);
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 300,
          child: ArtworkStage(
            pages: [ArtworkPage.file(_png('privacy.png'), isCover: true)],
            lyricController: controller,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('敏感歌词'), findsOneWidget);

    await privacy.setEnabled(true);
    await tester.pumpAndSettle();
    expect(find.text('敏感歌词'), findsNothing);

    await privacy.setEnabled(false);
    await tester.pumpAndSettle();
    expect(find.text('敏感歌词'), findsOneWidget);
  });

  testWidgets('播放中换当前句时画面轻颤一下，随后归位；同句不重复动', (tester) async {
    final controller = LyricController()
      ..lyrics = Lyrics.parse('[00:01.00]第一句\n[00:03.00]第二句')
      ..locateTo(const Duration(seconds: 2));
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 300,
          child: ArtworkStage(
            pages: [ArtworkPage.file(_png('pulse.png'), isCover: true)],
            lyricController: controller,
            playing: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    const pulseKey = ValueKey('artwork_stage_pulse');
    expect(_pulseAtRest(tester), isTrue, reason: '静止时变换层是单位矩阵');

    controller.locateTo(const Duration(seconds: 4));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    expect(find.byKey(pulseKey), findsOneWidget);
    final transform = tester.widget<Transform>(find.byKey(pulseKey));
    expect(transform.transform.getTranslation().x.abs(), greaterThan(0.05));

    await tester.pumpAndSettle();
    expect(_pulseAtRest(tester), isTrue, reason: '半秒后回弹到静止');
    expect(find.byKey(const ValueKey('artwork_stage_pager')), findsOneWidget);

    controller.locateTo(const Duration(seconds: 4, milliseconds: 300));
    await tester.pump();
    expect(_pulseAtRest(tester), isTrue, reason: '同一句内的时间推进不该反复颤抖');
  });

  testWidgets('暂停状态下换当前句，画面不动', (tester) async {
    final controller = LyricController()
      ..lyrics = Lyrics.parse('[00:01.00]第一句\n[00:03.00]第二句')
      ..locateTo(const Duration(seconds: 2));
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 300,
          child: ArtworkStage(
            pages: [ArtworkPage.file(_png('paused.png'), isCover: true)],
            lyricController: controller,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.locateTo(const Duration(seconds: 4));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    expect(_pulseAtRest(tester), isTrue, reason: '暂停时画面不动');
  });

  testWidgets('PCM 鼓点驱动画面放大，安静帧不触发，衰减后回到静止', (tester) async {
    final motion = AudioMotionController.instance;
    var now = 0;
    motion.director.clockForTest = () => now;
    motion.debugConfigure(enabled: true, presetId: 'heart');
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 300,
          child: ArtworkStage(
            pages: [ArtworkPage.file(_png('spectrum.png'), isCover: true)],
            lyricController: LyricController(),
            playing: true,
          ),
        ),
      ),
    );
    await tester.pump();
    const pulseKey = ValueKey('artwork_stage_pulse');
    expect(_pulseAtRest(tester), isTrue, reason: '没有鼓点时保持静止');

    List<double> flat(double db) => List<double>.filled(24, db);
    // 低于响度门槛的持续轻音：即使有轻微起伏也不该动。
    for (var i = 0; i < 20; i++) {
      motion.debugFeed(AudioFeatures(
        rmsDb: -45,
        bands: flat(i.isEven ? -70 : -66),
        balance: 0,
        tUs: i * 20000,
        seq: i + 1,
      ));
    }
    await tester.pump();
    expect(_pulseAtRest(tester), isTrue, reason: '低于 -33.5 dBFS 不触发');

    // 低频先有基线，再突然抬高：形成一次真正的起音。
    motion.debugFeed(AudioFeatures(
      rmsDb: -24,
      bands: flat(-72),
      balance: 0,
      tUs: 20 * 20000,
      seq: 21,
    ));
    final loud = flat(-72);
    for (var i = 0; i < 5; i++) {
      loud[i] = 0;
    }
    motion.debugFeed(AudioFeatures(
      rmsDb: -14,
      bands: loud,
      balance: 0.2,
      tUs: 21 * 20000,
      seq: 22,
    ));
    now = 30000;
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byKey(pulseKey), findsOneWidget);
    expect(_pulseAtRest(tester), isFalse);
    final transform = tester.widget<Transform>(find.byKey(pulseKey));
    expect(transform.transform.getMaxScaleOnAxis(), greaterThan(1.0));

    now = 2500000;
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump();
    expect(_pulseAtRest(tester), isTrue, reason: '鼓点衰减完后回到静止');

    motion.debugReset();
    motion.debugStop();
  });

  testWidgets('滑到插画后触发律动/衰减都不跳回封面', (tester) async {
    final motion = AudioMotionController.instance;
    var now = 0;
    motion.director.clockForTest = () => now;
    motion.debugConfigure(enabled: true, presetId: 'heart');
    final pages = [
      for (final name in ['m0.png', 'm1.png', 'm2.png'])
        ArtworkPage.file(_png(name), isCover: name == 'm0.png'),
    ];
    int? lastIndex;
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 400,
          child: ArtworkStage(
            pages: pages,
            lyricController: LyricController(),
            playing: true,
            onPageChanged: (i) => lastIndex = i,
          ),
        ),
      ),
    );
    await tester.pump();
    final pager = find.byKey(const ValueKey('artwork_stage_pager'));
    await tester.fling(pager, const Offset(-260, 0), 1200);
    await tester.pumpAndSettle();
    expect(lastIndex, 1);
    PageController controller() =>
        tester.widget<PageView>(pager).controller!;
    expect(controller().page, closeTo(1.0, 0.01));

    List<double> flat(double db) => List<double>.filled(24, db);
    motion.debugFeed(AudioFeatures(
      rmsDb: -24,
      bands: flat(-72),
      balance: 0,
      tUs: 0,
      seq: 1,
    ));
    final loud = flat(-72);
    for (var i = 0; i < 5; i++) {
      loud[i] = 0;
    }
    motion.debugFeed(AudioFeatures(
      rmsDb: -14,
      bands: loud,
      balance: 0.2,
      tUs: 20000,
      seq: 2,
    ));
    now = 30000;
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byKey(const ValueKey('artwork_stage_pulse')), findsOneWidget);
    expect(controller().page, closeTo(1.0, 0.01), reason: '触发律动不能重建翻页器');
    expect(find.bySemanticsLabel('第 2 张，共 3 张'), findsOneWidget);

    final idBefore = tester.element(pager).widget;
    now = 2500000;
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump();
    expect(controller().page, closeTo(1.0, 0.01), reason: '律动衰减回静止也不能跳回封面');
    expect(lastIndex, 1);
    expect(identical(tester.element(pager).widget, idBefore), isTrue,
        reason: '同一页元素应被保留，不重建 PageView');

    motion.debugReset();
    motion.debugStop();
  });

  // ── 双指缩放 ──────────────────────────────────────────────────────────

  double zoomScale(WidgetTester tester, int index) => tester
      .widget<Transform>(find.byKey(ValueKey('artwork_stage_zoom_$index')))
      .transform
      .getMaxScaleOnAxis();

  Offset zoomOffset(WidgetTester tester, int index) {
    final t = tester
        .widget<Transform>(find.byKey(ValueKey('artwork_stage_zoom_$index')))
        .transform
        .getTranslation();
    return Offset(t.x, t.y);
  }

  Future<void> pinchOpen(WidgetTester tester, Offset center, int steps) async {
    final a = await tester.startGesture(center - const Offset(10, 0));
    await tester.pump();
    final b = await tester.startGesture(center + const Offset(10, 0));
    await tester.pump();
    for (var i = 0; i < steps; i++) {
      await a.moveBy(const Offset(-5, 0));
      await b.moveBy(const Offset(5, 0));
      await tester.pump();
    }
    await a.up();
    await b.up();
    await tester.pump();
  }

  testWidgets('双指捏合放大图片，放大时单指拖动平移不翻页，捏回原大恢复横滑', (tester) async {
    final pages = [
      for (final name in ['z0.png', 'z1.png', 'z2.png'])
        ArtworkPage.file(_png(name), isCover: name == 'z0.png'),
    ];
    int? lastIndex;
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 400,
          child: ArtworkStage(
            pages: pages,
            lyricController: LyricController(),
            onPageChanged: (i) => lastIndex = i,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pager = find.byKey(const ValueKey('artwork_stage_pager'));
    final center = tester.getCenter(pager);
    expect(zoomScale(tester, 0), 1.0);

    // 双指从 ±10 张开到 ±40：间距 20 → 80，共 4 倍，封顶到 4.0。
    await pinchOpen(tester, center, 6);
    expect(zoomScale(tester, 0), closeTo(4.0, 0.01), reason: '双指张开放大，封顶 4 倍');
    expect(find.bySemanticsLabel('第 1 张，共 3 张'), findsOneWidget);
    expect(lastIndex, isNull, reason: '捏合不翻页');
    expect(
      tester.widget<PageView>(pager).physics,
      isA<NeverScrollableScrollPhysics>(),
      reason: '放大时内层翻页器锁住',
    );

    // 放大后横向单指拖动：只平移图片。
    final pan = await tester.startGesture(center);
    for (var i = 0; i < 6; i++) {
      await pan.moveBy(const Offset(8, 0));
      await tester.pump();
    }
    await pan.up();
    await tester.pump();
    expect(zoomScale(tester, 0), closeTo(4.0, 0.01), reason: '松手后保持放大');
    expect(zoomOffset(tester, 0).dx, greaterThan(20), reason: '单指拖动平移画面');
    expect(lastIndex, isNull, reason: '平移不翻页');

    // 纵向单指拖动也走平移（不被外层翻页器吞掉）。
    final beforeY = zoomOffset(tester, 0).dy;
    final panY = await tester.startGesture(center);
    for (var i = 0; i < 6; i++) {
      await panY.moveBy(const Offset(0, -6));
      await tester.pump();
    }
    await panY.up();
    await tester.pump();
    expect(zoomOffset(tester, 0).dy, lessThan(beforeY - 10), reason: '纵向拖动平移画面');
    expect(zoomScale(tester, 0), closeTo(4.0, 0.01));

    // 捏回：两指从 ±90 合拢到 ±10（间距 180 → 20），4 倍缩到 1 倍以下 → 归位。
    final c = await tester.startGesture(center - const Offset(90, 0));
    await tester.pump();
    final d = await tester.startGesture(center + const Offset(90, 0));
    await tester.pump();
    for (var i = 0; i < 16; i++) {
      await c.moveBy(const Offset(5, 0));
      await d.moveBy(const Offset(-5, 0));
      await tester.pump();
    }
    await c.up();
    await d.up();
    await tester.pump();
    expect(zoomScale(tester, 0), 1.0, reason: '捏回原大');
    expect(zoomOffset(tester, 0), Offset.zero);
    expect(
      tester.widget<PageView>(pager).physics,
      isNot(isA<NeverScrollableScrollPhysics>()),
      reason: '回到原大后恢复翻页',
    );

    await tester.fling(pager, const Offset(-260, 0), 1200);
    await tester.pumpAndSettle();
    expect(lastIndex, 1, reason: '恢复后单指横滑照常翻到插画');
    // 翻页缩放归位；新页保持原大。
    expect(zoomScale(tester, 1), 1.0);
  });

  testWidgets('放大后再点当前页圆点回到原大', (tester) async {
    final pages = [ArtworkPage.file(_png('r0.png'), isCover: true), ArtworkPage.file(_png('r1.png'))];
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 400,
          child: ArtworkStage(pages: pages, lyricController: LyricController()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final center = tester.getCenter(find.byKey(const ValueKey('artwork_stage_pager')));
    await pinchOpen(tester, center, 4); // 间距 20 → 60：3 倍
    expect(zoomScale(tester, 0), closeTo(3.0, 0.05));
    await tester.tap(find.bySemanticsLabel('第 1 张，共 2 张'));
    await tester.pumpAndSettle();
    expect(zoomScale(tester, 0), 1.0, reason: '再点当前页圆点回到原大');
  });

  testWidgets('放大状态在鼓点律动期间保持，律动缩放与放大叠加，衰减后不重置放大', (tester) async {
    final motion = AudioMotionController.instance;
    var now = 0;
    motion.director.clockForTest = () => now;
    motion.debugConfigure(enabled: true, presetId: 'heart');
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 400,
          child: ArtworkStage(
            pages: [ArtworkPage.file(_png('zm.png'), isCover: true)],
            lyricController: LyricController(),
            playing: true,
          ),
        ),
      ),
    );
    await tester.pump();
    final pager = find.byKey(const ValueKey('artwork_stage_pager'));
    final center = tester.getCenter(pager);
    await pinchOpen(tester, center, 6);
    expect(zoomScale(tester, 0), closeTo(4.0, 0.01));
    expect(_pulseAtRest(tester), isTrue, reason: '没有鼓点时不叠加律动');

    List<double> flat(double db) => List<double>.filled(24, db);
    motion.debugFeed(AudioFeatures(rmsDb: -24, bands: flat(-72), balance: 0, tUs: 0, seq: 1));
    final loud = flat(-72);
    for (var i = 0; i < 5; i++) {
      loud[i] = 0;
    }
    motion.debugFeed(AudioFeatures(rmsDb: -14, bands: loud, balance: 0.2, tUs: 20000, seq: 2));
    now = 30000;
    await tester.pump(const Duration(milliseconds: 16));
    expect(_pulseAtRest(tester), isFalse, reason: '鼓点触发律动');
    expect(zoomScale(tester, 0), closeTo(4.0, 0.01), reason: '律动不改放大倍数');
    expect(
      tester.widget<Transform>(find.byKey(const ValueKey('artwork_stage_pulse'))).transform.getMaxScaleOnAxis(),
      greaterThan(1.0),
      reason: '外层律动缩放叠加在放大之上',
    );

    now = 2500000;
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump();
    expect(_pulseAtRest(tester), isTrue, reason: '鼓点衰减后律动层回静止');
    expect(zoomScale(tester, 0), closeTo(4.0, 0.01), reason: '律动结束不重置用户的放大');

    motion.debugReset();
    motion.debugStop();
  });

  testWidgets('捏合与放大后的单指拖动都由画面接管，外层封面↔歌词翻页器不被滑走', (tester) async {
    final outer = PageController();
    addTearDown(outer.dispose);
    final pages = [
      ArtworkPage.file(_png('o0.png'), isCover: true),
      ArtworkPage.file(_png('o1.png')),
    ];
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          height: 400,
          child: PageView(
            controller: outer,
            children: [
              Center(
                child: ArtworkStage(
                  pages: pages,
                  lyricController: LyricController(),
                ),
              ),
              const Center(child: Text('歌词页')),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pager = find.byKey(const ValueKey('artwork_stage_pager'));
    final center = tester.getCenter(pager);
    await pinchOpen(tester, center, 6);
    expect(zoomScale(tester, 0), closeTo(4.0, 0.01));
    expect(outer.page, closeTo(0.0, 0.01), reason: '捏合不把外层页面滑到歌词');

    // 放大后向左大幅横拖：只平移画面，横向位移被边界夹住后停住。
    final g = await tester.startGesture(center);
    for (var i = 0; i < 30; i++) {
      await g.moveBy(const Offset(-10, 0));
      await tester.pump();
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(outer.page, closeTo(0.0, 0.01), reason: '放大时横拖只平移画面，外层不翻页');
    expect(zoomOffset(tester, 0).dx, lessThan(-100), reason: '画面确实被拖动了');
    expect(zoomScale(tester, 0), closeTo(4.0, 0.01));
  });
}
