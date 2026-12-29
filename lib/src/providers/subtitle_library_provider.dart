import 'dart:async';
import 'dart:convert';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/subtitle_entry.dart';
import '../models/work.dart';
import '../models/online_models.dart';
import '../services/local_library_database.dart';
import '../services/subtitle_importer.dart';
import '../services/subtitle_reindexer.dart';
import '../services/subtitle_matcher.dart';
import '../services/online_file_paths.dart';
import '../services/work_identity.dart';
import '../services/import_background.dart';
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
class SubtitleLibraryProvider extends ChangeNotifier
    with WidgetsBindingObserver {
  SubtitleLibraryProvider({
    required this.dbProvider,
    required this.collectSidecarNodes,
  }) {
    // 字幕库首选项在构造时就恢复：播放器（T-B06/B08）和字幕库 Tab 都读它，
    // 等 Tab 打开才恢复的话，冷启动直接进播放页会拿到默认值。
    WidgetsBinding.instance.addObserver(this);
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
  List<({String name, int count})> _folders = [];
  Map<String, ({int lyrics, int subtitles})> _availability = {};
  List<Map<String, Object?>> _jobs = [];
  SubtitleImporter? _importer;
  SubtitleImportProgress? progress;
  int revision = 0;
  int totalCount = 0;
  bool busy = false;
  bool repairingMatches = false;
  int repairedMatchCount = 0;
  Future<void>? _repairFuture;
  SubtitleImporter? _legacyRecovery;
  bool _rebuildCancelled = false;
  bool _hasMore = false;
  bool _loadingMore = false;
  int _sidecarOffset = 0;
  bool _sidecarHasMore = false;
  Timer? _refreshTimer;
  bool _disposed = false;
  int _queryGeneration = 0;
  static const pageSize = 100;
  bool get hasMore => _hasMore || _sidecarHasMore;
  List<Map<String, Object?>> get jobs => _jobs;
  Map<String, ({int lyrics, int subtitles})> get availability => _availability;
  bool hasForWork(String? work) =>
      _availability.containsKey(canonicalWorkKey(work));
  final Map<String, bool> _matchedWorks = {};
  int _matchRevision = -1;
  final Set<String> _matchRequests = {};
  final List<Future<void> Function()> _matchQueue = [];
  int _matchActive = 0;
  void confirmLocalMatch(Work work, Future<List<FileNode>> Function() load) {
    if (_matchRevision != revision) {
      _matchRevision = revision;
      _matchRequests.clear();
      _matchedWorks.clear();
      _matchQueue.clear();
    }
    final key = canonicalWorkKey(work.rjCode);
    if (key == null ||
        !hasForWork(key) ||
        _matchRequests.contains('local:${work.id}:$revision'))
      return;
    final request = 'local:${work.id}:$revision';
    _matchRequests.add(request);
    final expected = revision;
    _matchQueue.add(() async {
      try {
        final entries = await entriesForWork(key);
        final nodes = await load();
        final audioPaths = nodes
            .where(
              (n) =>
                  !n.isDirectory &&
                  !n.isSubtitleFile &&
                  !n.isImageFile &&
                  !n.isVideoFile,
            )
            .map((n) => n.relativePath)
            .toList();
        final matched = nodes.any(
          (n) =>
              !n.isDirectory &&
              !n.isSubtitleFile &&
              !n.isImageFile &&
              !n.isVideoFile &&
              matchSubtitlePath(
                    n.relativePath,
                    entries,
                    pathOf: (e) => e.relativePath.isEmpty
                        ? e.matchingName
                        : e.relativePath,
                    nameOf: (e) => e.matchingName,
                    audioPaths: audioPaths,
                    allowNumberedAlignment: true,
                  ) !=
                  null,
        );
        if (expected == revision) recordWorkMatch(key, matched);
      } catch (_) {
        _matchRequests.remove(request);
      }
    });
    scheduleMicrotask(_pumpMatches);
  }

  void confirmOnlineMatch(
    String work,
    Future<List<OnlineFileNode>> Function() load,
  ) {
    if (_matchRevision != revision) {
      _matchRevision = revision;
      _matchRequests.clear();
      _matchedWorks.clear();
      _matchQueue.clear();
    }
    final key = canonicalWorkKey(work);
    if (key == null || !hasForWork(work) || _matchRequests.contains(key))
      return;
    _matchRequests.add(key);
    final expectedRevision = revision;
    _matchQueue.add(() async {
      try {
        final entries = await entriesForWork(work);
        final tree = await load();
        final paths = onlineFilePaths(tree);
        final audioPaths = paths.entries
            .where((e) => e.key.isAudio)
            .map((e) => e.value)
            .toList();
        final matched = audioPaths.any(
          (path) =>
              matchSubtitlePath(
                path,
                entries,
                pathOf: (e) =>
                    e.relativePath.isEmpty ? e.matchingName : e.relativePath,
                nameOf: (e) => e.matchingName,
                audioPaths: audioPaths,
                allowNumberedAlignment: true,
              ) !=
              null,
        );
        if (revision == expectedRevision) recordWorkMatch(work, matched);
      } catch (_) {
        _matchRequests.remove(key);
      }
    });
    scheduleMicrotask(_pumpMatches);
  }

  void _pumpMatches() {
    while (!_disposed && _matchActive < 2 && _matchQueue.isNotEmpty) {
      _matchActive++;
      _matchQueue.removeAt(0)().whenComplete(() {
        _matchActive--;
        _pumpMatches();
      });
    }
  }

  void recordWorkMatch(String work, bool matched) {
    final key = canonicalWorkKey(work);
    if (key == null || _matchedWorks[key] == matched) return;
    _matchedWorks[key] = matched;
    scheduleMicrotask(_notify);
  }

  String? labelForWork(String? work) {
    final a = _availability[canonicalWorkKey(work)];
    if (a == null) return null;
    final matched = _matchedWorks[canonicalWorkKey(work)] == true;
    return matched ? '本地·已匹配' : (a.subtitles > 0 ? '本地·已导入字幕' : '本地·已导入歌词');
  }

  int folderCount(String path) =>
      _folders.where((e) => e.name == path).firstOrNull?.count ?? 0;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<LocalLibraryDatabase> readyDatabase() async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (dbProvider() == null) {
      if (DateTime.now().isAfter(deadline)) {
        throw const lib.SubtitleLibraryException('作品库仍未就绪，请稍后重试');
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    return dbProvider()!;
  }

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
    _notify();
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

  bool get isEmpty =>
      !_loading &&
      totalCount == 0 &&
      _entries.isEmpty &&
      _folders.isEmpty &&
      _error == null;

  bool get hasError => _error != null;

  /// 当前这一屏要显示的条目。
  ///
  /// 层级浏览只对 [SubtitleSource.library] 生效：sidecar 条目在用户自己的
  /// 音频目录里，不属于字幕库的目录树，硬塞进层级会显示成"目录名是一串
  /// 绝对路径"的怪东西，所以它们恒定归到「音轨同目录」一组。
  List<SubtitleEntry> get visibleEntries {
    if (searching) return lib.filterEntries(_entries, _keyword);
    return _entries
        .where(
          (e) => e.source == SubtitleSource.sidecar || e.directory == _folder,
        )
        .toList();
  }

  /// 当前目录下可点进去的子目录（库内层级）。
  List<String> get subFolders =>
      searching ? const [] : _folders.map((e) => e.name).toList();

  /// 某目录及其所有子层里的中央库条目数（层级列表的「N 条」）。
  ///
  /// 含深层：点进去之前就该知道这一支有多少，只数直属一层会显示成
  /// 「0 条」而下面其实挂着几个子目录。
  List<SubtitleEntry> entriesInFolder(String folder) {
    final prefix = folder.isEmpty ? '' : '$folder/';
    return _entries
        .where(
          (e) =>
              e.source == SubtitleSource.library &&
              e.directory.startsWith(prefix),
        )
        .toList();
  }

  /// 多选集合按当前列表顺序取回条目（已消失的自动忽略）。
  List<SubtitleEntry> selectedIn(Set<String> paths) =>
      _entries.where((e) => paths.contains(e.path)).toList();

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
    if (pending != null) return pending.then((_) => refresh());
    final future = _refresh().whenComplete(() => _refreshFuture = null);
    _refreshFuture = future;
    return future;
  }

  Future<void> _refresh() async {
    final generation = ++_queryGeneration;
    _loading = true;
    _error = null;
    _notify();
    try {
      final database = await readyDatabase();
      await database.subtitles.ensure();
      final state = await database.subtitles.state();
      String? root;
      String? rootError;
      try {
        root = await lib.SubtitleLibraryDirectory.resolve();
      } catch (e) {
        rootError = '$e';
      }
      // A genuinely new library is scanned once. Existing indexes are read
      // immediately; explicit rebuild never destroys the current generation.
      final stats = await database.subtitles.stats();
      if (root != null && state.root == null && stats.count == 0 && !busy) {
        final dir = await lib.SubtitleLibraryDirectory.ensure();
        await rebuildSubtitleIndex(database.subtitles, dir.path);
      }
      _startMatchingRepair(database, root);
      final entries = await database.subtitles.query(
        folder: searching ? null : _folder,
        keyword: _keyword,
        limit: pageSize,
      );
      final folders = searching
          ? <({String name, int count})>[]
          : await database.subtitles.folders(_folder);
      final sidecars = await database.sidecarSubtitlePage(
        limit: pageSize,
        keyword: _keyword,
      );
      final availability = await database.subtitles.availability();
      final currentStats = await database.subtitles.stats();
      final jobs = await database.subtitles.jobs();
      if (generation != _queryGeneration || _disposed) return;
      _entries = [...entries, ...sidecars];
      _hasMore = entries.length == pageSize;
      _sidecarOffset = sidecars.length;
      _sidecarHasMore = sidecars.length == pageSize;
      _folders = folders;
      _availability = availability;
      totalCount = currentStats.count;
      _jobs = jobs;
      if (rootError != null) {
        _error = '字幕目录暂不可用，原有索引保留：$rootError';
      } else if (state.root != null && state.root != root) {
        _error = '当前字幕目录已变化，请执行重建；原有索引保留';
      }
      revision = (await database.subtitles.state()).revision;
    } catch (e) {
      if (generation == _queryGeneration) _error = '更新未完成，继续使用上次索引：$e';
    }
    if (generation == _queryGeneration) {
      _loading = false;
      _loadedOnce = true;
      _notify();
    }
  }

  void _startMatchingRepair(LocalLibraryDatabase database, String? root) {
    if (_repairFuture != null) return;
    repairingMatches = true;
    _repairFuture = database.subtitles
        .upgradeMatchingIndex(
          onProgress: (count) {
            repairedMatchCount = count;
            if (count % 2048 == 0) _notify();
          },
        )
        .then((_) async {
          repairingMatches = false;
          if (!_disposed) await refresh();
          if (_disposed || root == null) return;
          final recovery = _legacyRecovery = SubtitleImporter(
            database.subtitles,
          );
          final recovered = await recovery.recoverLegacyImports(
            root,
            cancelled: () => _disposed,
            onProgress: (_) {
              if (!_disposed && !repairingMatches) {
                repairingMatches = true;
                _notify();
              }
            },
          );
          _legacyRecovery = null;
          repairingMatches = false;
          if (!_disposed && recovered > 0) await refresh();
          _notify();
        })
        .catchError((Object e) {
          repairingMatches = false;
          _repairFuture = null;
          _error = '歌词自动对齐暂未完成，下次启动将继续：$e';
          _notify();
        });
  }

  Future<void> rebuild({bool allowEmpty = false}) async {
    if (busy) return;
    busy = true;
    _rebuildCancelled = false;
    _notify();
    String? failure;
    try {
      final database = await readyDatabase();
      final root = await lib.SubtitleLibraryDirectory.resolve();
      await rebuildSubtitleIndex(
        database.subtitles,
        root,
        allowEmpty: allowEmpty,
        cancelled: () => _rebuildCancelled,
        onProgress: (n) {
          progress = SubtitleImportProgress(
            imported: n,
            current: '正在构建新索引，原有索引仍可用',
          );
          _notify();
        },
      );
      progress = SubtitleImportProgress(
        state: 'completed',
        imported: (await database.subtitles.stats()).count,
        current: '索引更新完成',
      );
    } catch (e) {
      failure = '重建未完成，原有索引保留：$e';
      progress = SubtitleImportProgress(
        state: _rebuildCancelled ? 'paused' : 'failed',
        message: failure,
      );
    } finally {
      busy = false;
      await refresh();
      if (failure != null) _error = failure;
      _notify();
    }
  }

  Future<List<SubtitleEntry>> candidates(String? work, String audioName) async {
    final key = canonicalWorkKey(work);
    final database = await readyDatabase();
    await database.subtitles.upgradeMatchingIndex();
    if (key == null) {
      // 无 RJ 号的作品按曲名在库里找：只认名字归一后相等的条目，不按作品号猜。
      final all = await database.subtitles.query(limit: 2000);
      return all
          .where((e) => subtitleMatchRank(audioName, e.matchingName) > 0)
          .toList();
    }
    return database.subtitles.matchingCandidates(
      key,
      audioName,
      includeNumberedAlignment: true,
    );
  }

  Future<List<SubtitleEntry>> entriesForWork(String? work) async {
    final database = await readyDatabase();
    await database.subtitles.upgradeMatchingIndex();
    final key = canonicalWorkKey(work);
    if (key == null) {
      // 无 RJ 号：交给页面按音频名自己筛，库里可能一份也不相关。
      return database.subtitles.query(limit: 2000);
    }
    return database.subtitles.query(workKey: key);
  }

  Future<void> bindToWork(SubtitleEntry entry, String work) async {
    final key = canonicalWorkKey(work);
    if (key == null) throw const lib.SubtitleLibraryException('请输入有效作品号');
    final database = await readyDatabase();
    await database.subtitles.serialized(
      () => database.subtitles.bind(entry.path, key),
    );
    await refresh();
  }

  /// 音轨级手动关联（v1.13.1）：某首音轨固定用哪份字幕；不依赖作品号。
  Future<String?> trackLinkFor(String trackKey) async {
    final database = await readyDatabase();
    return database.subtitles.trackLink(trackKey);
  }

  Future<void> saveTrackLink({
    required String trackKey,
    String? workKey,
    String? audioName,
    String? relativePath,
    required String subtitlePath,
  }) async {
    final database = await readyDatabase();
    await database.subtitles.saveTrackLink(
      trackKey: trackKey,
      workKey: workKey,
      audioName: audioName,
      relativePath: relativePath,
      subtitlePath: subtitlePath,
    );
    revision++;
    notifyListeners();
    // 重索引可能改写作品级归属；音轨级关联不受影响。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed) refresh();
    });
  }

  Future<void> clearTrackLink(String trackKey) async {
    final database = await readyDatabase();
    await database.subtitles.clearTrackLink(trackKey);
    revision++;
    notifyListeners();
  }

  /// 调轴：按「音轨 + 字幕文件」分别保存。
  Future<int> offsetFor(String trackKey, String subtitleKey) async {
    if (trackKey.isEmpty || subtitleKey.isEmpty) return 0;
    final database = await readyDatabase();
    return database.subtitles.offsetFor(trackKey, subtitleKey);
  }

  Future<void> saveOffsetFor(
    String trackKey,
    String subtitleKey,
    int offsetMs,
  ) async {
    if (trackKey.isEmpty || subtitleKey.isEmpty) return;
    final database = await readyDatabase();
    await database.subtitles.saveOffset(trackKey, subtitleKey, offsetMs);
  }

  Future<void> loadMore() async {
    if (_loadingMore || !hasMore) return;
    _loadingMore = true;
    final generation = _queryGeneration;
    try {
      final database = await readyDatabase();
      final more = !_hasMore
          ? <SubtitleEntry>[]
          : await database.subtitles.query(
              folder: searching ? null : _folder,
              keyword: _keyword,
              limit: pageSize,
              offset: libraryEntries.length,
            );
      if (generation != _queryGeneration) return;
      final sidecars = _sidecarHasMore
          ? await database.sidecarSubtitlePage(
              limit: pageSize,
              offset: _sidecarOffset,
              keyword: _keyword,
            )
          : <SubtitleEntry>[];
      _sidecarOffset += sidecars.length;
      _sidecarHasMore = sidecars.length == pageSize;
      _entries = [..._entries, ...more, ...sidecars];
      _hasMore = more.length == pageSize;
      _notify();
    } finally {
      _loadingMore = false;
    }
  }

  void _scheduleCommittedRefresh() {
    if (_refreshTimer != null) return;
    _refreshTimer = Timer(const Duration(seconds: 12), () {
      _refreshTimer = null;
      if (!_disposed && busy) unawaited(refresh());
    });
  }

  void pauseImport() {
    _rebuildCancelled = true;
    _importer?.cancel();
    _legacyRecovery?.cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // User-started imports own a foreground service. App switching is not a
    // cancellation request; only the explicit pause action stops the worker.
  }

  Future<lib.SubtitleImportResult> importSources(
    List<String> paths, {
    String? resumeId,
  }) async {
    if (busy) {
      return lib.SubtitleImportResult(
        imported: const [],
        failed: const ['另一个字幕任务正在执行'],
      );
    }
    busy = true;
    _error = null;
    String? failure;
    var committed = -1;
    final background = ImportBackground();
    progress = const SubtitleImportProgress();
    _notify();
    try {
      final database = await readyDatabase();
      final root = await lib.SubtitleLibraryDirectory.ensure();
      await background.start(pauseImport);
      final importer = SubtitleImporter(database.subtitles);
      _importer = importer;
      final result = await importer.run(
        paths,
        root.path,
        resumeId: resumeId,
        onProgress: (value) {
          progress = value;
          background.update(value.summary);
          if (committed != value.imported + value.duplicates) {
            committed = value.imported + value.duplicates;
            _scheduleCommittedRefresh();
          }
          _notify();
        },
      );
      progress = result;
      return lib.SubtitleImportResult(
        imported: const [],
        importedCount: result.imported,
        duplicateCount: result.duplicates,
        rejectedCount: result.rejected,
        state: result.state,
        failed: result.errors > 0 || result.state == 'interrupted'
            ? [result.message ?? '部分条目失败']
            : const [],
      );
    } catch (e) {
      failure = '$e';
      progress = SubtitleImportProgress(state: 'interrupted', message: failure);
      return lib.SubtitleImportResult(imported: const [], failed: ['$e']);
    } finally {
      await background.stop();
      _importer = null;
      _refreshTimer?.cancel();
      _refreshTimer = null;
      busy = false;
      await refresh();
      if (failure != null) _error = failure;
      _notify();
    }
  }

  Future<void> resumeJob(Map<String, Object?> job) async {
    if (job['root'] != await lib.SubtitleLibraryDirectory.resolve()) {
      _error = '请先恢复任务原字幕目录，再继续';
      _notify();
      return;
    }
    final sources = (jsonDecode(job['sources'] as String) as List)
        .cast<String>();
    await importSources(sources, resumeId: job['id'] as String);
  }

  void setKeyword(String value) {
    if (_keyword == value) return;
    _keyword = value;
    unawaited(refresh());
  }

  /// 进入某一层；搜索态下先退出搜索，否则会停在搜索结果里点不动。
  void enterFolder(String folder) {
    _keyword = '';
    _folder = folder;
    unawaited(refresh());
  }

  void goUp() {
    if (_folder.isEmpty) return;
    final slash = _folder.lastIndexOf('/');
    _folder = slash < 0 ? '' : _folder.substring(0, slash);
    unawaited(refresh());
  }

  void goRoot() {
    if (_folder.isEmpty && !searching) return;
    _folder = '';
    _keyword = '';
    unawaited(refresh());
  }

  /// 库内已有目录（「移动到」选择器用）。走磁盘扫描那份：你在文件管理器里
  /// 手工建好、准备往里丢字幕的空目录，索引表里根本不存在。
  Future<List<String>> folders() async {
    try {
      return await lib.listLibraryFolders();
    } on lib.SubtitleLibraryException catch (e) {
      _error = e.message;
      _notify();
      return const [];
    }
  }

  Future<String> currentRoot() => lib.SubtitleLibraryDirectory.resolve();

  Future<String?> savedRootOverride() =>
      lib.SubtitleLibraryDirectory.savedOverride();

  /// 改保存目录（null = 恢复默认公共目录）。
  Future<void> changeRoot(String? path) async {
    if (busy) throw const lib.SubtitleLibraryException('请先暂停当前字幕任务');
    final before = await lib.SubtitleLibraryDirectory.savedOverride();
    busy = true;
    String? failure;
    _notify();
    try {
      await lib.SubtitleLibraryDirectory.saveOverride(path);
      final root = await lib.SubtitleLibraryDirectory.ensure();
      final db = await readyDatabase();
      await rebuildSubtitleIndex(db.subtitles, root.path);
      _folder = '';
    } catch (e) {
      await lib.SubtitleLibraryDirectory.saveOverride(before);
      failure = '切换字幕目录未完成，继续使用原目录：$e';
      rethrow;
    } finally {
      busy = false;
      await refresh();
      if (failure != null) {
        _error = failure;
        _notify();
      }
    }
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
    _notify();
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
    _notify();
  }

  // ---- 写操作 ----
  //
  // 每个都：执行 → 刷新 → 把结果交回 UI 提示。失败原因收敛进结果的
  // failed 列表（服务层抛 SubtitleLibraryException），调用点不必各写 try。

  Future<lib.SubtitleImportResult> importFiles(List<String> paths) =>
      importSources(paths);

  Future<lib.SubtitleImportResult> importFolderOf(String folderPath) =>
      importSources([folderPath]);

  Future<lib.SubtitleImportResult> importArchive(String zipPath) =>
      importSources([zipPath]);

  Future<lib.SubtitleImportResult> importText({
    required String content,
    required String name,
    String? workHint,
  }) => _import(
    () => lib.importText(
      content: content,
      name: name,
      workHint: workHint,
      db: dbProvider(),
    ),
  );

  Future<lib.SubtitleImportResult> _import(
    Future<lib.SubtitleImportResult> Function() body,
  ) async {
    lib.SubtitleImportResult result;
    try {
      final db = await readyDatabase();
      result = await db.subtitles.serialized(body);
    } on lib.SubtitleLibraryException catch (e) {
      result = lib.SubtitleImportResult(
        imported: const [],
        failed: [e.message],
      );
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
    final db = await readyDatabase();
    final removed = await db.subtitles.serialized(
      () => lib.deleteEntry(entry, db: db),
    );
    await refresh();
    return removed;
  }

  Future<int> deleteMany(List<SubtitleEntry> targets) async {
    final db = await readyDatabase();
    final removed = await db.subtitles.serialized(
      () => lib.deleteEntries(targets, db: db),
    );
    await refresh();
    return removed.length;
  }

  /// 改名/移动：失败返回 null 并把原因放进 [error]（UI 直接显示）。
  Future<SubtitleEntry?> rename(SubtitleEntry entry, String newName) =>
      _mutate(() => lib.renameEntry(entry, newName, db: dbProvider()));

  Future<SubtitleEntry?> move(SubtitleEntry entry, String targetFolder) =>
      _mutate(() => lib.moveEntry(entry, targetFolder, db: dbProvider()));

  Future<SubtitleEntry?> _mutate(Future<SubtitleEntry> Function() body) async {
    try {
      final db = await readyDatabase();
      final result = await db.subtitles.serialized(body);
      await refresh();
      return result;
    } on lib.SubtitleLibraryException catch (e) {
      _error = e.message;
      _notify();
      return null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _refreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _importer?.cancel();
    _legacyRecovery?.cancel();
    super.dispose();
  }
}
