import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/online_models.dart';
import '../providers/library_provider.dart';
import '../providers/mirror_provider.dart';
import '../utils/paged_request_gate.dart';
import '../utils/paging.dart';

/// 在线列表的数据口径（T-D02）。
///
/// 对齐 KikoFlu 的 `DisplayMode.all / popular / recommended`，但只落地前两个：
/// recommended 端点实测游客 401，未登录时点进去只能是一片空白。UI 侧把
/// 第三个入口置灰并说明原因，而不是让它加载出一个空列表。
enum OnlineListMode {
  all('全部'),
  popular('热门'),
  recommended('推荐');

  const OnlineListMode(this.label);
  final String label;

  /// 游客能不能用（决定 UI 是否置灰）。
  bool availableFor(bool signedIn) => this != recommended || signedIn;
}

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

  /// 每页条数（T-E07）。asmr.one 实测接受任意 pageSize，服务端上限未知，
  /// 所以给 UI 的选项限定在这几个已验证值内。
  static const List<int> pageSizes = [20, 40, 80];
  int _pageSize = 20;
  int get pageSize => _pageSize;
  int get currentPage => _currentPage;
  int get totalPages => _totalPages;
  bool _loading = false;
  String? _error;

  OnlineListMode _mode = OnlineListMode.all;
  OnlineListMode get mode => _mode;

  /// 当前模式能不能用排序与分类筛选（T-D02）。
  ///
  /// 热门端点实测忽略 order/sort 与 subtitle 参数：不禁用的话，用户改了排序
  /// 看到的还是同一批结果，只会当成 bug。
  bool get modeSupportsFilters => _mode == OnlineListMode.all;

  /// 切列表模式：必须回第 1 页并作废在途请求。
  ///
  /// 不复用旧页号是因为 _totalPages 还是上一个模式的值（热门池只到 100 条），
  /// 拿它去夹新模式的页号会得到一个两不管的页。
  Future<void> setMode(OnlineListMode next) async {
    if (_mode == next) return;
    _mode = next;
    notifyListeners(); // 先重绘 chips 的禁用态，再发请求。
    await refresh();
  }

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

  /// 有下一页吗（分页语义，给「下一页」按钮用）。
  ///
  /// 旧的无限追加在此处有一条"totalPages 异常但上一页满载就继续"的保守兜底；
  /// 换成整页替换后它必须去掉 —— 那个兜底在分页语义下会放行一次
  /// `page = totalPages + 1` 的请求，服务端返回空列表，用户看到的是
  /// "下一页点了变空白"。totalPages 未知（≤1）时一律不许往前翻。
  bool get hasMore => canGoNext(_currentPage, _totalPages);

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
    await goToPage(1);
  }

  /// 翻到第 [page] 页（T-D01：分页语义 = **替换**当前列表，不是追加）。
  ///
  /// 与旧的无限追加互斥：两者并存时下拉一次会吃两页（用户在 10-07 明确
  /// 选择换成分页、关掉距底 400px 自动追加）。
  Future<void> goToPage(int page) async {
    final target = clampPage(page, _totalPages);
    if (_loading) return;
    final token = _gate.begin();
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      await _restorePageSize();
      // 热门模式：服务端忽略 order/subtitle（实测），所以这里不传，
      // 避免"改了排序却看到同一批结果"——UI 侧同步禁用这两个 chips。
      final result = _mode == OnlineListMode.popular
          ? await mirror.api.getPopularWorks(
              page: target, pageSize: _pageSize)
          : await mirror.api.getWorksFiltered(
              page: target,
              pageSize: _pageSize,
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
        debugPrint('[Online] 丢弃陈旧结果 第${result.currentPage}页'
            '（条件已切换，token $token 失效）');
        return;
      }
      mirror.reportRequestSuccess();
      // 分页模式下整页替换，不做跨页合并去重（那是追加语义的补丁）。
      _works = List.of(result.works);
      _currentPage = result.currentPage;
      _totalPages = result.totalPages;
      debugPrint('[Online] 第 $_currentPage/$_totalPages 页，'
          '${_works.length} 作品，每页 $_pageSize');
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

  /// 每页条数（T-E07）。改完直接回第 1 页：停在第 5 页换条数会导致
  /// "当前页超出总页数"，界面上是一片空白。
  Future<void> setPageSize(int size) async {
    if (!pageSizes.contains(size) || size == _pageSize) return;
    _pageSize = size;
    _pageSizeRestored = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_pageSizeKey, size);
    _totalPages = 1; // 条数变了，旧的总页数不再适用（见 clampPage 说明）。
    await goToPage(1);
  }

  static const String _pageSizeKey = 'online_page_size';
  bool _pageSizeRestored = false;

  /// 懒读每页条数：OnlineProvider 是同步构造的，异步读盘只能等在这里。
  Future<void> _restorePageSize() async {
    if (_pageSizeRestored) return;
    _pageSizeRestored = true;
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getInt(_pageSizeKey);
    if (saved != null && pageSizes.contains(saved)) _pageSize = saved;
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
