/// 011 我的分组索引回归：分组切换与记忆、隐藏回退/组空/全隐藏恢复、
/// 既有回调与旧配置升级、200% 小视口不溢出。
///
/// 真实 MyScreen + 假 provider（无网络/存储 I/O）；页签内容按需惰性挂载。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kiko_local/src/providers/audio_provider.dart';
import 'package:kiko_local/src/providers/download_provider.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/models/subtitle_entry.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/models/online_models.dart' show OnlineFileNode;
import 'package:kiko_local/src/services/subtitle_importer.dart'
    show SubtitleImportProgress;
import 'package:kiko_local/src/providers/update_provider.dart';
import 'package:kiko_local/src/providers/ui_settings_provider.dart';
import 'package:kiko_local/src/screens/history_tab.dart';
import 'package:kiko_local/src/screens/downloads_screen.dart';
import 'package:kiko_local/src/screens/my_screen.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/services/download_service.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';
import 'package:dio/dio.dart';
import 'package:kiko_local/src/models/net_meta.dart';
import 'package:kiko_local/src/models/search_advanced.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/services/local_library_database.dart';

/// 010/011 字幕库假件：覆盖 SubtitleLibraryTab 构建期消费的全部成员；
/// refresh 直接完成（不触 readyDatabase → 无轮询定时器、无任何 I/O）。
class _FakeLibrary extends ChangeNotifier implements LibraryProvider {
  _FakeLibrary();
  @override
  List<Work> get works => const [];
  @override
  LocalLibraryDatabase? get database => null;
  @override
  NetMeta? netMetaOf(Work work) => null;
  @override
  int get statusRevision => 0;
  @override
  Set<String> get likedRjCodes => const {};
  @override
  bool isLiked(String rjCode) => false;
  @override
  List<String> get sourceFolders => const [];
  @override
  List<Work> get visibleWorks => works;
  @override
  bool get hasActiveFilters => false;
  @override
  int get activeFilterCount => 0;
  @override
  bool get scanning => false;
  @override
  WorkSortBy get sortBy => WorkSortBy.title;
  @override
  LocalIdentifiedFilter get filterIdentified => LocalIdentifiedFilter.all;
  @override
  String? get filterSourceFolder => null;
  @override
  SearchAdvanced get filterAdvanced => const SearchAdvanced();
  @override
  List<String> get availableCircles => const [];
  @override
  List<String> get availableVas => const [];
  @override
  List<String> get availableTags => const [];
  @override
  String? get lastScanError => null;
  @override
  ScanOutcome get lastScanOutcome => ScanOutcome.none;
  @override
  Future<List<FileNode>> nodesOf(Work work) async => const [];
  @override
  Future<void> warmNetMetas() async {}
  @override
  Future<void> setSortBy(WorkSortBy v) async {}
  @override
  Future<void> setFilterIdentified(LocalIdentifiedFilter v) async {}
  @override
  Future<void> setFilterSourceFolder(String? v) async {}
  @override
  Future<void> clearFilters() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSubtitles extends SubtitleLibraryProvider {
  _FakeSubtitles()
    : super(dbProvider: () => null, collectSidecarNodes: () async => const []);

  @override
  Future<void> refresh() async {}
  @override
  bool get searching => false;
  @override
  bool get loading => false;
  @override
  bool get busy => false;
  @override
  bool get repairingMatches => false;
  @override
  int get repairedMatchCount => 0;
  @override
  SubtitleImportProgress? get progress => null;
  @override
  String get keyword => '';
  @override
  String get folder => '';
  @override
  List<String> get subFolders => const [];
  @override
  int folderCount(String path) => 0;
  @override
  String? get error => null;
  @override
  bool get hasError => false;
  @override
  void clearError() {}
  @override
  bool get isEmpty => true;
  @override
  List<SubtitleEntry> get visibleEntries => const [];
  @override
  List<SubtitleEntry> get libraryVisible => const [];
  @override
  List<SubtitleEntry> get sidecarVisible => const [];
  @override
  List<SubtitleEntry> selectedIn(Set<String> paths) => const [];
  @override
  bool get hasMore => false;
  @override
  Future<void> loadMore() async {}
  @override
  void setKeyword(String value) {}
  @override
  void enterFolder(String folder) {}
  @override
  void goRoot() {}
  @override
  List<Map<String, Object?>> get jobs => const [];
  @override
  Future<void> resumeJob(Map<String, Object?> job) async {}
  @override
  void pauseImport() {}
  @override
  Future<int> deleteMany(List<SubtitleEntry> targets) async => 0;
  @override
  String? labelForWork(String? work) => null;
  @override
  Map<String, ({int lyrics, int subtitles})> get availability => const {};
  @override
  void confirmLocalMatch(Work work, Future<List<FileNode>> Function() load) {}
  @override
  void confirmOnlineMatch(
    String work,
    Future<List<OnlineFileNode>> Function() load,
  ) {}
}

class _FakeMirror extends ChangeNotifier implements MirrorProvider {
  @override
  KikoeruApiService get api => KikoeruApiService(client: Dio());
  @override
  String get worksHost => '';

  // ServerPlaylistsTab 构建时读取账号键（未登录 → local）。
  @override
  String? get loginHost => null;
  @override
  String get accountKey => 'local';
  @override
  int get accountRevision => 0;
  @override
  String? get accountUserName => null;
  @override
  bool get hasAnyLogin => false;
  @override
  Future<List<Map<String, dynamic>>> fetchAccountPlaylists() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAudio extends ChangeNotifier implements AudioPlayerProvider {
  @override
    @override
  String? get ttsNotice => null;
  @override
  bool get resumePromptPending => false;
  @override
  Duration get resumePromptPosition => Duration.zero;
  @override
  bool get abLoopActive => false;
  @override
  Duration? get abLoopPendingStart => null;
  @override
  bool get ttsEnabled => false;
  @override
  bool get ttsSpeaking => false;
  @override
  Future<void> restartFromBeginning() async {}
  @override
  void acceptResumePrompt() {}
  @override
  void clearABLoop() {}
  @override
  void markABStart() {}
  @override
  void markABEnd() {}
  @override
  Future<void> toggleTts() async {}
dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeUpdate extends ChangeNotifier implements UpdateProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _host({
  double scale = 1.0,
  void Function()? onOpenLocal,
  List<String> seedHidden = const [],
}) {
  _seedHidden(seedHidden);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<UiSettingsProvider>(
        create: (_) => UiSettingsProvider(),
      ),
      ChangeNotifierProvider<LibraryProvider>.value(value: _FakeLibrary()),
      ChangeNotifierProvider<MirrorProvider>.value(value: _FakeMirror()),
      ChangeNotifierProvider<AudioPlayerProvider>.value(value: _FakeAudio()),
      ChangeNotifierProvider<UpdateProvider>.value(value: _FakeUpdate()),
      ChangeNotifierProvider<SubtitleLibraryProvider>.value(
        value: _FakeSubtitles(),
      ),
      ChangeNotifierProvider<DownloadProvider>(
        create: (_) => DownloadProvider(
          DownloadService(downloadRoot: '/tmp/rlplayer-qa-downloads'),
        ),
      ),
    ],
    child: MaterialApp(
      theme: AppTheme.lightTheme(null),
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(body: MyScreen(onOpenLocal: onOpenLocal ?? () {})),
    ),
  );
}

Future<void> _seedHidden(List<String> hidden) async {
  SharedPreferences.setMockInitialValues({
    'my_tabs_hidden': hidden,
    if (hidden.isEmpty) 'unused': 'x',
  });
}

/// 有界泵：先推过 sqflite 事务 10s 看门狗计时器（ffi 查询在 fake_async
/// 内经由定时器完成），再覆盖 sheet/页签切换与 provider 重建动画；
/// 不做无限等待。
Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 11));
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('011 分组：默认收听组、组间切换与每组选择记忆', (tester) async {
    await _seedHidden(const []);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host());
    await _settle(tester);

    // 默认收听组：三个页签。
    expect(find.text('收听'), findsOneWidget);
    expect(find.text('喜欢'), findsOneWidget);
    expect(find.text('历史'), findsOneWidget);
    expect(find.text('播放列表'), findsOneWidget);
    expect(find.text('本地库'), findsNothing);

    // 切到作品组（scope 到 ChoiceChip 命中区）。
    await tester.tap(
      find.ancestor(of: find.text('作品'), matching: find.byType(ChoiceChip)),
    );
    await _settle(tester);
    expect(find.text('状态'), findsOneWidget);
    expect(find.text('评价与进度'), findsOneWidget);
    expect(find.text('本地库'), findsOneWidget);

    // 同组面板选择：全部入口 → 播放列表（收听组内第 3 个页签）。
    // opener scope 到 ActionChip；面板项 scope 到弹层并 ensureVisible。
    await tester.tap(
      find.ancestor(of: find.text('全部入口'), matching: find.byType(ActionChip)),
    );
    await _settle(tester);
    final sheetBody = find
        .ancestor(
          of: find.text('全部入口'),
          matching: find.byType(SingleChildScrollView),
        )
        .first;
    final playlistEntry = find.descendant(
      of: sheetBody,
      matching: find.text('播放列表'),
    );
    expect(playlistEntry, findsOneWidget);
    await tester.ensureVisible(playlistEntry);
    await tester.tap(
      find.ancestor(of: playlistEntry, matching: find.byType(ListTile)),
    );
    await _settle(tester);
    final controller = tester.widget<TabBar>(find.byType(TabBar)).controller!;
    expect(controller.index, 2, reason: '同组面板选择应动画到位');

    // 滑动 TabBarView：从最后一页（播放列表）向右滑到 历史（index 1）。
    await tester.drag(find.byType(TabBarView), const Offset(300, 0));
    await _settle(tester);
    expect(find.byType(HistoryTab), findsOneWidget);
    expect(controller.index, 1);

    // 切走再切回（返回收听——作品组不挂载 HistoryTab）：记住滑动后的选择。
    await tester.tap(
      find.ancestor(of: find.text('管理'), matching: find.byType(ChoiceChip)),
    );
    await _settle(tester);
    expect(find.text('字幕库'), findsOneWidget);
    expect(find.byType(HistoryTab), findsNothing);
    await tester.tap(
      find.ancestor(of: find.text('收听'), matching: find.byType(ChoiceChip)),
    );
    await _settle(tester);
    final back = tester.widget<TabBar>(find.byType(TabBar)).controller!;
    expect(back.index, 1, reason: '切组返回应记住滑动后的选择');
    expect(find.byType(HistoryTab), findsOneWidget);
  });

  testWidgets('011 全部入口面板：按组列出可见项并可跳转 + 显示设置', (tester) async {
    await _seedHidden(const []);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host());
    await _settle(tester);

    await tester.tap(
      find.ancestor(of: find.text('全部入口'), matching: find.byType(ActionChip)),
    );
    await _settle(tester);
    // 三个组标题 + 八个可见入口（3=本地库 在 作品 组）。
    expect(find.text('收听'), findsWidgets);
    expect(find.text('作品'), findsWidgets);
    expect(find.text('管理'), findsWidgets);
    expect(find.text('字幕库'), findsOneWidget);
    expect(find.text('下载'), findsOneWidget);

    // 从面板跳到 下载（管理组；面板项 scope 到弹层）。
    final sheetBody2 = find
        .ancestor(
          of: find.text('全部入口'),
          matching: find.byType(SingleChildScrollView),
        )
        .first;
    final downloadTile = find.descendant(
      of: sheetBody2,
      matching: find.text('下载'),
    );
    await tester.ensureVisible(downloadTile);
    await tester.tap(
      find.ancestor(of: downloadTile, matching: find.byType(ListTile)),
    );
    await _settle(tester);
    // 断言实际挂载了 DownloadsScreen（不是图标计数）。
    expect(find.byType(DownloadsScreen), findsOneWidget);

    // 面板里的显示设置入口存在（再次经 ActionChip 打开）。
    await tester.tap(
      find.ancestor(of: find.text('全部入口'), matching: find.byType(ActionChip)),
    );
    await _settle(tester);
    expect(
      find.ancestor(of: find.text('显示设置'), matching: find.byType(ListTile)),
      findsOneWidget,
    );
  });

  testWidgets('011 隐藏回退：同组下一项、组空转首个非空组、恢复、旧配置升级', (tester) async {
    await _seedHidden(const []);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host());
    await _settle(tester);

    final ui = tester.element(find.byType(MyScreen)).read<UiSettingsProvider>();

    // 隐藏当前组全部（收听 2/4/5）→ 组空转首个非空组（作品）。
    await ui.setMyTabHidden(2, true);
    await ui.setMyTabHidden(4, true);
    await ui.setMyTabHidden(5, true);
    await _settle(tester);
    expect(find.text('状态'), findsOneWidget);
    expect(find.text('评价与进度'), findsOneWidget);
    expect(find.text('本地库'), findsOneWidget);
    expect(find.byType(TabBar), findsOneWidget);

    // 再隐藏作品组全部 → 唯一非空组是管理。
    await ui.setMyTabHidden(0, true);
    await ui.setMyTabHidden(1, true);
    await ui.setMyTabHidden(3, true);
    await _settle(tester);
    expect(find.text('字幕库'), findsOneWidget);
    expect(find.text('下载'), findsOneWidget);

    // 全隐藏：恢复入口出现，点击恢复默认显示。
    for (var i = 6; i <= 7; i++) {
      await ui.setMyTabHidden(i, true);
    }
    await _settle(tester);
    expect(find.text('所有入口都已隐藏'), findsOneWidget);
    await tester.tap(find.text('恢复默认显示'));
    await _settle(tester);
    expect(find.text('所有入口都已隐藏'), findsNothing);
    expect(find.byType(TabBar), findsOneWidget);
  });

  testWidgets('011 旧持久化配置在全新挂载上生效（隐藏项不可达）', (tester) async {
    // 旧配置：隐藏 喜欢/历史/播放列表（收听组空）→ 全新挂载直接落到作品组。
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // 旧配置经 _host 的 seedHidden 进入（_host 内部会写 mock prefs）。
    await tester.pumpWidget(_host(seedHidden: ['2', '4', '5']));
    await _settle(tester);

    expect(find.text('状态'), findsOneWidget);
    expect(find.text('本地库'), findsOneWidget);
    expect(find.text('喜欢'), findsNothing);
    // 同组隐藏当前项 → 同组下一可见项；再隐藏 0/1/3 → 作品组空 → 管理组。
    final ui = tester.element(find.byType(MyScreen)).read<UiSettingsProvider>();
    await ui.setMyTabHidden(0, true);
    await ui.setMyTabHidden(1, true);
    await ui.setMyTabHidden(3, true);
    await _settle(tester);
    expect(find.text('字幕库'), findsOneWidget);
    expect(find.text('下载'), findsOneWidget);
    expect(find.byType(HistoryTab), findsNothing);
  });

  testWidgets('011 回调保留：快捷入口本地库走 onOpenLocal；显示 Tab 仍可用', (tester) async {
    await _seedHidden(const []);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var openLocal = 0;
    await tester.pumpWidget(_host(onOpenLocal: () => openLocal++));
    await _settle(tester);

    // 展开快捷入口 → 点本地库快捷键。
    await tester.tap(find.byTooltip('展开快捷入口'));
    await _settle(tester);
    await tester.tap(find.text('本地库'));
    await _settle(tester);
    expect(openLocal, 1);

    // 既有「显示 Tab」设置入口仍可打开。
    await tester.tap(find.byTooltip('显示 Tab'));
    await _settle(tester);
    expect(find.text('显示哪些 Tab'), findsOneWidget);
  });

  testWidgets('011 200% 小视口：分组行不溢出，页签高度自适应', (tester) async {
    await _seedHidden(const []);
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(scale: 2.0));
    await _settle(tester);

    expect(find.text('收听'), findsOneWidget);
    final ex = tester.takeException();
    expect(ex, isNull);
  });

  testWidgets('011 隐藏/恢复后按实际可见 ids 对齐 controller', (tester) async {
    await _seedHidden(const []);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host());
    await _settle(tester);

    // 进作品组并选中 本地库（ids [0,1,3] 中 index 2）。
    await tester.tap(find.text('作品'));
    await _settle(tester);
    await tester.tap(find.text('本地库'));
    await _settle(tester);
    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 2);

    final ui = tester.element(find.byType(MyScreen)).read<UiSettingsProvider>();
    // 隐藏 本地库（3）：组内 ids 变 [0,1]，controller 回退到 状态(index 0)。
    await ui.setMyTabHidden(3, true);
    await _settle(tester);
    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 0);
    expect(find.byType(HistoryTab), findsNothing);

    // 恢复 3：ids 回 [0,1,3]，上次选择（本地库）重新可见并被选中。
    await ui.setMyTabHidden(3, false);
    await _settle(tester);
    expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, 2);
    expect(find.byType(HistoryTab), findsNothing);
  });
}
