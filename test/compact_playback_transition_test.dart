import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/utils/ui_tokens.dart';
import 'package:kiko_local/src/widgets/compact_playback_bar.dart';
import 'package:kiko_local/src/widgets/mini_player_visibility.dart';

const _title = '合成试听音轨：长标题不会压缩播放控件';
const _lastRow = Key('last-row');

Rect _barRect(WidgetTester tester) =>
    tester.getRect(find.byType(LinearProgressIndicator));

Future<void> _mount(
  WidgetTester tester,
  GlobalKey<_FixtureState> key, {
  double width = 360,
  bool nested = false,
  bool reduced = false,
}) async {
  MiniPlayerController.collapsed.value = false;
  MiniPlayerController.holdCount.value = 0;
  addTearDown(() {
    MiniPlayerController.collapsed.value = false;
    MiniPlayerController.holdCount.value = 0;
  });
  tester.view.physicalSize = Size(width, 400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);
  await tester.pumpWidget(_Fixture(key: key, reduced: reduced));
  await tester.pumpAndSettle();
  if (nested) {
    key.currentState!.pushPage();
    await tester.pumpAndSettle();
  }
}

void main() {
  for (final nested in [false, true]) {
    testWidgets('bar and last row stay reachable through fold ($nested)', (
      tester,
    ) async {
      final key = GlobalKey<_FixtureState>();
      await _mount(tester, key, nested: nested);
      final fixture = key.currentState!;
      final full = _barRect(tester);
      final height = tester.getSize(find.byType(CompactPlaybackBar)).height;
      final play = tester.getRect(find.byTooltip('暂停'));
      final collapse = tester.getRect(find.byTooltip('收起播放条'));
      expect(full.width, 360);
      await tester.drag(find.byType(ListView), const Offset(0, -1600));
      await tester.pumpAndSettle();
      final row = find.byKey(_lastRow);
      final reservedBottom = tester.getBottomLeft(row).dy;
      expect(reservedBottom, lessThanOrEqualTo(full.bottom - height));
      await tester.tap(row);
      expect(fixture.lastRowTaps, 1);

      await tester.tap(find.byTooltip('收起播放条'));
      await tester.pump();
      expect(_barRect(tester), full);
      expect(tester.getBottomLeft(row).dy, reservedBottom);
      await tester.pump(const Duration(milliseconds: 90));
      expect(
        _barRect(tester).width,
        closeTo(100 + 260 * UiMotion.reversalsCurve.transform(.5), .1),
      );
      expect(_barRect(tester).right, full.right);
      expect(tester.getBottomLeft(row).dy, reservedBottom);
      expect(tester.getRect(find.byTooltip('暂停')), play);
      expect(tester.getRect(find.byTooltip('展开播放条')), collapse);
      await tester.tap(find.byTooltip('暂停'));
      expect(fixture.playTaps, 1);
      await tester.pump(const Duration(milliseconds: 90));
      await tester.pump(); // Apply the collapse-end clearance notification.
      expect(_barRect(tester).width, 100);
      expect(_barRect(tester).right, full.right);
      expect(fixture.contentBottom, full.bottom);
      await tester.tap(find.byTooltip('展开播放条'));
      await tester.pump();
      await tester
          .pump(); // Consume the expand-start reservation, no elapsed time.
      expect(_barRect(tester).width, 100);
      expect(fixture.contentBottom, full.bottom - height);
      await tester.pump(const Duration(milliseconds: 180));
      expect(_barRect(tester), full);
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.tap(row);
      expect(fixture.lastRowTaps, 2);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('reversals continue from the visible edge and release once', (
    tester,
  ) async {
    final key = GlobalKey<_FixtureState>();
    await _mount(tester, key);
    final fixture = key.currentState!;
    final height = tester.getSize(find.byType(CompactPlaybackBar)).height;
    for (final (end, milliseconds) in [
      (true, 45),
      (false, 20),
      (true, 25),
      (false, 20),
    ]) {
      final before = _barRect(tester);
      fixture.setCollapsed(end);
      await tester.pump();
      expect(_barRect(tester), before);
      await tester.pump(Duration(milliseconds: milliseconds));
      final after = _barRect(tester);
      expect(after.right, before.right);
      expect(
        after.width,
        end ? lessThan(before.width) : greaterThan(before.width),
      );
      expect(fixture.contentBottom, 400 - _navHeight - height);
    }
    fixture.setCollapsed(true);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(_barRect(tester).width, 100);
    expect(fixture.contentBottom, 400 - _navHeight);
  });

  testWidgets('fading entry and next lose hit, focus and semantics early', (
    tester,
  ) async {
    final key = GlobalKey<_FixtureState>();
    await _mount(tester, key);
    final semantics = tester.ensureSemantics();
    try {
      final fixture = key.currentState!;
      final title = find.text(_title);
      final next = find.byTooltip('下一首');
      final titlePoint = tester.getCenter(title);
      final nextPoint = tester.getCenter(next);
      await tester.tapAt(titlePoint);
      await tester.tapAt(nextPoint);
      expect((fixture.openTaps, fixture.nextTaps), (1, 1));
      expect(find.bySemanticsLabel(RegExp('合成试听音轨')), findsWidgets);
      final nextFocus = Focus.of(
        tester.element(find.byIcon(Icons.skip_next_rounded)),
      );
      nextFocus.requestFocus();
      await tester.pump();
      expect(nextFocus.hasFocus, isTrue);

      final pendingTap = await tester.startGesture(nextPoint);
      fixture.setCollapsed(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      await pendingTap.up();
      expect(_barRect(tester).width, greaterThan(300));
      expect(find.bySemanticsLabel(RegExp('合成试听音轨')), findsNothing);
      expect(nextFocus.hasFocus, isFalse);
      expect(nextFocus.canRequestFocus, isFalse);
      await tester.tapAt(titlePoint);
      await tester.tapAt(nextPoint);
      expect((fixture.openTaps, fixture.nextTaps), (1, 1));
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('100dp keeps two 48dp controls at 200% with reduced motion', (
    tester,
  ) async {
    final key = GlobalKey<_FixtureState>();
    await _mount(tester, key, width: 100, reduced: true);
    await tester.tap(find.byTooltip('收起播放条'));
    await tester.pump();
    expect(_barRect(tester).width, 100);
    await tester.pump(); // Apply the no-motion clearance notification.
    final scope = key.currentState!;
    expect(_barRect(tester).width, 100);
    expect(scope.contentBottom, 400 - _navHeight);
    final play = find.byTooltip('暂停');
    final toggle = find.byTooltip('展开播放条');
    expect(tester.getSize(play), const Size.square(48));
    expect(tester.getSize(toggle), const Size.square(48));
    expect(tester.getRect(play).overlaps(tester.getRect(toggle)), isFalse);
    await tester.tap(play);
    await tester.tap(toggle);
    await tester.pump();
    expect(scope.playTaps, 1);
    expect(
      scope.contentBottom,
      400 - _navHeight - tester.getSize(find.byType(CompactPlaybackBar)).height,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('IME, popup and ref-counted holds clear the actual route inset', (
    tester,
  ) async {
    final key = GlobalKey<_FixtureState>();
    await _mount(tester, key, nested: true);
    final fixture = key.currentState!;
    final height = tester.getSize(find.byType(CompactPlaybackBar)).height;
    expect(fixture.contentBottom, 400 - height);
    fixture.setCollapsed(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));

    tester.view.viewInsets = const FakeViewPadding(bottom: 120);
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(fixture.contentBottom, 400);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(_barRect(tester).width, 100);

    fixture.setCollapsed(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    fixture.openDialog();
    await tester.pumpAndSettle();
    expect(find.text('测试弹层'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(fixture.contentBottom, 400);
    fixture.navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(_barRect(tester).width, 360);
    expect(fixture.contentBottom, 400 - height);

    MiniPlayerController.hold();
    MiniPlayerController.hold();
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(fixture.contentBottom, 400);
    MiniPlayerController.release();
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    MiniPlayerController.release();
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(fixture.contentBottom, 400 - height);

    fixture.pushPage(name: 'AudioPlayer');
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    fixture.navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    fixture.clearTrack();
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(fixture.contentBottom, 400);
  });
}

const _navHeight = 60.0;

class _Fixture extends StatefulWidget {
  const _Fixture({required super.key, required this.reduced});
  final bool reduced;

  @override
  State<_Fixture> createState() => _FixtureState();
}

class _FixtureState extends State<_Fixture> {
  final navigator = GlobalKey<NavigatorState>();
  final routes = MiniPlayerRouteObserver();
  late final observers = <NavigatorObserver>[routes];
  final _rootViewport = GlobalKey();
  final _nestedViewport = GlobalKey();
  bool _hasTrack = true;
  int playTaps = 0, openTaps = 0, nextTaps = 0, lastRowTaps = 0;

  void setCollapsed(bool value) => MiniPlayerController.collapsed.value = value;
  void clearTrack() => setState(() => _hasTrack = false);

  void pushPage({String? name}) => navigator.currentState!.push(
    MaterialPageRoute<void>(
      settings: RouteSettings(name: name),
      builder: (_) => name == 'AudioPlayer'
          ? const Scaffold(body: Text('播放器'))
          : _page(root: false),
    ),
  );

  void openDialog() => showDialog<void>(
    context: navigator.currentContext!,
    builder: (_) => const AlertDialog(title: Text('测试弹层')),
  );

  double get contentBottom {
    final context =
        _nestedViewport.currentContext ?? _rootViewport.currentContext!;
    final viewport = context.findRenderObject()! as RenderBox;
    return viewport.localToGlobal(viewport.size.bottomCenter(Offset.zero)).dy;
  }

  Widget _page({required bool root}) => Builder(
    builder: (context) {
      final inset = root
          ? PlaybackBarHost.rootClearanceOf(context) + _navHeight
          : MediaQuery.paddingOf(context).bottom;
      return Scaffold(
        resizeToAvoidBottomInset: false,
        body: Padding(
          padding: EdgeInsets.only(bottom: inset),
          child: ListView(
            key: root ? _rootViewport : _nestedViewport,
            children: [
              const SizedBox(height: 1200),
              TextButton(
                key: _lastRow,
                onPressed: () => lastRowTaps++,
                child: const Text('最后一项'),
              ),
            ],
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: navigator,
    navigatorObservers: observers,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: const TextScaler.linear(2),
        disableAnimations: widget.reduced,
      ),
      child: PlaybackBarHost(
        routes: routes,
        hasTrack: _hasTrack,
        rootNavigationHeight: _navHeight,
        title: _title,
        playing: true,
        onOpen: () => openTaps++,
        onToggle: () => playTaps++,
        onNext: () => nextTaps++,
        child: child!,
      ),
    ),
    home: _page(root: true),
  );
}
