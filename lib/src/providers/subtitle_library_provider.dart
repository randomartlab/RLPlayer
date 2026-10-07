import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/subtitle_entry.dart';
import '../models/work.dart';
import '../services/local_library_database.dart';
// 前缀导入：服务层的 importFiles / importFolder / importText /
// importArchiveFile 与本类同名方法撞名，不加前缀会写成自我递归。
import '../services/subtitle_library_service.dart' as lib;

const String _libraryFirstKey = 'subtitle_library_first';

/// 字幕库状态（T-H10）：合并视图 + 层级浏览 + 搜索 + 四种导入 + 改名/移动/删除。
///
/// 库连接与 sidecar 原料都用**闭包**注入（不是传 LibraryProvider）：
/// 1. 本类因此不依赖 Provider 层，可脱离 Flutter 树单测；
/// 2. `LibraryProvider.database` 是异步打开的（`_init()` 里才赋值），
///    构造时把值取走会永久停在 null —— 必须每次刷新时现取。
class SubtitleLibraryProvider extends ChangeNotifier {
  SubtitleLibraryProvider({
    required this.dbProvider,
    required this.collectSidecarNodes,
  }) {
    // 字幕库首选项在构造时就恢复：播放器（T-B06/B08）和字幕库 Tab 都读它，
    // 等 Tab 打开才恢复的话，冷启动直接进播放页会拿到默认值。
    unawaited(loadPreferences());
  }

  /// 用户本次会话内是否显式改过优先级。异步 load 回来后不能覆盖它
  /// （与 PreferencesProvider 同一类竞态，表现为"设置点了没生效"）。
  bool _libraryFirstSetByUser = false;

  /// 现取当前库连接（可能为 null：库还没打开完，此时只出磁盘侧数据）。
  final LocalLibraryDatabase? Function() dbProvider;

  /// 取本地库全部作品节点（sidecar 源的原料）。延迟求值：只在刷新时查库。
  final Future<List<FileNode>> Function() collectSidecarNodes;

  List<SubtitleEntry> _entries = const [];
  String _keyword = '';

  /// 当前浏览的库内目录（'' = 库根）。只对中央库条目分层。
  String _folder = '';

  bool _loading = true;
  String? _error;

  /// T-B08：字幕库匹配 优先 / 低于 同目录字幕。默认库优先——中央库那份
  /// 与音频解耦，重扫、改名、换目录都不丢。
  bool _libraryFirst = true;

  /// 从偏好恢复优先级开关（播放器也读这个值决定用哪份字幕）。
  Future<void> loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (_libraryFirstSetByUser) {
      debugPrint('[SubtitleLib] 用户本次已改过优先级，跳过 load 回写（防覆盖）');
      return;
    }
    final value = prefs.getBool(_libraryFirstKey) ?? true;
    if (value == _libraryFirst) return;
    _libraryFirst = value;
    _entries = lib.mergeEntries(
      libraryEntries,
      sidecarEntries,
      libraryFirst: value,
    );
    notifyListeners();
  }

  /// 当前生效的字幕优先级（播放器侧的唯一来源）。
  bool get subtitleLibraryFirst => _libraryFirst;

  List<SubtitleEntry> get entries => _entries;
  String get keyword => _keyword;
  String get folder => _folder;
  bool get loading => _loading;
  String? get error => _error;
  bool get libraryFirst => _libraryFirst;

  /// 搜索态：跨全部层级匹配（用户在找某个文件，不该被当前目录挡住）。
  bool get searching => _keyword.trim().isNotEmpty;

  bool get isEmpty => !_loading && _entries.isEmpty && _error == null;

  bool get hasError => _error != null;

  /// 当前这一屏要显示的条目。
  ///
  /// 层级浏览只对 [SubtitleSource.library] 生效：sidecar 条目在用户自己的
  /// 音频目录里，不属于字幕库的目录树，硬塞进层级会显示成"目录名是一串
  /// 绝对路径"的怪东西，所以它们恒定归到「音轨同目录」一组。
  List<SubtitleEntry> get visibleEntries {
    if (searching) return lib.filterEntries(_entries, _keyword);
    return _entries
        .where((e) =>
            e.source == SubtitleSource.sidecar || e.directory == _folder)
        .toList();
  }

  /// 当前目录下可点进去的子目录（库内层级）。
  List<String> get subFolders {
    if (searching) return const [];
    final prefix = _folder.isEmpty ? '' : '$_folder/';
    final names = <String>{};
    for (final entry in _entries) {
      if (entry.source != SubtitleSource.library) continue;
      final dir = entry.directory;
      if (!dir.startsWith(prefix) || dir == _folder) continue;
      final rest = dir.substring(prefix.length);
      final slash = rest.indexOf('/');
      names.add(slash < 0 ? rest : rest.substring(0, slash));
    }
    final list = names.toList()..sort();
    return list;
  }

  /// 某目录及其所有子层里的中央库条目数（层级列表的「N 条」）。
  ///
  /// 含深层：点进去之前就该知道这一支有多少，只数直属一层会显示成
  /// 「0 条」而下面其实挂着几个子目录。
  List<SubtitleEntry> entriesInFolder(String folder) {
    final prefix = folder.isEmpty ? '' : '$folder/';
    return _entries
        .where((e) =>
            e.source == SubtitleSource.library &&
            e.directory.startsWith(prefix))
        .toList();
  }

  /// 多选集合按当前列表顺序取回条目（已消失的自动忽略）。
  List<SubtitleEntry> selectedIn(Set<String> paths) => _entries
      .where((e) => paths.contains(e.path))
      .toList();

  List<SubtitleEntry> get libraryVisible =>
      visibleEntries.where((e) => e.source == SubtitleSource.library).toList();

  List<SubtitleEntry> get sidecarVisible =>
      visibleEntries.where((e) => e.source == SubtitleSource.sidecar).toList();

  /// 保证条目可用：冷启动直接进播放页时（T-B06）没人打开过字幕库 Tab，
  /// 那时 entries 是空的，自动匹配会静默失效。播放器取字幕前先调这个。
  ///
  /// 并发去重：Tab 首帧刷新与播放器首次取字幕可能同时发生，两次扫盘
  /// 不但浪费 IO，后完成的那次还会把先完成的结果覆盖成旧快照。
  Future<void> ensureLoaded() async {
    if (_loadedOnce && !_loading) return;
    final pending = _refreshFuture;
    if (pending != null) return pending;
    return refresh();
  }

  bool _loadedOnce = false;
  Future<void>? _refreshFuture;

  Future<void> refresh() {
    final pending = _refreshFuture;
    if (pending != null) return pending;
    final future = _refresh().whenComplete(() => _refreshFuture = null);
    _refreshFuture = future;
    return future;
  }

  Future<void> _refresh() async {
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final library = await lib.listLibraryEntries(db: dbProvider());
      final sidecar = lib.sidecarEntries(await collectSidecarNodes());
      _entries =
          lib.mergeEntries(library, sidecar, libraryFirst: _libraryFirst);
    } on lib.SubtitleLibraryException catch (e) {
      // 目录不可读这类可解释失败：错误上屏并给「改保存目录」入口，不白屏。
      _error = e.message;
      _entries = const [];
    } catch (e) {
      _error = '字幕库读取失败：$e';
      _entries = const [];
    }
    _loading = false;
    _loadedOnce = true;
    notifyListeners();
  }

  void setKeyword(String value) {
    if (_keyword == value) return;
    _keyword = value;
    notifyListeners();
  }

  /// 进入某一层；搜索态下先退出搜索，否则会停在搜索结果里点不动。
  void enterFolder(String folder) {
    _keyword = '';
    _folder = folder;
    notifyListeners();
  }

  void goUp() {
    if (_folder.isEmpty) return;
    final slash = _folder.lastIndexOf('/');
    _folder = slash < 0 ? '' : _folder.substring(0, slash);
    notifyListeners();
  }

  void goRoot() {
    if (_folder.isEmpty && !searching) return;
    _folder = '';
    _keyword = '';
    notifyListeners();
  }

  /// 库内已有目录（「移动到」选择器用）。走磁盘扫描那份：你在文件管理器里
  /// 手工建好、准备往里丢字幕的空目录，索引表里根本不存在。
  Future<List<String>> folders() async {
    try {
      return await lib.listLibraryFolders();
    } on lib.SubtitleLibraryException catch (e) {
      _error = e.message;
      notifyListeners();
      return const [];
    }
  }

  Future<String> currentRoot() => lib.SubtitleLibraryDirectory.resolve();

  Future<String?> savedRootOverride() =>
      lib.SubtitleLibraryDirectory.savedOverride();

  /// 改保存目录（null = 恢复默认公共目录）。
  Future<void> changeRoot(String? path) async {
    await lib.SubtitleLibraryDirectory.saveOverride(path);
    _folder = '';
    await refresh();
  }

  /// T-B08 开关。改优先级只需按新顺序重排现有条目，不必重扫盘。
  Future<void> setLibraryFirst(bool value) async {
    if (_libraryFirst == value) return;
    _libraryFirst = value;
    _libraryFirstSetByUser = true;
    _entries = lib.mergeEntries(
      libraryEntries,
      sidecarEntries,
      libraryFirst: value,
    );
    notifyListeners();
    // 播放器侧也读这个值，所以必须落盘：否则重启后 UI 显示"库优先"、
    // 实际播放仍按默认顺序，两边不一致最难查。
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_libraryFirstKey, value);
  }

  List<SubtitleEntry> get libraryEntries =>
      _entries.where((e) => e.source == SubtitleSource.library).toList();

  List<SubtitleEntry> get sidecarEntries =>
      _entries.where((e) => e.source == SubtitleSource.sidecar).toList();

  /// 为一条音轨找字幕（T-B06 入口）。找不到返回 null，不兜底给一条错的。
  SubtitleEntry? matchForAudio(String audioName) =>
      lib.matchLibraryEntryFor(audioName, _entries);

  void clearError() {
    if (_error == null) return;
    _error = null;
    notifyListeners();
  }

  // ---- 写操作 ----
  //
  // 每个都：执行 → 刷新 → 把结果交回 UI 提示。失败原因收敛进结果的
  // failed 列表（服务层抛 SubtitleLibraryException），调用点不必各写 try。

  Future<lib.SubtitleImportResult> importFiles(List<String> paths) =>
      _import(() => lib.importFiles(paths, db: dbProvider()));

  Future<lib.SubtitleImportResult> importFolderOf(String folderPath) =>
      _import(() => lib.importFolder(folderPath, db: dbProvider()));

  Future<lib.SubtitleImportResult> importArchive(String zipPath) =>
      _import(() => lib.importArchiveFile(zipPath, db: dbProvider()));

  Future<lib.SubtitleImportResult> importText({
    required String content,
    required String name,
    String? workHint,
  }) =>
      _import(() => lib.importText(
            content: content,
            name: name,
            workHint: workHint,
            db: dbProvider(),
          ));

  Future<lib.SubtitleImportResult> _import(
      Future<lib.SubtitleImportResult> Function() body) async {
    lib.SubtitleImportResult result;
    try {
      result = await body();
    } on lib.SubtitleLibraryException catch (e) {
      result = lib.SubtitleImportResult(
          imported: const [], failed: [e.message]);
    }
    // 失败原因必须带在返回值里，不能只存进 [_error]：下面的 refresh 会
    // 重置 _error，调用方读完 error 只会拿到 null —— 导入失败被提示成
    // 「导入完成」是这类时序最容易踩的坑。
    if (result.failed.isNotEmpty) _error = result.failed.first;
    await refresh();
    if (result.failed.isNotEmpty) _error = result.failed.first;
    return result;
  }

  Future<bool> delete(SubtitleEntry entry) async {
    final removed = await lib.deleteEntry(entry, db: dbProvider());
    await refresh();
    return removed;
  }

  Future<int> deleteMany(List<SubtitleEntry> targets) async {
    final removed = await lib.deleteEntries(targets, db: dbProvider());
    await refresh();
    return removed.length;
  }

  /// 改名/移动：失败返回 null 并把原因放进 [error]（UI 直接显示）。
  Future<SubtitleEntry?> rename(SubtitleEntry entry, String newName) =>
      _mutate(() => lib.renameEntry(entry, newName, db: dbProvider()));

  Future<SubtitleEntry?> move(SubtitleEntry entry, String targetFolder) =>
      _mutate(() => lib.moveEntry(entry, targetFolder, db: dbProvider()));

  Future<SubtitleEntry?> _mutate(
      Future<SubtitleEntry> Function() body) async {
    try {
      final result = await body();
      await refresh();
      return result;
    } on lib.SubtitleLibraryException catch (e) {
      _error = e.message;
      notifyListeners();
      return null;
    }
  }
}
