/// 003 导航卡行为回归：四入口同显、单语义节点、高度实测与安全区一次、

library;

/// 玻璃对比度回退与滤镜跳过、大字两行不丢最后一项。
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsAction, SemanticsFlag;
import 'package:flutter_test/flutter_test.dart';

import 'package:kiko_local/src/providers/ui_settings_provider.dart'
    show GlassBlurMode;
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/widgets/main_bottom_navigation_bar.dart';

void _setView(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _host({
  required bool glass,
  double intensity = 0.4,
  double textScale = 1.0,
  double bottomInset = 0,
  bool highContrast = false,
  required ValueChanged<int> onSelected,
  int selected = 0,
  List<NavigationDestination>? destinations,
}) {
  return MaterialApp(
    theme: AppTheme.lightTheme(null),
    builder: (ctx, child) => MediaQuery(
      data: MediaQuery.of(ctx).copyWith(
        textScaler: TextScaler.linear(textScale),
        padding: MediaQuery.of(
          ctx,
        ).padding.copyWith(bottom: bottomInset, top: 0),
        viewPadding: MediaQuery.of(
          ctx,
        ).viewPadding.copyWith(bottom: bottomInset, top: 0),
        highContrast: highContrast,
      ),
      child: child!,
    ),
    home: Scaffold(
      bottomNavigationBar: MainBottomNavigationBar(
        selectedIndex: selected,
        onDestinationSelected: onSelected,
        destinations:
            destinations ?? MainBottomNavigationBar.buildDestinations(),
        liquidGlass: glass,
        glassIntensity: intensity,
        glassBlurMode: GlassBlurMode.clear,
      ),
    ),
  );
}

RenderBox navBox(WidgetTester tester) =>
    tester.renderObject<RenderBox>(find.byType(MainBottomNavigationBar));

Finder _glassSlot(String label) =>
    find.ancestor(of: find.text(label), matching: find.byType(InkWell));

void main() {
  testWidgets('经典模式：四入口全部可见且可选择', (tester) async {
    var selected = -1;
    await tester.pumpWidget(
      _host(glass: false, onSelected: (i) => selected = i),
    );
    await tester.pumpAndSettle();

    expect(find.text('在线'), findsOneWidget);
    expect(find.text('本地库'), findsOneWidget);
    expect(find.text('搜索'), findsOneWidget);
    expect(find.text('我的'), findsOneWidget);

    await tester.tap(find.text('本地库'));
    await tester.pump();
    expect(selected, 1);
  });

  testWidgets('玻璃模式：四入口全部可见、可选择、单语义节点携带 label+selected', (tester) async {
    var selected = -1;
    await tester.pumpWidget(
      _host(glass: true, onSelected: (i) => selected = i),
    );
    await tester.pumpAndSettle();

    final items = MainBottomNavigationBar.destinationSpecs;
    final slotWidth = tester.getSize(_glassSlot(items.first.label)).width;
    for (final (i, item) in items.indexed) {
      final slot = tester.getRect(_glassSlot(item.label));
      expect(slot.width, closeTo(slotWidth, .01));
      expect(
        tester.getCenter(find.text(item.label)).dx,
        closeTo(slot.center.dx, .01),
      );
      final icon = find.byIcon(i == 0 ? item.selectedIcon : item.icon);
      expect(tester.getCenter(icon).dx, closeTo(slot.center.dx, .01));
    }

    final selectedSlot = _glassSlot('在线');
    final indicator = find.descendant(
      of: selectedSlot,
      matching: find.byType(AnimatedContainer),
    );
    final slotRect = tester.getRect(selectedSlot);
    final fillRect = tester.getRect(indicator);
    expect(fillRect.left, greaterThan(slotRect.left));
    expect(fillRect.right, lessThan(slotRect.right));
    expect(fillRect.top, greaterThan(slotRect.top));
    expect(fillRect.bottom, lessThan(slotRect.bottom));
    final shape = tester
        .widget<AnimatedContainer>(indicator)
        .decoration!
        .getClipPath(Offset.zero & fillRect.size, TextDirection.ltr);
    expect(shape.contains(const Offset(1, 1)), isFalse);
    expect(shape.contains(fillRect.size.center(Offset.zero)), isTrue);

    // 圆角底色内缩后，点槽位边缘仍会选中该项。
    await tester.tapAt(
      tester.getRect(_glassSlot('本地库')).centerLeft + const Offset(1, 0),
    );
    expect(selected, 1);
    await tester.tap(find.text('我的'));
    await tester.pump();
    expect(selected, 3);

    // 每个 glass 目标只有一个语义节点：含 label、button、selected。
    final node = tester.getSemantics(find.text('本地库'));
    expect(node.label, '本地库');
    // ignore: deprecated_member_use
    expect(node.hasFlag(SemanticsFlag.isButton), isTrue);

    await tester.pumpWidget(
      _host(glass: true, onSelected: (i) => selected = i, selected: 1),
    );
    await tester.pumpAndSettle();
    final node1 = tester.getSemantics(find.text('本地库'));
    // ignore: deprecated_member_use
    expect(node1.hasFlag(SemanticsFlag.isSelected), isTrue);
    final node0 = tester.getSemantics(find.text('在线'));
    // ignore: deprecated_member_use
    expect(node0.hasFlag(SemanticsFlag.isSelected), isFalse);
  });

  testWidgets('玻璃窄屏大字：两行标签不改变图标基线，选中末项仍居中', (tester) async {
    _setView(tester);
    tester.view.physicalSize = const Size(320, 760);
    const destinations = [
      NavigationDestination(icon: Icon(Icons.public), label: '在线'),
      NavigationDestination(icon: Icon(Icons.library_music), label: '我的本地音频库'),
      NavigationDestination(icon: Icon(Icons.search), label: '搜索'),
      NavigationDestination(icon: Icon(Icons.person_outline), label: '我的'),
    ];
    var selected = -1;
    for (final index in [0, 3]) {
      await tester.pumpWidget(
        _host(
          glass: true,
          textScale: 2,
          bottomInset: 40,
          destinations: destinations,
          selected: index,
          onSelected: (i) => selected = i,
        ),
      );
      await tester.pumpAndSettle();
      final iconY = tester.getCenter(find.byIcon(Icons.public)).dy;
      final shortLabel = tester.getRect(find.text('在线'));
      final longLabel = tester.getRect(find.text('我的本地音频库'));
      expect(longLabel.height, closeTo(2 * shortLabel.height, 1));
      for (final item in destinations) {
        final slot = tester.getRect(_glassSlot(item.label));
        final label = tester.getRect(find.text(item.label));
        final icon = tester.getCenter(find.byIcon((item.icon as Icon).icon!));
        expect(icon.dy, closeTo(iconY, .01));
        expect(icon.dx, closeTo(slot.center.dx, .01));
        expect(label.bottom, lessThan(slot.bottom));
      }
      await tester.tap(find.text('我的'));
      expect(selected, 3);
    }
  });

  testWidgets('玻璃模式：语义节点可直接激活（TalkBack 双击路径）', (tester) async {
    var selected = -1;
    await tester.pumpWidget(
      _host(glass: true, onSelected: (i) => selected = i),
    );
    await tester.pumpAndSettle();

    // 经 SemanticsAction.tap 直接触发（等价 TalkBack 双击）。
    // ignore: deprecated_member_use
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      tester.getSemantics(find.text('搜索')).id,
      SemanticsAction.tap,
    );
    await tester.pump();
    expect(selected, 2);
  });

  for (final glass in [false, true]) {
    testWidgets('${glass ? "玻璃" : "经典"} 360dp/200% 字号：栏高按实测增长，'
        '底部 inset 只计一次且最后一项可点', (tester) async {
      var selected = -1;
      _setView(tester);
      await tester.pumpWidget(
        _host(
          glass: glass,
          textScale: 2.0,
          bottomInset: 40,
          onSelected: (i) => selected = i,
        ),
      );
      await tester.pumpAndSettle();

      // 大字 200%：栏高高于基准（标签两行实测）。
      expect(navBox(tester).size.height, greaterThan(110));

      // 底部 inset 只计一次：总高 - 内容高 == 40。
      final content = MainBottomNavigationBar.contentHeightFor(
        tester.state(find.byType(Scaffold)).context,
        liquidGlass: glass,
        destinations: MainBottomNavigationBar.buildDestinations(),
      );
      expect(navBox(tester).size.height - content, 40);

      // 最后一项可点（不被遮挡）。
      await tester.ensureVisible(find.text('我的'));
      await tester.tap(find.text('我的'), warnIfMissed: false);
      await tester.pump();
      expect(selected, 3);
    });
  }

  testWidgets('玻璃零强度/高对比：回退不透明并跳过滤镜分配', (tester) async {
    await tester.pumpWidget(
      _host(glass: true, intensity: 0, onSelected: (_) {}),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);

    await tester.pumpWidget(
      _host(
        glass: true,
        intensity: 0.4,
        highContrast: true,
        onSelected: (_) {},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('玻璃高强度（对比度达标）：保留滤镜与半透明填充', (tester) async {
    await tester.pumpWidget(
      _host(glass: true, intensity: 1.0, onSelected: (_) {}),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('contentHeightFor：经典与玻璃同一计算源、大字随 textScaler', (tester) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: Size(360, 760)),
        child: MaterialApp(
          theme: AppTheme.lightTheme(null),
          home: const Scaffold(),
        ),
      ),
    );
    final context = tester.state(find.byType(Scaffold)).context;
    final base1 = MainBottomNavigationBar.contentHeightFor(
      context,
      liquidGlass: false,
    );
    final glass1 = MainBottomNavigationBar.contentHeightFor(
      context,
      liquidGlass: true,
    );
    expect(base1, greaterThanOrEqualTo(60));
    expect(glass1, greaterThanOrEqualTo(56));

    // 200% 字号：玻璃高度只增不减（标签两行实测）。
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(360, 760),
          textScaler: TextScaler.linear(2.0),
        ),
        child: MaterialApp(
          theme: AppTheme.lightTheme(null),
          home: const Scaffold(),
        ),
      ),
    );
    final glass2 = MainBottomNavigationBar.contentHeightFor(
      tester.state(find.byType(Scaffold)).context,
      liquidGlass: true,
    );
    expect(glass2, greaterThan(glass1));
  });
}
