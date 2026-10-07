import 'package:flutter/foundation.dart';

import '../models/online_models.dart';
import '../providers/library_provider.dart';
import '../providers/mirror_provider.dart';
import '../utils/paged_request_gate.dart';

/// 详情缓存条目（带取得时间，用于 TTL）。
class _CachedDetail {
  _CachedDetail(this.work, this.fetchedAt);

  final OnlineWork work;
  final DateTime fetchedAt;
}

/// 在线模块状态（M12）：作品列表、分页、排序、已下载标识。
class OnlineProvider extends ChangeNotifier {
  OnlineProvider({required this.mirror, required this.library});

  final MirrorProvider mirror;
  final LibraryProvider library;

  /// 竞态闸门：换分类/换排序/刷新时在途旧结果一律作废。
  final PagedRequestGate _gate = PagedRequestGate();

  List<OnlineWork> _works = [];
  int _currentPage = 0;
  int _totalPages = 1;
  bool _loading = false;
  String? _error;

  /// 排序（PRD §5.12：发行日 / 评分 / 销量 / 价格）。
  String _order = 'release';

  /// 分类（用户清单 #2：0 全部 / 1 全年龄 / 2 R18 / 3 带字幕）。
  int _category = 0;
  int get category => _category;

  Future<void> setCategory(int value) async {
    if (_category == value) return;
    _category = value;
    await refresh();
  }

  /// 详情缓存（TTL 24h + 标记变更后主动失效）。
  ///
  /// 旧实现是进程内永久缓存：收藏/评分改完仍显示旧值，且重启即失效、
  /// 每次进详情页都重拉网络。
  static const Duration _detailTtl = Duration(hours: 24);
  final Map<int, _CachedDetail> _detailCache = {};

  /// 书签收藏状态（服务端同步；游客模式仅本地内存态）。
  final Set<int> _favoriteIds = {};
  bool favoritesLoaded = false;

  Set<int> get favoriteIds => Set.unmodifiable(_favoriteIds);

  Future<void> loadFavorites() async {
    if (favoritesLoaded) return;
    try {
      final works = await mirror.api.getFavorites();
      _favoriteIds
        ..clear()
        ..addAll(works.map((w) => w.id));
      favoritesLoaded = true;
      debugPrint('[Online] 书签加载: ${_favoriteIds.length} 个');
      notifyListeners();
    } catch (_) {
      // 游客/未登录或服务器无 /api/favourites（404）：
      // 置 loaded 避免每次进页重复请求；书签由 review marked 承担。
      favoritesLoaded = true;
    }
  }

  Future<void> toggleFavorite(int workId) async {
    final isFav = _favoriteIds.contains(workId);
    // 乐观更新。
    isFav ? _favoriteIds.remove(workId) : _favoriteIds.add(workId);
    notifyListeners();
    try {
      isFav
          ? await mirror.api.removeFromFavorites(workId)
          : await mirror.api.addToFavorites(workId);
    } catch (_) {
      // 回滚。
      isFav ? _favoriteIds.add(workId) : _favoriteIds.remove(workId);
      notifyListeners();
    }
  }

  List<OnlineWork> get favoriteWorks =>
      _works.where((w) => _favoriteIds.contains(w.id)).toList();

  /// 本地确认已取消收藏后同步内存集合（不再次发网络，2026-09-03）。
  void forgetFavorite(int workId) {
    if (_favoriteIds.remove(workId)) notifyListeners();
  }

  bool _showFavoritesOnly = false;
  bool get showFavoritesOnly => _showFavoritesOnly;
  void toggleFavoritesOnly() {
    _showFavoritesOnly = !_showFavoritesOnly;
    notifyListeners();
  }

  /// 展示列表：收藏模式时过滤书签作品。
  List<OnlineWork> get works =>
      List.unmodifiable(_showFavoritesOnly
          ? _works.where((w) => _favoriteIds.contains(w.id)).toList()
          : _works);
  bool get loading => _loading;
  String? get error => _error;
  String get order => _order;

  /// 保守分页：服务端 totalPages 异常（=当前页）但上一页满载时仍可继续。
  bool get hasMore {
    if (_currentPage < _totalPages) return true;
    if (_totalPages <= 1 && _works.length >= 20) return true;
    return false;
  }

  /// 已下载作品 RJ 号集合（在线封面墙角标，PRD §5.12）。
  Set<String> get downloadedRjCodes =>
      library.works.map((w) => w.rjCode).whereType<String>().toSet();

  /// 切换排序并重载。
  Future<void> setOrder(String order) async {
    if (_order == order) return;
    _order = order;
    await refresh();
  }

  Future<void> refresh() async {
    // 作废所有在途请求：否则旧分类的第 N 页结果会落进新分类的列表。
    _gate.invalidate();
    _works = [];
    _currentPage = 0;
    _totalPages = 1;
    _loading = false;
    notifyListeners();
    await loadMore();
  }

  /// 加载下一页（滚动加载）。
  Future<void> loadMore() async {
    if (!hasMore) return;
    final token = _gate.begin();
    _loading = true;
    _error = null;
    notifyListeners();

    try {
      final page = await mirror.api.getWorksFiltered(
        page: _currentPage + 1,
        order: _order,
        nsfw: switch (_category) {
          1 => 0,
          2 => 1,
          _ => null,
        },
        subtitle: _category == 3 ? 1 : null,
      );
      // 陈旧响应闸门：条件已变（或已刷新）→ 丢弃，不写进列表。
      if (!_gate.isCurrent(token)) {
        debugPrint('[Online] 丢弃陈旧结果 第${page.currentPage}页'
            '（条件已切换，token $token 失效）');
        return;
      }
      mirror.reportRequestSuccess();
      // 去重合并：服务端页间排序漂移会让同一作品出现在两页。
      _works = mergePagedItems(_works, page.works, idOf: (w) => w.id);
      _currentPage = page.currentPage;
      _totalPages = page.totalPages;
      debugPrint('[Online] 加载第 $_currentPage 页，共 ${_works.length} 作品');
    } catch (e) {
      if (!_gate.isCurrent(token)) return;
      mirror.reportRequestFailure();
      _error = '加载失败：$e';
      debugPrint('[Online] 加载失败: $e');
    } finally {
      if (_gate.isCurrent(token)) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  /// 作品详情（含文件树；TTL 缓存，[force] 跳过缓存）。
  Future<OnlineWork> getWorkDetail(int workId, {bool force = false}) async {
    final cached = _detailCache[workId];
    if (!force &&
        cached != null &&
        DateTime.now().difference(cached.fetchedAt) < _detailTtl) {
      return cached.work;
    }
    final work = await mirror.api.getWork(workId);
    mirror.reportRequestSuccess();
    // 拉取期间用户又刷新了列表 → 结果仍写入详情缓存（与列表无冲突）。
    _detailCache[workId] = _CachedDetail(work, DateTime.now());
    return work;
  }

  /// 主动失效详情缓存：标记/评分/收藏变更后必须调，
  /// 否则最长 24 小时显示旧状态（kikoflu invalidateWorkDetailCache 同款）。
  void invalidateDetailCache(int workId) {
    _detailCache.remove(workId);
  }

  /// 展开文件树中的全部音轨（扁平列表，用于播放队列）。
  List<OnlineFileNode> flattenAudioNodes(List<OnlineFileNode> nodes) {
    final result = <OnlineFileNode>[];
    for (final node in nodes) {
      if (node.isFolder) {
        result.addAll(flattenAudioNodes(node.children));
      } else if (node.isAudio) {
        result.add(node);
      }
    }
    return result;
  }

  /// 展开可下载文件：音频 + 字幕/歌词（本地为主：下载入库后字幕可用）。
  static const _downloadableExts = {
    '.mp3', '.m4a', '.flac', '.wav', '.ogg', '.opus',
    '.srt', '.vtt', '.lrc', '.txt',
  };

  List<OnlineFileNode> flattenDownloadable(List<OnlineFileNode> nodes) {
    final result = <OnlineFileNode>[];
    void walk(List<OnlineFileNode> list) {
      for (final node in list) {
        if (node.isFolder) {
          walk(node.children);
        } else if (node.title.contains('.') &&
            _downloadableExts.contains(node.title
                .substring(node.title.lastIndexOf('.'))
                .toLowerCase())) {
          result.add(node);
        }
      }
    }

    walk(nodes);
    return result;
  }

  void clearCache() => _detailCache.clear();
}
