import 'dart:async';
import '../services/blocklist.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../services/app_directories.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/net_meta.dart';
import '../models/library_file_state.dart';
import '../models/search_advanced.dart';
import '../models/work.dart';
import '../services/app_log.dart';
import '../services/file_change_guard.dart';
import '../services/local_library_database.dart';
import '../services/local_library_scanner.dart';
import '../services/scan_rules.dart';
import '../services/storage_permission.dart';
import '../services/work_identity.dart';

/// 去掉末尾的 `/`；`/` 与空串保持原样。
String normalizeRootPath(String path) {
  if (path.isEmpty || path == '/') return path;
  return path.replaceFirst(RegExp(r'/+$'), '');
}

/// 整个内部存储不能当扫描根：Android 11+ 列不出其他应用的
/// `Android/data`、`Android/obb`，且会把下载等无关目录扫成作品。
bool isWholeStorageRoot(String path) {
  final normalized = normalizeRootPath(path);
  return normalized == '/storage/emulated/0' ||
      normalized == '/sdcard' ||
      normalized == '/storage/self/primary';
}

/// 最近一次扫描的结局。
enum ScanOutcome { none, completed, failed, cancelled }

/// 识别状态筛选（本地库统一视图）。
enum LocalIdentifiedFilter { all, identified, unident }

/// 排序方式（作品库，PRD §5.4 排序/筛选）。
/// 本地作品排序维度（2026-09-02 新增网络元数据排序 + 正逆序）。
enum WorkSortBy {
  title,
  addedAt,
  rjCode,
  netRelease,
  duration,
  trackCount,
  netRating,
  netDlCount,
  netRateCount,
}

extension WorkSortByMeta on WorkSortBy {
  /// 是否需要先加载 NetMeta 才能得到稳定排序结果。
  bool get needsNetMeta =>
      this == WorkSortBy.netRating ||
      this == WorkSortBy.netDlCount ||
      this == WorkSortBy.netRateCount ||
      this == WorkSortBy.netRelease;
}

/// 本地库提供者：扫描根目录管理、扫描执行、作品列表、移出库、统计。
class LibraryProvider extends ChangeNotifier {
  static const String _rootsKey = 'scan_roots';

  LocalLibraryDatabase? _db;

  /// 供 M11 NetMeta 等服务复用（M2 单库设计）。
  LocalLibraryDatabase? get database => _db;

  List<String> _roots = [];
  List<Work> _works = [];

  // 本机喜欢（独立于 one 站收藏；v10，2026-09-03）。
  final Set<String> _likedRj = {};
  final Map<String, String> _likedTitles = {};

  /// 扫描状态。
  bool _scanning = false;
  String? _scanningPath;
  int _scanningFound = 0;

  List<String> get roots => List.unmodifiable(_roots);
  List<Work> get works => List.unmodifiable(_works);
  Set<String> get likedRjCodes => Set.unmodifiable(_likedRj);
  Map<String, String> get likedTitles => Map.unmodifiable(_likedTitles);
  bool get scanning => _scanning;
  String? get scanningPath => _scanningPath;
  int get scanningFound => _scanningFound;

  WorkSortBy sortBy = WorkSortBy.title;

  /// true = 降序（默认）；false = 升序。
  bool sortDescending = true;

  // ---- 筛选（本地库统一条件；2026-09-02 社团/CV/标签 + 2026-12-19 扩展）----
  LocalIdentifiedFilter filterIdentified = LocalIdentifiedFilter.all;
  String? filterSourceFolder;
  String? filterCircle;
  String? filterVas;
  final Set<String> filterTags = {};
  bool filterLikedOnly = false;
  bool filterHasLyric = false;
  bool filterHasSubtitle = false;
  SearchAdvanced filterAdvanced = const SearchAdvanced();

  // ---- 网络元数据（排序用；懒加载）----
  final Map<String, NetMeta> _netMetas = {};
  bool _netMetaLoaded = false;

  late final Future<void> ready;

  final LocalLibraryScanner Function(Directory coversDir) _scannerFactory;

  Object? _initError;

  LibraryProvider({
    LocalLibraryScanner Function(Directory coversDir)? scannerFactory,
  }) : _scannerFactory =
           scannerFactory ??
           ((coversDir) => LocalLibraryScanner(embeddedCoverDir: coversDir)) {
    _listenBlocklist();
    ready = _init();
  }

  void _listenBlocklist() {
    BlocklistStore.instance.addListener(notifyListeners);
  }

  @override
  void dispose() {
    BlocklistStore.instance.removeListener(notifyListeners);
    super.dispose();
  }

  LibraryProvider.forDatabase(
    LocalLibraryDatabase database, {
    Directory? coversDirectory,
    LocalLibraryScanner Function(Directory coversDir)? scannerFactory,
  }) : _scannerFactory =
           scannerFactory ??
           ((coversDir) => LocalLibraryScanner(embeddedCoverDir: coversDir)) {
    _db = database;
    _coversDirectory = coversDirectory;
    _listenBlocklist();
    ready = _reloadWorks();
  }

  Directory? _coversDirectory;

  Future<void> _init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = prefs.getStringList(_rootsKey) ?? [];
      final seen = <String>{};
      final dropped = <String>[];
      _roots = [];
      for (final raw in encoded) {
        final normalized = normalizeRootPath(raw);
        if (isWholeStorageRoot(normalized)) {
          dropped.add(raw);
          continue;
        }
        if (seen.add(normalized)) _roots.add(normalized);
      }
      if (dropped.isNotEmpty ||
          _roots.length != encoded.length ||
          !_sameRoots(encoded, _roots)) {
        await prefs.setStringList(_rootsKey, _roots);
      }
      if (dropped.isNotEmpty) {
        AppLog.instance.warn('KikoScan', '已移除整个内部存储扫描根：${dropped.join(' | ')}');
      }
      await _openDatabase();
      await _reloadWorks();
      await _loadLikes();
    } catch (e, st) {
      _initError = e;
      AppLog.instance.capture('KikoScan', e, st, details: '本地库初始化失败');
    }
    notifyListeners();
  }

  bool _sameRoots(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> _openDatabase() async {
    try {
      _db ??= await LocalLibraryDatabase.open();
      _initError = null;
    } catch (e, st) {
      _initError = e;
      AppLog.instance.capture('KikoScan', e, st, details: '本地库数据库打开失败');
    }
  }

  int statusRevision = 0;
  void statusChanged() {
    statusRevision++;
    notifyListeners();
  }

  Future<void> _loadLikes() async {
    final db = _db;
    if (db == null) return;
    final rows = await db.allLikes();
    _likedRj
      ..clear()
      ..addAll(rows.map((r) => r['rj_code'] as String));
    _likedTitles.clear();
    for (final r in rows) {
      _likedTitles[r['rj_code'] as String] = (r['title'] ?? '') as String;
    }
  }

  /// 作品来源文件夹标签：优先 source_root（扫描根）；旧数据按最长前缀
  /// 匹配扫描根推断；否则取作品目录的父目录名（2026-09-04）。
  String folderLabelOf(Work w) {
    final sr = w.sourceRoot;
    if (sr != null && sr.isNotEmpty) {
      return sr.split(RegExp(r'[/\\]')).last;
    }
    String? best;
    for (final r in _roots) {
      if (w.rootPath == r || w.rootPath.startsWith('$r/')) {
        if (best == null || r.length > best.length) best = r;
      }
    }
    if (best != null) return best.split(RegExp(r'[/\\]')).last;
    final seg = w.rootPath.split(RegExp(r'[/\\]'));
    return seg.length >= 2
        ? seg[seg.length - 2]
        : (seg.isNotEmpty ? seg.last : '');
  }

  /// 全部来源文件夹名（有作品的），供筛选 chips。
  List<String> get sourceFolders {
    final set = <String>{};
    for (final w in _works) {
      final label = folderLabelOf(w);
      if (label.isNotEmpty) set.add(label);
    }
    return set.toList()..sort();
  }

  bool isLiked(String rjCode) => _likedRj.contains(rjCode);

  /// 切换本机喜欢并落库。
  Future<void> toggleLike(String rjCode, String title) async {
    final db = _db;
    if (db == null) return;
    final liked = _likedRj.contains(rjCode);
    await db.setLiked(rjCode, title, liked: !liked);
    if (liked) {
      _likedRj.remove(rjCode);
      _likedTitles.remove(rjCode);
    } else {
      _likedRj.add(rjCode);
      _likedTitles[rjCode] = title;
    }
    notifyListeners();
  }

  Future<void> _reloadWorks() async {
    final db = _db;
    if (db == null) return;
    _works = await db.queryWorks();
    _netMetaLoaded = false;
    await _ensureNetMetas();
    _sortWorks();
  }

  /// 公开刷新（后台 NetMeta 回填含封面落盘后调用，2026-09-02）。
  Future<void> reloadWorks() async {
    await _reloadWorks();
    notifyListeners();
  }

  void _sortWorks() {
    int compare(Work a, Work b) {
      final primary = switch (sortBy) {
        WorkSortBy.title => a.title.toLowerCase().compareTo(
          b.title.toLowerCase(),
        ),
        WorkSortBy.addedAt => b.addedAt.compareTo(a.addedAt),
        WorkSortBy.rjCode => (a.rjCode ?? 'zzz').compareTo(b.rjCode ?? 'zzz'),
        WorkSortBy.netRelease =>
          (netMetaOf(b)?.netRelease?.millisecondsSinceEpoch ?? -1).compareTo(
            netMetaOf(a)?.netRelease?.millisecondsSinceEpoch ?? -1,
          ),
        WorkSortBy.duration => (b.durationSeconds ?? -1).compareTo(
          a.durationSeconds ?? -1,
        ),
        WorkSortBy.trackCount => b.trackCount.compareTo(a.trackCount),
        WorkSortBy.netRating => (netMetaOf(b)?.netRateAverage ?? -1).compareTo(
          netMetaOf(a)?.netRateAverage ?? -1,
        ),
        WorkSortBy.netDlCount => (netMetaOf(b)?.netDlCount ?? -1).compareTo(
          netMetaOf(a)?.netDlCount ?? -1,
        ),
        WorkSortBy.netRateCount => (netMetaOf(b)?.netRateCount ?? -1).compareTo(
          netMetaOf(a)?.netRateCount ?? -1,
        ),
      };
      if (primary != 0) return primary;
      // 同值稳定兜底，避免每次构建顺序漂移。
      final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      if (byTitle != 0) return byTitle;
      return a.id.compareTo(b.id);
    }

    final sorted = [..._works]..sort(compare);
    // 升序 = 反转（默认全部按"优/新在前"实现，toggle 反转）。
    _works = sortDescending ? sorted : sorted.reversed.toList();
  }

  Future<void> setSortBy(WorkSortBy value) async {
    sortBy = value;
    _sortWorks();
    notifyListeners();
  }

  Future<void> setSortDescending(bool value) async {
    sortDescending = value;
    _sortWorks();
    notifyListeners();
  }

  // ---- 筛选 ----

  bool get hasActiveFilters => activeFilterCount > 0;

  int get activeFilterCount {
    var count = 0;
    if (filterIdentified != LocalIdentifiedFilter.all) count++;
    if (filterSourceFolder != null) count++;
    if (filterCircle != null) count++;
    if (filterVas != null) count++;
    if (filterTags.isNotEmpty) count++;
    if (filterLikedOnly) count++;
    if (filterHasLyric) count++;
    if (filterHasSubtitle) count++;
    if (filterAdvanced.isActive) count++;
    return count;
  }

  /// 可用社团候选（本地 + 网络回填），去重排序。
  List<String> get availableCircles {
    final values = <String>{};
    for (final w in _works) {
      final local = w.circleName?.trim();
      if (local != null && local.isNotEmpty) values.add(local);
      final net = netMetaOf(w)?.netCircle?.trim();
      if (net != null && net.isNotEmpty) values.add(net);
    }
    return values.toList()..sort();
  }

  /// 可用 CV 候选（本地 + 网络回填），去重排序。
  List<String> get availableVas {
    final values = <String>{};
    for (final w in _works) {
      for (final va in w.vasNames) {
        final trimmed = va.trim();
        if (trimmed.isNotEmpty) values.add(trimmed);
      }
      for (final va in netMetaOf(w)?.netVas ?? const <String>[]) {
        final trimmed = va.trim();
        if (trimmed.isNotEmpty) values.add(trimmed);
      }
    }
    return values.toList()..sort();
  }

  /// 可用标签候选（本地 + 网络回填），去重排序。
  List<String> get availableTags {
    final values = <String>{};
    for (final w in _works) {
      for (final tag in w.tags) {
        final trimmed = tag.trim();
        if (trimmed.isNotEmpty) values.add(trimmed);
      }
      for (final tag in netMetaOf(w)?.netTags ?? const <String>[]) {
        final trimmed = tag.trim();
        if (trimmed.isNotEmpty) values.add(trimmed);
      }
    }
    return values.toList()..sort();
  }

  /// 应用筛选后的作品列表（本地/网络字段统一过滤，全部条件 AND）。
  List<Work> get visibleWorks {
    final blocked = BlocklistStore.instance;
    if (!hasActiveFilters) {
      if (blocked.isEmpty) return List.unmodifiable(_works);
      return List.unmodifiable(_works.where((w) => !blocked.hidesWork(w)));
    }
    return List.unmodifiable(
      _works.where((w) {
        if (blocked.hidesWork(w)) return false;
        switch (filterIdentified) {
          case LocalIdentifiedFilter.all:
            break;
          case LocalIdentifiedFilter.identified:
            if (w.rjCode == null) return false;
          case LocalIdentifiedFilter.unident:
            if (w.rjCode != null) return false;
        }
        if (filterSourceFolder != null &&
            folderLabelOf(w) != filterSourceFolder) {
          return false;
        }
        if (filterCircle != null && w.circleName != filterCircle) {
          // 兼容网络回填的社团名。
          final meta = netMetaOf(w);
          if (meta?.netCircle != filterCircle) return false;
        }
        if (filterVas != null &&
            !w.vasNames.contains(filterVas) &&
            !(netMetaOf(w)?.netVas.contains(filterVas) ?? false)) {
          return false;
        }
        if (filterTags.isNotEmpty &&
            !filterTags.every(
              (t) =>
                  w.tags.contains(t) ||
                  (netMetaOf(w)?.netTags.contains(t) ?? false),
            )) {
          return false;
        }
        if (filterLikedOnly && !(w.rjCode != null && isLiked(w.rjCode!))) {
          return false;
        }
        if (filterHasLyric && !w.hasLyric) return false;
        if (filterHasSubtitle &&
            !(w.hasSubtitle || (netMetaOf(w)?.siteHasSubtitle ?? false))) {
          return false;
        }
        if (filterAdvanced.isActive &&
            !applyLocalAdvanced(w, netMetaOf(w), filterAdvanced)) {
          return false;
        }
        return true;
      }),
    );
  }

  Future<void> setFilterIdentified(LocalIdentifiedFilter value) async {
    filterIdentified = value;
    notifyListeners();
  }

  Future<void> setFilterSourceFolder(String? value) async {
    filterSourceFolder = (value == null || value.trim().isEmpty) ? null : value;
    notifyListeners();
  }

  Future<void> setFilterCircle(String? value) async {
    filterCircle = value;
    notifyListeners();
  }

  Future<void> setFilterVas(String? value) async {
    filterVas = value;
    notifyListeners();
  }

  Future<void> toggleFilterTag(String tag) async {
    if (filterTags.contains(tag)) {
      filterTags.remove(tag);
    } else {
      filterTags.add(tag);
    }
    notifyListeners();
  }

  Future<void> setFilterLikedOnly(bool value) async {
    filterLikedOnly = value;
    notifyListeners();
  }

  Future<void> setFilterHasLyric(bool value) async {
    filterHasLyric = value;
    notifyListeners();
  }

  Future<void> setFilterHasSubtitle(bool value) async {
    filterHasSubtitle = value;
    notifyListeners();
  }

  Future<void> setFilterAdvanced(SearchAdvanced value) async {
    filterAdvanced = value;
    notifyListeners();
  }

  Future<void> clearFilters() async {
    filterIdentified = LocalIdentifiedFilter.all;
    filterSourceFolder = null;
    filterCircle = null;
    filterVas = null;
    filterTags.clear();
    filterLikedOnly = false;
    filterHasLyric = false;
    filterHasSubtitle = false;
    filterAdvanced = const SearchAdvanced();
    notifyListeners();
  }

  /// 作品的网络元数据（排序/筛选用）。
  NetMeta? netMetaOf(Work work) {
    if (work.rjCode == null) return null;
    return _netMetas[canonicalWorkKey(work.rjCode)];
  }

  /// 懒加载全部 NetMeta（首次按网络排序/筛选时触发）。
  Future<void> _ensureNetMetas() async {
    if (_netMetaLoaded || _db == null) return;
    final metas = await _db!.queryAllNetMeta();
    _netMetas.clear();
    for (final m in metas) {
      final key = canonicalWorkKey(m.rjCode) ?? m.rjCode;
      if (_netMetas[key] == null ||
          m.fetchedAt.isAfter(_netMetas[key]!.fetchedAt))
        _netMetas[key] = m;
    }
    _netMetaLoaded = true;
  }

  /// 排序切换到网络维度前的预热入口。
  Future<void> warmNetMetas() async {
    await _ensureNetMetas();
    _sortWorks();
    notifyListeners();
  }

  // ---- 扫描根目录管理（SAF 多目录语义，M2 为文件路径直访版）----

  /// 扫描根变化 = 在途扫描立刻作废（否则旧目录集合会覆盖新配置的结果）。
  void _invalidateScan(String reason) {
    if (_scanGeneration > 0 && _scanning) {
      debugPrint('[Library] 扫描作废（$reason）');
      _activeScanner?.cancelled = true;
    }
    _scanGeneration++;
  }

  Future<bool> addRoot(String path) async {
    await ready;
    final normalized = normalizeRootPath(path);
    if (isWholeStorageRoot(normalized)) return false;
    if (!await Directory(normalized).exists()) return false;
    if (_roots.contains(normalized)) return false;
    _roots.add(normalized);
    _invalidateScan('新增扫描根 $normalized');
    await _persistRoots();
    notifyListeners();
    return true;
  }

  Future<void> removeRoot(String path) async {
    await ready;
    final normalized = normalizeRootPath(path);
    _roots.remove(normalized);
    _invalidateScan('移除扫描根 $normalized');
    await _persistRoots();
    notifyListeners();
  }

  Future<void> _persistRoots() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_rootsKey, _roots);
  }

  // ---- 扫描（PRD §5.9：不阻塞 UI、进度可见、可取消）----

  LocalLibraryScanner? _activeScanner;

  /// 扫描代际号（见 rescan 内的代际校验）。
  int _scanGeneration = 0;

  /// 最近一次扫描的统计（供 UI 反馈"无添加"原因）。
  int _lastScannedWorks = 0;
  String? _lastScanError;
  ScanOutcome _lastScanOutcome = ScanOutcome.none;
  ScanSummary? _lastScanSummary;
  int _lastScanAdded = 0;

  int get lastScannedWorks => _lastScannedWorks;
  String? get lastScanError => _lastScanError;
  ScanOutcome get lastScanOutcome => _lastScanOutcome;
  ScanSummary? get lastScanSummary => _lastScanSummary;
  int get lastScanAdded => _lastScanAdded;

  bool _rescanQueued = false;
  Future<void>? _rescanFuture;

  /// 手动补录 RJ 号（详情页对未识别作品，2026-09-02）。
  Future<bool> setWorkRjCode(int workId, String rjCode) async {
    final db = _db;
    if (db == null) return false;
    await db.updateWorkRjCode(workId, rjCode.toUpperCase());
    await reloadWork(workId);
    return true;
  }

  Future<void> rescan() {
    _rescanQueued = true;
    return _rescanFuture ??= _drainRescans();
  }

  Future<void> _drainRescans() async {
    try {
      while (_rescanQueued) {
        _rescanQueued = false;
        await _runRescan();
      }
    } finally {
      _rescanFuture = null;
    }
  }

  Future<void> _runRescan() async {
    await ready;
    if (_db == null) await _openDatabase();
    final db = _db;
    if (db == null) {
      _lastScanOutcome = ScanOutcome.failed;
      _lastScanError = '本地库数据库不可用：${_initError ?? "未打开"}';
      _lastScanAdded = 0;
      notifyListeners();
      return;
    }
    if (_roots.isEmpty) {
      _lastScanOutcome = ScanOutcome.none;
      _lastScanSummary = null;
      _lastScanError = null;
      _lastScanAdded = 0;
      return;
    }

    _scanning = true;
    // 代际号：任何"扫描根变化 / 重新发起 / 取消"都会让它前进，
    // 从而让已过期扫描的结果不再写库。
    final generation = ++_scanGeneration;
    final rootsSnapshot = List<String>.of(_roots);
    final beforeCount = _works.length;
    _scanningPath = null;
    _scanningFound = 0;
    _lastScannedWorks = 0;
    _lastScanError = null;
    notifyListeners();

    LocalLibraryScanner? scanner;
    try {
      for (final root in rootsSnapshot) {
        if (await needsAllFilesAccess(root))
          throw StateError('存储权限不足，未扫描且保留原作品库。请开启所有文件访问权限后重试。');
        if (!await Directory(root).exists())
          throw StateError('扫描根目录不存在：$root。请到「识别与整理 → 扫描根目录」移除该目录，或恢复文件夹后重试。');
        if (!await canListDirectory(root))
          throw StateError('扫描根目录不可读：$root。请检查存储权限或目录是否可用后重试。');
      }
      if (generation != _scanGeneration) {
        _lastScanOutcome = ScanOutcome.cancelled;
        _lastScanError = null;
        _lastScanAdded = 0;
        return;
      }
      final coversDir =
          _coversDirectory ??
          Directory(
            p.join((await AppDirectories.dataDirectory()).path, 'covers'),
          );
      await coversDir.create(recursive: true);

      scanner = _scannerFactory(coversDir)
        ..onProgress = (path, found) {
          _scanningPath = path;
          _scanningFound = found;
          notifyListeners();
        };
      // 注入上次落库的文件指纹：没变的文件跳过元数据解析，变了的重新读取。
      try {
        scanner.knownFileStates.addAll(await db.loadLibraryFileStates());
      } catch (e) {
        debugPrint('[Library] 读取文件指纹失败，按首次扫描处理：$e');
      }
      _activeScanner = scanner;
      AppLog.instance.info(
        'KikoScan',
        '开始扫描 roots=${rootsSnapshot.join(' | ')}',
      );

      final scanned = await scanner.scanRoots(rootsSnapshot);
      await scanner.cleanOrphanEmbeddedCovers();
      _lastScanSummary = scanner.summary;
      // 代际校验：扫描期间扫描根被改动 / 用户又发起了新扫描 / 取消过，
      // 结果就是过期数据。此前只靠 `if (_scanning) return` 挡并发，
      // 但过期扫描仍会把旧集合 `replaceAll` 进库、把新目录的作品抹掉。
      if (generation != _scanGeneration) {
        debugPrint(
          '[Library] 丢弃过期扫描结果（代际 $generation 已作废，'
          '当前 $_scanGeneration，${scanned.length} 个作品未写库）',
        );
        _lastScanOutcome = ScanOutcome.cancelled;
        _lastScanError = null;
        _lastScanAdded = 0;
        return;
      }
      if (scanned.isEmpty && _works.isNotEmpty) {
        throw StateError('未读取到音频，已保留原作品库。请检查所有文件访问权限或目录是否可用。');
      }
      await db.replaceAll(scanned, preservePaths: scanner.summary.skippedPaths);
      await db.saveLibraryFileStates(scanner.fileStates.values);
      await _reloadWorks();
      _lastScannedWorks = scanned.length;
      _lastScanAdded = _works.length > beforeCount
          ? _works.length - beforeCount
          : 0;
      _lastScanOutcome = ScanOutcome.completed;
      _lastScanError = null;
      final s = scanner.summary;
      AppLog.instance.info(
        'KikoScan',
        '扫描完成 works=${scanned.length} added=$_lastScanAdded '
            'roots=${s.rootsScanned} dirs=${s.directoriesVisited} '
            'entries=${s.entriesSeen} audio=${s.audioFilesSeen} '
            'tiny=${s.tinyAudioSkipped} merged=${s.duplicateWorksMerged} '
            'skipped=${s.skippedDirectories} ${s.skippedPaths.join(' | ')}',
      );
    } catch (e, st) {
      _lastScanOutcome = ScanOutcome.failed;
      _lastScanSummary = scanner?.summary;
      _lastScanError = scanner?.summary.failedPath != null
          ? '$e（${scanner!.summary.failedPath}）'
          : e.toString();
      _lastScanAdded = 0;
      AppLog.instance.capture(
        'KikoScan',
        e,
        st,
        details:
            'roots=$rootsSnapshot failedPath=${scanner?.summary.failedPath}',
      );
    } finally {
      _activeScanner = null;
      _scanning = false;
      _scanningPath = null;
      notifyListeners();
    }
  }

  Future<int?> localWorkIdAt(String path) async {
    await ready;
    return _works.where((w) => w.rootPath == path).firstOrNull?.id;
  }

  /// Import one verified download, preserving every unrelated work and node ID.
  Future<int> importDownloadedWork(String path, String downloadRoot) async {
    await ready;
    final db = _db;
    if (db == null) throw StateError('本地库尚未就绪，请重试入库');
    final scanner = LocalLibraryScanner();
    final scanned = await scanner.scanRoots([path]);
    if (scanned.length != 1 || scanned.single.trackCount == 0) {
      throw StateError('下载目录未识别出完整作品，请重试');
    }
    scanned.single.sourceRoot = downloadRoot;
    await addRoot(downloadRoot);
    _invalidateScan('下载完成入库');
    await db.replaceAll(scanned, removeMissing: false);
    await db.saveLibraryFileStates(scanner.fileStates.values);
    await _reloadWorks();
    notifyListeners();
    return _works.firstWhere((w) => w.rootPath == path).id;
  }

  void cancelScan() {
    // 取消必须同时作废代际：否则 scanRoots 返回的**半截集合**
    // 会被 replaceAll 写进库，等于把没扫完的部分当成全部、抹掉既有作品。
    _rescanQueued = false;
    _invalidateScan('用户取消');
  }

  bool _changeCheckRunning = false;
  bool _emptyStateChecked = false;
  int _lightCheckRound = 0;

  /// 每隔这么多轮（约 30 秒）对全库补算一次抽样哈希，抓“大小与时间戳
  /// 都被原样保留”的替换。
  static const int _sampleEveryRounds = 8;

  /// 每隔这么多轮（约 8 秒）主动清点一次目录树。inotify 不会为后建的
  /// 子目录自动挂监听（新版本目录里的音频收不到事件），只能靠清点发现。
  static const int _discoverEveryRounds = 2;

  /// 轻量校验：比对已入库音频的大小/修改时间；近期窗口内的文件与周期
  /// 抽样轮再补算采样哈希。发现变化才触发重扫；扫描进行中直接跳过。
  Future<void> rescanIfChanged({Iterable<String>? touchedPaths}) async {
    await ready;
    final db = _db;
    if (db == null || _scanning || _roots.isEmpty) return;
    if (_rescanFuture != null || _changeCheckRunning) return;
    _changeCheckRunning = true;
    try {
      final Map<String, LibraryFileState> states;
      try {
        states = await db.loadLibraryFileStates();
      } catch (e) {
        debugPrint('[Library] 文件变更校验读取指纹失败：$e');
        return;
      }
      if (states.isEmpty) {
        // 升级后首次没有指纹：补扫一次建立基线。
        if (_emptyStateChecked) return;
        _emptyStateChecked = true;
        await rescan();
        return;
      }
      _lightCheckRound++;
      final sampleRound = _lightCheckRound % _sampleEveryRounds == 0;
      final touched = touchedPaths?.toSet();
      for (final state in states.values) {
        FileStat stat;
        try {
          stat = await File(state.path).stat();
        } on FileSystemException {
          await rescan();
          return;
        }
        if (stat.type == FileSystemEntityType.notFound) {
          await rescan();
          return;
        }
        final forced = touched?.contains(state.path) ?? false;
        if (FileChangeGuard.statDiffers(
          sizeBytes: state.sizeBytes,
          mtimeMs: state.mtimeMs,
          stat: stat,
        )) {
          await _settledThenRescan(state.path);
          return;
        }
        final checkHash =
            forced ||
            sampleRound ||
            FileChangeGuard.withinRecentWindow(state.mtimeMs);
        if (checkHash &&
            await FileChangeGuard.hashDiffers(state.path, state.sampleHash)) {
          await _settledThenRescan(state.path);
          return;
        }
      }
      // 目录事件里新出现的音频（还不在指纹表里）：立刻补扫。
      if (touched != null) {
        for (final path in touched) {
          if (states.containsKey(path)) continue;
          final ext = p.extension(path).toLowerCase();
          // 图片不进文件指纹表：新增或删除都要靠事件触发重扫，
          // 否则封面与画面舞台会一直停在旧图上。
          if (imageExtensions.contains(ext)) {
            await rescan();
            return;
          }
          if (!audioExtensions.contains(ext)) {
            continue;
          }
          if (await File(path).exists()) {
            await rescan();
            return;
          }
        }
      }
      if (_lightCheckRound % _discoverEveryRounds == 0 &&
          await _hasUnknownLibraryFiles(states)) {
        await rescan();
        return;
      }
    } finally {
      _changeCheckRunning = false;
    }
  }

  /// 目录树里是否存在指纹表之外的音频，或入库图片之外的新图/已消失的图
  /// （按扫描器同一套规则判类、跳隐藏项）。Android 的存储目录不一定送来
  /// 目录事件，图片靠这里定期清点才能在播放页实时出现。
  Future<bool> _hasUnknownLibraryFiles(
    Map<String, LibraryFileState> states,
  ) async {
    Set<String>? knownImages;
    try {
      knownImages = await _db?.loadKnownImagePaths();
    } catch (e) {
      debugPrint('[Library] 读取图片索引失败：$e');
    }
    if (knownImages != null) {
      for (final path in knownImages) {
        try {
          if (!await File(path).exists()) return true;
        } on FileSystemException {
          return true;
        }
      }
    }
    for (final root in _roots) {
      try {
        await for (final entity
            in Directory(root).list(recursive: true, followLinks: false)) {
          if (entity is! File) continue;
          final rel = p.relative(entity.path, from: root);
          if (rel.split(p.separator).any(isHiddenEntry)) continue;
          final kind = classifyFile(p.basename(entity.path));
          if (kind == FileClass.audio && !states.containsKey(entity.path)) {
            return true;
          }
          if (kind == FileClass.image &&
              knownImages != null &&
              !knownImages.contains(entity.path)) {
            return true;
          }
        }
      } on FileSystemException {
        // 这个根暂时不可读：跳过它，其余根继续清点。
      }
    }
    return false;
  }

  /// 目录事件触发的变更先等 300ms 看文件是否稳定；稳定才重扫，半截文件跳过。
  Future<void> _settledThenRescan(String path) async {
    final stable = await FileChangeGuard.stableStat(File(path));
    if (stable == null) return;
    await rescan();
  }

  // ---- 作品操作 ----

  Future<void> removeWork(Work work) async {
    final db = _db;
    if (db == null) return;
    await db.deleteWork(work.id, coverPath: work.coverPath);
    _works.removeWhere((w) => w.id == work.id);
    notifyListeners();
  }

  /// 重新读取单个作品（封面兜底回写后刷新显示）。
  Future<Work?> reloadWork(int workId) async {
    final db = _db;
    if (db == null) return null;
    final fresh = await db.queryWork(workId);
    if (fresh != null) {
      final index = _works.indexWhere((w) => w.id == workId);
      if (index >= 0) {
        _works[index] = fresh;
        notifyListeners();
      }
    }
    return fresh;
  }

  Future<List<FileNode>> nodesOf(Work work) async {
    final db = _db;
    if (db == null) return const [];
    return db.queryNodes(work.id);
  }

  /// 全库已关联歌词/字幕的音轨节点（字幕库 sidecar 源，T-H10）。
  ///
  /// 字幕库要全库视图，逐作品 nodesOf 会把 N 次查询串成一次进页面的等待。
  Future<List<FileNode>> nodesWithLyricOrSubtitle() async {
    final db = _db;
    if (db == null) return const [];
    return db.queryNodesWithLyricOrSubtitle();
  }

  Future<LibraryStats?> stats() async => _db?.stats();

  /// 同社团的其他本地作品（详情页推荐位，PRD §5.5 ⑪）。
  List<Work> relatedWorks(Work work, {int limit = 10}) {
    final circle = work.circleName;
    final blocked = BlocklistStore.instance;
    if (circle == null || circle.isEmpty) {
      // 无社团时回退到最近添加的其他作品。
      return _works
          .where((w) => w.id != work.id && !blocked.hidesWork(w))
          .toList()
          .take(limit)
          .toList();
    }
    final related = _works
        .where((w) => w.id != work.id && w.circleName == circle && !blocked.hidesWork(w))
        .toList();
    if (related.length < limit) {
      for (final other in _works) {
        if (other.id == work.id ||
            other.circleName == circle ||
            related.contains(other)) {
          continue;
        }
        related.add(other);
        if (related.length >= limit) break;
      }
    }
    return related.take(limit).toList();
  }
}

/// JSON 编解码辅助（根目录列表持久化格式预留）。
String encodeRoots(List<String> roots) => jsonEncode(roots);
