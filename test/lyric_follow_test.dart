import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/lyric.dart';
import 'package:kiko_local/src/providers/player_lyric_settings.dart';
import 'package:kiko_local/src/providers/ui_settings_provider.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/utils/ui_tokens.dart';
import 'package:kiko_local/src/widgets/player/lyric_view.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _viewport = Key('lyric-test-viewport');

Duration _at(int row) => Duration(seconds: row);

class _Fixture {
  _Fixture({int lineCount = 48}) {
    controller.lyrics = Lyrics(
      lines: [
        for (var i = 0; i < lineCount; i++)
          LyricLine(timestamp: _at(i), text: '试听第 $i 行'),
      ],
    );
    controller.setTranslation({
      for (var i = 0; i < lineCount; i++) '试听第 $i 行': _bilingual(i),
    });
  }

  final controller = LyricController();
  final position = StreamController<Duration>.broadcast(sync: true);
  final seek = StreamController<Duration>.broadcast(sync: true);

  Widget app({
    bool reduced = false,
    bool dark = false,
    double scale = 1,
    TextScaler? scaler,
    Size size = const Size(320, 320),
  }) => MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => UiSettingsProvider()),
      ChangeNotifierProvider(create: (_) => PlayerLyricSettingsProvider()),
    ],
    child: MaterialApp(
      theme: dark ? AppTheme.darkTheme(null) : AppTheme.lightTheme(null),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: scaler ?? TextScaler.linear(scale),
          disableAnimations: reduced,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            key: _viewport,
            width: size.width,
            height: size.height,
            child: LyricView(
              controller: controller,
              positionStream: position.stream,
              seekEventStream: seek.stream,
              onSeekTo: seek.add,
            ),
          ),
        ),
      ),
    ),
  );

  void dispose() {
    controller.dispose();
    unawaited(position.close());
    unawaited(seek.close());
  }
}

class _CountingScaler extends TextScaler {
  _CountingScaler(this.factor);
  final double factor;
  final calls = ValueNotifier(0);

  @override
  double get textScaleFactor => factor;

  @override
  double scale(double fontSize) {
    calls.value++;
    return fontSize * factor;
  }
}

String _bilingual(int index) => index % 200 == 27
    ? '试听第 $index 行\n夜雨落在远处的窗边，听见很长很长的回声。\nThe distant rain continues to echo by the window.'
    : '试听第 $index 行\nLine $index';

Finder _line(int index) => find.text(_bilingual(index));

ScrollPosition _position(WidgetTester tester) =>
    tester.state<ScrollableState>(find.byType(Scrollable)).position;

({Color fg, Color bg}) _paint(WidgetTester tester, int row) {
  final line = _line(row);
  final foreground = tester.widget<Text>(line).style!.color!;
  final parent = find.ancestor(of: line, matching: find.byType(DecoratedBox));
  final decoration = parent
      .evaluate()
      .map((element) => element.widget)
      .whereType<DecoratedBox>()
      .map((widget) => widget.decoration)
      .whereType<BoxDecoration>()
      .firstWhere((box) => box.borderRadius != null);
  return (fg: foreground, bg: decoration.color!);
}

void _expectContrast(({Color fg, Color bg}) paint) {
  final fg = Color.alphaBlend(paint.fg, paint.bg).computeLuminance();
  final bg = paint.bg.computeLuminance();
  final ratio = fg > bg ? (fg + .05) / (bg + .05) : (bg + .05) / (fg + .05);
  expect(ratio, greaterThanOrEqualTo(4.5));
}

void _expectCentered(WidgetTester tester, int index) => expect(
  tester.getCenter(_line(index)).dy,
  closeTo(tester.getCenter(find.byKey(_viewport)).dy, 1),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final dark in [false, true]) {
    testWidgets('retarget samples only the changed highlights ($dark)', (
      tester,
    ) async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      fixture.controller.locateTo(_at(5));
      await tester.pumpWidget(fixture.app(dark: dark));
      await tester.pumpAndSettle();
      final resting = _paint(tester, 5);
      fixture.seek.add(_at(7));
      await tester.pump();
      expect(tester.widget<Text>(_line(7)).style!.fontSize, 18);
      expect(tester.widget<Text>(_line(5)).style!.fontSize, 16);
      final rowSize = tester.getSize(_line(7));
      await tester.pump(const Duration(milliseconds: 40));
      final sample5 = _paint(tester, 5);
      final sample7 = _paint(tester, 7);
      expect(sample5.bg, isNot(resting.bg));
      expect(tester.getSize(_line(7)), rowSize);
      _expectContrast(sample5);
      _expectContrast(sample7);
      _expectContrast(_paint(tester, 0));
      expect(_paint(tester, 34), _paint(tester, 33));

      fixture.seek.add(_at(5));
      await tester.pump();
      expect(_paint(tester, 5), sample5);
      expect(_paint(tester, 7), sample7);
      await tester.pump(UiMotion.feedback);
      await tester.pumpAndSettle();
      expect(_paint(tester, 5), resting);
      _expectCentered(tester, 5);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('offscreen bilingual center and real drag pause until a seek', (
    tester,
  ) async {
    final fixture = _Fixture();
    addTearDown(fixture.dispose);
    await tester.pumpWidget(fixture.app());
    fixture.seek.add(_at(27));
    await tester.pumpAndSettle();
    _expectCentered(tester, 27);
    final settled = _position(tester).pixels;
    await tester.pump(const Duration(milliseconds: 400));
    expect(_position(tester).pixels, settled);

    final viewport = find.byKey(_viewport);
    await tester.drag(viewport, const Offset(0, 165));
    await tester.pumpAndSettle();
    final manual = _position(tester).pixels;
    expect(manual, lessThan(settled - 40));
    fixture.position.add(_at(26));
    await tester.pumpAndSettle();
    expect(fixture.controller.activeIndex, 26);
    expect(tester.widget<Text>(_line(26)).style!.fontSize, 18);
    expect(_position(tester).pixels, manual);
    fixture.seek.add(_at(26));
    await tester.pumpAndSettle();
    _expectCentered(tester, 26);

    fixture.seek.add(_at(8));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    fixture.seek.add(_at(40));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    fixture.seek.add(_at(27));
    await tester.pumpAndSettle();
    _expectCentered(tester, 27);
    await tester.tap(_line(27));
    await tester.pumpAndSettle();
    _expectCentered(tester, 27);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reduced motion at 200% jumps without a color or layout tween', (
    tester,
  ) async {
    final fixture = _Fixture();
    addTearDown(fixture.dispose);
    await tester.pumpWidget(fixture.app(reduced: true, scale: 2));
    fixture.seek.add(_at(27));
    await tester.pump();
    await tester.pump();
    _expectCentered(tester, 27);
    final style = tester.widget<Text>(_line(27)).style!;
    expect(style.fontSize, 18);
    expect(style.fontWeight, FontWeight.bold);
    final paint = _paint(tester, 27);
    _expectContrast(paint);
    final offset = _position(tester).pixels;
    await tester.pump(UiMotion.feedback);
    expect(_paint(tester, 27), paint);
    expect(_position(tester).pixels, offset);
    fixture.controller.toggleTranslation();
    await tester.pump();
    await tester.pump();
    expect(find.text('试听第 27 行'), findsOneWidget);
    expect(
      tester.getCenter(find.text('试听第 27 行')).dy,
      closeTo(tester.getCenter(find.byKey(_viewport)).dy, 1),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final lines in [1, 48, 100, 101]) {
    testWidgets('$lines bilingual rows can center both ends at 200%', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(540, 920);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = _Fixture(lineCount: lines);
      addTearDown(fixture.dispose);
      fixture.controller.locateTo(_at(0));
      await tester.pumpWidget(
        fixture.app(reduced: true, scale: 2, size: const Size(330, 820)),
      );
      await tester.pumpAndSettle();
      _expectCentered(tester, 0);
      fixture.seek.add(_at(lines - 1));
      await tester.pumpAndSettle();
      _expectCentered(tester, lines - 1);
      fixture.seek.add(_at(0));
      await tester.pumpAndSettle();
      _expectCentered(tester, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('long lyrics center the first and last rendered lines', (
    tester,
  ) async {
    final fixture = _Fixture(lineCount: 501);
    addTearDown(fixture.dispose);
    fixture.controller.locateTo(_at(0));
    await tester.pumpWidget(fixture.app());
    await tester.pumpAndSettle();
    _expectCentered(tester, 0);
    expect(_line(500), findsNothing);
    fixture.seek.add(_at(500));
    await tester.pumpAndSettle();
    _expectCentered(tester, 500);
    expect(_line(0), findsNothing);
    fixture.seek.add(_at(0));
    await tester.pumpAndSettle();
    _expectCentered(tester, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('long lyrics center the newest rapid offscreen seek', (
    tester,
  ) async {
    final fixture = _Fixture(lineCount: 501);
    addTearDown(fixture.dispose);
    await tester.pumpWidget(fixture.app());
    for (final index in [407, 71, 319, 3, 227]) {
      fixture.seek.add(_at(index));
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pumpAndSettle();
    _expectCentered(tester, 227);
    _expectContrast(_paint(tester, 227));
    final started = _position(tester).pixels;
    await tester.drag(find.byKey(_viewport), const Offset(0, 135));
    await tester.pumpAndSettle();
    final manual = _position(tester).pixels;
    expect(manual, lessThan(started - 40));
    fixture.position.add(_at(226));
    await tester.pumpAndSettle();
    expect(_position(tester).pixels, closeTo(manual, .5));
    await tester.ensureVisible(_line(226));
    await tester.pumpAndSettle();
    await tester.tap(_line(226));
    await tester.pumpAndSettle();
    _expectCentered(tester, 226);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'long lyrics reindex on rotation, 200% text, style and translation',
    (tester) async {
      final fixture = _Fixture(lineCount: 501);
      addTearDown(fixture.dispose);
      await tester.pumpWidget(
        fixture.app(reduced: true, size: const Size(420, 220)),
      );
      fixture.seek.add(_at(427));
      await tester.pump();
      await tester.pump();
      _expectCentered(tester, 427);
      final initialHeight = tester.getSize(_line(427)).height;
      await tester.pumpWidget(
        fixture.app(reduced: true, scale: 2, size: const Size(230, 400)),
      );
      await tester.pumpAndSettle();
      _expectCentered(tester, 427);
      final scaledHeight = tester.getSize(_line(427)).height;
      expect(scaledHeight, greaterThan(initialHeight * 2));
      final settings = tester
          .element(find.byType(LyricView))
          .read<PlayerLyricSettingsProvider>();
      await settings.setFullActiveFontSize(24);
      await tester.pumpAndSettle();
      _expectCentered(tester, 427);
      expect(tester.getSize(_line(427)).height, greaterThan(scaledHeight));
      fixture.controller.toggleTranslation();
      await tester.pumpAndSettle();
      final translatedOff = find.text('试听第 427 行');
      expect(_line(427), findsNothing);
      expect(
        tester.getCenter(translatedOff).dy,
        closeTo(tester.getCenter(find.byKey(_viewport)).dy, 1),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'long lyrics measure the window, not the document, after reflow',
    (tester) async {
      final fixture = _Fixture(lineCount: 1000);
      addTearDown(fixture.dispose);
      final initial = _CountingScaler(1);
      addTearDown(initial.calls.dispose);
      fixture.controller.locateTo(_at(800));
      await tester.pumpWidget(fixture.app(reduced: true, scaler: initial));
      await tester.pumpAndSettle();
      _expectCentered(tester, 800);
      expect(initial.calls.value, lessThan(200));

      final large = _CountingScaler(2);
      addTearDown(large.calls.dispose);
      await tester.pumpWidget(
        fixture.app(reduced: true, scaler: large, size: const Size(246, 395)),
      );
      fixture.controller.toggleTranslation();
      fixture.controller.toggleTranslation();
      fixture.seek.add(_at(927));
      fixture.seek.add(_at(0));
      fixture.seek.add(_at(427));
      await tester.pumpAndSettle();
      _expectCentered(tester, 427);
      expect(large.calls.value, lessThan(200));

      await tester.drag(find.byKey(_viewport), const Offset(0, 155));
      await tester.pumpAndSettle();
      final manual = _position(tester).pixels;
      fixture.controller.toggleTranslation();
      await tester.pumpAndSettle();
      expect(_position(tester).pixels, isNot(manual));
      final afterReflow = _position(tester).pixels;
      fixture.position.add(_at(700));
      await tester.pumpAndSettle();
      expect(_position(tester).pixels, closeTo(afterReflow, .5));
      expect(find.text('试听第 700 行').hitTestable(), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final lines in [100, 1000, 5000]) {
    testWidgets('ordinary lyric advance leaves static text rows alone ($lines)', (
      tester,
    ) async {
      final fixture = _Fixture(lineCount: lines);
      addTearDown(fixture.dispose);
      var builds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        final widget = element.widget;
        if (widget is Text && (widget.data?.startsWith('试听第 ') ?? false)) {
          builds++;
        }
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previous);
      await tester.pumpWidget(fixture.app(reduced: true));
      await tester.pumpAndSettle();
      final initial = builds;
      final start = lines ~/ 2;
      fixture.seek.add(_at(start));
      await tester.pumpAndSettle();
      _expectCentered(tester, start);
      builds = 0;
      fixture.position.add(_at(start + 1));
      await tester.pumpAndSettle();
      _expectCentered(tester, start + 1);
      final adjacent = builds;
      builds = 0;
      fixture.seek.add(_at(lines - 10));
      await tester.pumpAndSettle();
      final far = builds;
      debugPrint(
        'Lyric text builds: lines=$lines initial=$initial adjacent=$adjacent far=$far',
      );
      // A few entering cache rows are expected; the static remainder must not rebuild.
      expect(adjacent, inInclusiveRange(2, 8));
      if (lines > 100) {
        expect(initial, lessThan(40));
        expect(far, lessThan(40));
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('replacing controller and streams detaches old events', (
    tester,
  ) async {
    final first = _Fixture(), second = _Fixture();
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await tester.pumpWidget(first.app(reduced: true));
    first.seek.add(_at(6));
    await tester.pumpAndSettle();
    _expectCentered(tester, 6);
    second.controller.locateTo(_at(30));
    await tester.pumpWidget(second.app(reduced: true));
    await tester.pumpAndSettle();
    _expectCentered(tester, 30);
    first.position.add(_at(21));
    first.seek.add(_at(25));
    first.controller.locateTo(_at(11));
    await tester.pumpAndSettle();
    _expectCentered(tester, 30);
    second.seek.add(_at(27));
    await tester.pumpAndSettle();
    _expectCentered(tester, 27);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
