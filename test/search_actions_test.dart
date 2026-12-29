/// 010 搜索可发现性回归：条件编辑动作（可见编辑图标 + 具名语义 +
/// 长按快捷切换并存）、历史 48dp 删除按钮与左滑等价、焦点交接与持久化。
///
/// 真实 SearchScreen + noSuchMethod 假 provider，无网络/平台 I/O。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/screens/search_screen.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:dio/dio.dart';
import 'package:kiko_local/src/models/net_meta.dart';

class _FakeLibrary extends ChangeNotifier implements LibraryProvider {
  _FakeLibrary(this._works);
  final List<Work> _works;
  @override
  List<Work> get works => _works;
  @override
  LocalLibraryDatabase? get database => null;
  @override
  NetMeta? netMetaOf(Work work) => null;
  @override
  Future<void> warmNetMetas() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMirror extends ChangeNotifier implements MirrorProvider {
  @override
  KikoeruApiService get api => KikoeruApiService(client: Dio());
  @override
  String get worksHost => '';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _host() => MultiProvider(
  providers: [
    ChangeNotifierProvider<LibraryProvider>.value(
      value: _FakeLibrary(const []),
    ),
    ChangeNotifierProvider<MirrorProvider>.value(value: _FakeMirror()),
  ],
  child: MaterialApp(
    theme: AppTheme.lightTheme(null),
    home: const SearchScreen(initialOnline: false),
  ),
);

/// 指针路径的 _run 会把结果区拉到顶；条件/历史区在 header（惰性构建，
/// 视口外不被 find 命中）。用外层 controller 直接回到 0，结果区仍是
/// 真实视口（非 Center 假视口）。
Future<void> _scrollTop(WidgetTester tester) async {
  tester
      .widget<NestedScrollView>(find.byType(NestedScrollView).first)
      .controller!
      .jumpTo(0);
  await tester.pumpAndSettle();
}

Future<void> _submitKeyword(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField).first, text);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
  // 键盘提交会把结果区拉到顶（002 键盘路径），条件/历史区在上方，
  // 测试前先滚回顶部让目标控件进入视口（惰性构建后才能被 find 命中）。
  await tester.fling(
    find.byType(NestedScrollView).first,
    const Offset(0, 700),
    2000,
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('010 条件 chip：可见编辑图标，点击开编辑器含排除开关，'
      '取消编辑不改条件，长按快捷切换保留', (tester) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();
    await _submitKeyword(tester, '关键词甲');
    await tester.pumpAndSettle();

    // 可见编辑图标 + 具名语义。
    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
    final sem = tester
        .widgetList<Semantics>(
          find.ancestor(
            of: find.byIcon(Icons.edit_outlined),
            matching: find.byType(Semantics),
          ),
        )
        .firstWhere((w) => (w.properties.label ?? '').isNotEmpty);
    expect(sem.properties.label, contains('编辑条件'));
    expect(sem.properties.label, contains('关键词甲'));
    expect(find.text('排除 关键词甲'), findsNothing);

    // 点击 chip → 编辑弹层，含排除开关。
    await tester.tap(find.text('关键词甲'));
    await tester.pumpAndSettle();
    expect(find.text('排除'), findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);

    // 取消编辑（直接关闭弹层）：条件原样、非排除。
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('排除 关键词甲'), findsNothing);

    // 长按快捷切换排除（真实 GestureDetector 手势）。
    await tester.longPress(find.text('关键词甲'));
    await tester.pumpAndSettle();
    await _scrollTop(tester);
    expect(find.text('排除 关键词甲'), findsOneWidget);

    // 长按切回。
    await tester.longPress(find.text('排除 关键词甲'));
    await tester.pumpAndSettle();
    await _scrollTop(tester);
    expect(find.text('排除 关键词甲'), findsNothing);
  });

  testWidgets('010 编辑器排除开关生效：保存后条件带排除标记', (tester) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();
    await _submitKeyword(tester, '关键词乙');
    await tester.pumpAndSettle();

    await tester.tap(find.text('关键词乙'));
    await tester.pumpAndSettle();
    // 弹层打开：既有值显示在输入框（外部 controller 注入 RawAutocomplete）。
    expect(find.text('编辑条件'), findsOneWidget);
    expect(find.text('关键词乙'), findsWidgets);
    // 打开排除开关并保存（scoped 到弹层内，ensureVisible 后再点）。
    final sheetBody = find
        .ancestor(
          of: find.text('编辑条件'),
          matching: find.byType(SingleChildScrollView),
        )
        .first;
    final sheetSwitch = find.descendant(
      of: sheetBody,
      matching: find.byType(Switch),
    );
    expect(sheetSwitch, findsOneWidget);
    await tester.ensureVisible(sheetSwitch);
    await tester.tap(sheetSwitch);
    await tester.pumpAndSettle();
    final saveButton = find.descendant(
      of: sheetBody,
      matching: find.text('保存'),
    );
    await tester.ensureVisible(saveButton);
    await tester.tap(
      find.ancestor(of: saveButton, matching: find.byType(FilledButton)),
    );
    await tester.pumpAndSettle();
    await _scrollTop(tester);
    expect(find.text('排除 关键词乙'), findsOneWidget);
  });

  testWidgets('010 历史：48dp 删除按钮与左滑共用删除，焦点移交给邻行，'
      '重开后持久化一致', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // 序列化 schema 与 _saveHistory 一致：type:exclude:encoded。
    String entry(String text) => 'keyword:+:${Uri.encodeComponent(text)}';
    SharedPreferences.setMockInitialValues({
      'search_history_v2': [entry('关键词甲'), entry('关键词乙'), entry('关键词丙')],
    });
    try {
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();
      expect(find.text('最近搜索'), findsOneWidget);
      expect(find.byTooltip('删除'), findsNWidgets(3));

      // 48dp 实测热区。
      final rect = tester.getRect(find.byTooltip('删除').first);
      expect(rect.width, greaterThanOrEqualTo(48));
      expect(rect.height, greaterThanOrEqualTo(48));

      // 按钮删除第一条（scope 到对应行），不触发还原。
      final rowOf = (String t) => find.descendant(
        of: find.byKey(ValueKey('search_history_${entry(t)}')),
        matching: find.byTooltip('删除'),
      );
      await tester.tap(rowOf('关键词甲'));
      await tester.pumpAndSettle();
      // 未触发还原：条件 chip 区为空（不是任意文本找不到）。
      expect(find.byType(InputChip), findsNothing);

      // 焦点移交给下一条（原第二行）：IconButton 的 focusNode 即我们的
      // per-row 节点；用行 ValueKey 精确定位（byTooltip 解析到 RawTooltip）。
      final focus = FocusManager.instance.primaryFocus;
      expect(focus, isNotNull);
      final secondRowButton = tester.widget<IconButton>(
        find.descendant(
          of: find.byKey(ValueKey('search_history_${entry('关键词乙')}')),
          matching: find.byType(IconButton),
        ),
      );
      expect(secondRowButton.focusNode, isNotNull);
      expect(focus, same(secondRowButton.focusNode), reason: '焦点移交给下一条');

      // 左滑等价：第三行滑动删除走同一处理（删除后焦点交回上一条乙）。
      await tester.drag(find.text('关键词丙'), const Offset(-400, 0));
      await tester.pumpAndSettle();
      expect(find.text('关键词丙'), findsNothing);
      final focusAfterSwipe = FocusManager.instance.primaryFocus;
      final remainingButton = tester.widget<IconButton>(
        find.descendant(
          of: find.byKey(ValueKey('search_history_${entry('关键词乙')}')),
          matching: find.byType(IconButton),
        ),
      );
      expect(focusAfterSwipe, same(remainingButton.focusNode));

      // 显式卸载后重开：持久化只剩乙（甲被按钮删、丙被滑动删）。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();
      expect(find.text('关键词乙'), findsOneWidget);
      expect(find.text('关键词甲'), findsNothing);
      expect(find.text('关键词丙'), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('010 历史最后一条删除后焦点到搜索框、回到空态；'
      '重开/清空条件后再删不双重持久化', (tester) async {
    String entry(String text) => 'keyword:+:${Uri.encodeComponent(text)}';
    SharedPreferences.setMockInitialValues({
      'search_history_v2': [entry('关键词甲')],
    });
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    // 最后一条删除：回到空态，焦点落到不可编辑的空态 Focus 节点
    //（指针删除不会唤起键盘）。
    await tester.tap(find.byTooltip('删除'));
    await tester.pumpAndSettle();
    expect(find.text('最近搜索'), findsNothing);
    expect(find.text('输入关键词，或用「+」组合多个条件'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'search-empty-state',
    );

    // 持久化恰好一次：该键已是空列表而非残留条目。
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('search_history_v2') ?? [], isEmpty);

    // 搜索写历史 → 清空条件回到历史视图（搜索后结果区可见时不历史）→
    // 再删最后一条：无重复持久化。
    await _submitKeyword(tester, '关键词乙');
    await tester.tap(find.byTooltip('清空条件'));
    await tester.pumpAndSettle();
    expect(find.text('最近搜索'), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getStringList(
        'search_history_v2',
      ),
      [entry('关键词乙')],
    );
    await tester.tap(find.byTooltip('删除'));
    await tester.pumpAndSettle();
    expect(find.text('最近搜索'), findsNothing);
    final prefs2 = await SharedPreferences.getInstance();
    expect(prefs2.getStringList('search_history_v2') ?? [], isEmpty);
  });

  testWidgets('010 清空整份历史保留；语义删除标签带记录内容', (tester) async {
    final semantics = tester.ensureSemantics();
    String entry(String text) => 'keyword:+:${Uri.encodeComponent(text)}';
    SharedPreferences.setMockInitialValues({
      'search_history_v2': [entry('关键词甲'), entry('关键词乙')],
    });
    try {
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();

      // 具名删除语义：外层行 Semantics（行内 IconButton 的祖先）。
      final node = tester
          .widgetList<Semantics>(
            find.ancestor(
              of: find.descendant(
                of: find.byKey(ValueKey('search_history_${entry('关键词甲')}')),
                matching: find.byType(IconButton),
              ),
              matching: find.byType(Semantics),
            ),
          )
          .firstWhere((w) => (w.properties.label ?? '').isNotEmpty);
      expect(node.properties.label, contains('删除历史'));
      expect(node.properties.label, contains('关键词甲'));

      // 整份清空仍可用。
      await tester.tap(find.text('清空'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('删除'), findsNothing);
      expect(find.text('输入关键词，或用「+」组合多个条件'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('search_history_v2') ?? [], isEmpty);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('010 组合条件最小验收：AND 且/OR 或 连接与可读历史', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();
    await _submitKeyword(tester, '关键词甲');
    await _submitKeyword(tester, '关键词乙');
    await tester.pumpAndSettle();
    await _scrollTop(tester);

    // AND 组合：两个条件 chip 间出现「且」。
    expect(find.text('关键词甲'), findsOneWidget);
    expect(find.text('关键词乙'), findsOneWidget);
    expect(find.text('且'), findsOneWidget);

    // 切到 OR：AND/OR 是 PopupMenuButton（开态标签 全部/任一），
    // 经 tooltip「组合条件」打开菜单，再选「任一满足 OR」。
    await tester.tap(find.byTooltip('组合条件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('任一满足 OR'));
    await tester.pumpAndSettle();
    await _scrollTop(tester);
    expect(find.text('任一'), findsOneWidget);
    expect(find.text('或'), findsOneWidget);
    expect(find.text('且'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
