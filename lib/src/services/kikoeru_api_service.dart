import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../models/online_models.dart';

/// Kikoeru API 客户端（M12，KikoFlu `kikoeru_api_service.dart` 精简移植）。
///
/// 所有请求发往当前镜像实例；镜像选择由 `MirrorProvider` 负责，
/// 切换镜像时调用 [switchHost]。
class KikoeruApiService {
  KikoeruApiService() {
    _dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
      headers: {'Accept': 'application/json', 'Accept-Encoding': 'gzip'},
    ));
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) {
        // 官方站（api.asmr.*）走 WAF，非浏览器 UA 会被 403 拦掉；
        // 自建 kikoeru 用应用标识（对齐 kikoflu ServerUtils.isOfficialServer）。
        if (isOfficialHost(_host)) {
          options.headers['User-Agent'] = _browserUa;
          options.headers['Referer'] = 'https://www.asmr.one/';
          options.headers['Origin'] = 'https://www.asmr.one';
        } else {
          options.headers['User-Agent'] = 'RLPlayer';
        }
        // 登录/注册请求不得带旧会话（否则新账号会被旧 token 干扰）。
        final isAuthEndpoint = options.method == 'POST' &&
            (options.path.contains('/api/auth/me') ||
                options.path.contains('/api/auth/signup') ||
                options.path.contains('/api/auth/reg'));
        if (!isAuthEndpoint && _token != null && _token!.isNotEmpty) {
          options.headers['Authorization'] = 'Bearer $_token';
        }
        handler.next(options);
      },
      onError: (error, handler) async {
        // 连接超时重试一次（冷启动校验常见，避免把网络抖动当凭证失效）。
        if (error.type == DioExceptionType.connectionTimeout &&
            error.requestOptions.extra['retried'] != true) {
          error.requestOptions.extra['retried'] = true;
          try {
            return handler.resolve(await _dio.fetch(error.requestOptions));
          } catch (_) {
            return handler.next(error);
          }
        }
        handler.next(error);
      },
    ));
  }

  static const String _browserUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36';

  /// 官方站判定（含 asmr-100/200/300 镜像，关键字对齐 kikoflu）。
  static bool isOfficialHost(String? host) =>
      host != null && host.contains('api.asmr');

  late final Dio _dio;
  String? _host;
  String? _token;

  /// 各镜像已登录会话（规范化 base URL → token）。
  ///
  /// 关键修复（实机反馈 2026-10-05「退出再打开就要重新登录」）：
  /// 此前 `switchHost(host)` 省略 token 会把 `_token` 直接置 null
  /// （init 的第二参可选 = null），于是 withLoginHost / fetchWorkReviews
  /// 的 `finally { api.switchHost(prev) }` 一执行，整个会话内后续所有
  /// 直连 `api.*` 的请求都退化成游客（收藏 401、封面丢 ?token=）。
  /// 现在按 host 记忆 token：不带 token 参数 = 取该 host 记忆过的会话。
  final Map<String, String> _tokensByHost = {};

  /// 当前镜像 base URL（含 https:// 前缀）。
  String get host => _host ?? '';
  String? get token => _token;

  /// 切换镜像。[token] 传 null = 沿用该 host 已记忆的会话；
  /// 传空串 = 显式以游客身份访问该 host。
  void init(String host, [String? token]) {
    final normalized = normalizeHost(host);
    if (token != null) {
      if (token.isEmpty) {
        _tokensByHost.remove(normalized);
        _token = null;
      } else {
        _tokensByHost[normalized] = token;
        _token = token;
      }
    } else {
      _token = _tokensByHost[normalized];
    }
    _host = normalized;
    _dio.options.baseUrl = normalized;
  }

  void switchHost(String host, [String? token]) => init(host, token);

  /// 清除某 host 的已记忆会话（登出 / 凭证确认作废时）。
  void forgetToken(String host) {
    _tokensByHost.remove(normalizeHost(host));
    if (_host == normalizeHost(host)) _token = null;
  }

  static String normalizeHost(String host) {
    if (host.startsWith('http://') || host.startsWith('https://')) {
      return host;
    }
    return 'https://$host';
  }

  // ---- 健康检查 / 测速（PRD 决策 1：超时 5s，取响应时间） ----

  /// 返回镜像延迟（ms）；不可达返回 null。
  static Future<int?> healthCheck(String host) async {
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 5),
      validateStatus: (status) => status != null && status < 500,
    ));
    final sw = Stopwatch()..start();
    try {
      await dio.get('${normalizeHost(host)}/api/health');
      return sw.elapsedMilliseconds;
    } catch (_) {
      return null;
    } finally {
      dio.close();
    }
  }

  // ---- 账号 ----

  Future<OnlineUser> login(String name, String password) async {
    late final Response<dynamic> response;
    try {
      response = await _dio.post('/api/auth/me', data: {
        'name': name,
        'password': password,
      });
    } on DioException catch (e) {
      // 友好错误提示（实机反馈 2026-09-02：登录失败显示巨长黑色报错）。
      final status = e.response?.statusCode;
      String msg;
      switch (status) {
        case 401:
          msg = '用户名或密码错误';
        case 404:
          msg = '账号不存在';
        case 403:
          msg = '账号被禁止访问';
        default:
          msg = '网络错误或服务器不可达：${e.type.name}';
      }
      throw KikoeruApiException(msg, status);
    }
    final data = response.data as Map<String, dynamic>;
    final token = data['token'] as String?;
    if (token == null || token.isEmpty) {
      throw KikoeruApiException('登录失败：服务端未返回 token', null);
    }
    _token = token;
    if (_host != null) _tokensByHost[_host!] = token;
    debugPrint('[Auth][api] 登录成功 host=$_host token 长度=${token.length}');
    return OnlineUser(
      id: (data['id'] as num?)?.toInt() ?? 0,
      name: (data['name'] ?? name) as String,
    );
  }

  void logout() => forgetToken(_host ?? '');

  /// 会话校验（对齐 kikoflu `_refreshUserInfo`）：GET /api/auth/me 带 token。
  ///
  /// 这是"凭证是否仍有效"的权威判定端点——不能用业务端点代替：
  /// 业务端点可能因风控 403 / 端点缺失 404 / 空数据而误判成"登录失效"，
  /// 从而在每次冷启动时删掉本来有效的 token。
  Future<Map<String, dynamic>> getUserInfo() async {
    final response = await _dio.get('/api/auth/me');
    final data = response.data;
    if (data is Map) return Map<String, dynamic>.from(data);
    throw KikoeruApiException('会话校验返回格式异常', response.statusCode);
  }

  // ---- 作品列表（游客可浏览） ----

  /// order: release / rating / dl_count / price（PRD §5.12 排序）。
  Future<OnlineWorksPage> getWorks({
    int page = 1,
    int pageSize = 20,
    String order = 'release',
    String sort = 'desc',
  }) async {
    final response = await _dio.get('/api/works', queryParameters: {
      'page': page,
      'pageSize': pageSize,
      'order': order,
      'sort': sort,
      'subtitle': 0,
    });
    final data = response.data as Map<String, dynamic>;
    final pagination = (data['pagination'] ?? {}) as Map<String, dynamic>;
    final works = ((data['works'] ?? []) as List)
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
    // asmr.one 实测返回 {currentPage, pageSize, totalCount}（无 totalPages），
    // 用 totalCount/pageSize 推导；兼容直接返回 totalPages 的镜像。
    final currentPage = (pagination['currentPage'] as num?)?.toInt() ?? page;
    final totalCount =
        (pagination['totalCount'] ?? pagination['totalItems'] as num?)
                ?.toInt() ??
            works.length;
    final explicitTotalPages = (pagination['totalPages'] as num?)?.toInt();
    final totalPages = explicitTotalPages ??
        (pageSize > 0 ? (totalCount / pageSize).ceil() : 1);
    return OnlineWorksPage(
      works: works,
      currentPage: currentPage,
      totalPages: totalPages,
      totalItems: totalCount,
    );
  }

  // ---- 作品详情（含文件树） ----

  Future<OnlineWork> getWork(int workId) async {
    final response = await _dio.get('/api/work/$workId?v=2');
    return OnlineWork.fromJson(response.data as Map<String, dynamic>);
  }

  // ---- 文件树（独立接口，PRD §5.12 音轨树） ----

  Future<List<OnlineFileNode>> getTracks(int workId) async {
    final response = await _dio.get('/api/tracks/$workId');
    return ((response.data as List?) ?? const [])
        .map((node) => OnlineFileNode.fromJson(node as Map<String, dynamic>))
        .toList();
  }

  /// 作品列表（带分类参数：nsfw 年龄分级 / subtitle 字幕过滤）。
  Future<OnlineWorksPage> getWorksFiltered({
    int page = 1,
    int pageSize = 20,
    String order = 'release',
    String sort = 'desc',
    int? nsfw,
    int? subtitle,
  }) async {
    final response = await _dio.get('/api/works', queryParameters: {
      'page': page,
      'pageSize': pageSize,
      'order': order,
      'sort': sort,
      'subtitle': subtitle ?? 0,
      'nsfw': ?nsfw,
    });
    final data = response.data as Map<String, dynamic>;
    final pagination = (data['pagination'] ?? {}) as Map<String, dynamic>;
    final works = ((data['works'] ?? []) as List)
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
    final currentPage = (pagination['currentPage'] as num?)?.toInt() ?? page;
    final totalCount =
        (pagination['totalCount'] ?? pagination['totalItems'] as num?)
                ?.toInt() ??
            works.length;
    final explicitTotalPages = (pagination['totalPages'] as num?)?.toInt();
    final totalPages = explicitTotalPages ??
        (pageSize > 0 ? (totalCount / pageSize).ceil() : 1);
    return OnlineWorksPage(
      works: works,
      currentPage: currentPage,
      totalPages: totalPages,
      totalItems: totalCount,
    );
  }

  /// 关键词搜索（在线标签过滤：标签名作关键词）。
  Future<List<OnlineWork>> searchWorks(String keyword,
      {int page = 1, int pageSize = 20}) async {
    final encoded = Uri.encodeComponent(keyword);
    final response = await _dio.get('/api/search/$encoded',
        queryParameters: {
          'page': page,
          'pageSize': pageSize,
          'order': 'release',
          'sort': 'desc',
        });
    final data = response.data as Map<String, dynamic>;
    return (((data['works'] ?? const []) as List))
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
  }

  /// 全部标签（搜索选择器；按使用数排序——API 无 count 排序参数，
  /// 实测返回字母序，2026-09-02 客户端排序兜底）。
  Future<List<Map<String, dynamic>>> getAllTags() async {
    final response = await _dio.get('/api/tags/',
        queryParameters: {'pageSize': 500});
    final data = response.data;
    return _sortByCount(data is List ? data : (data as Map)['tags']);
  }

  /// 全部声优（搜索选择器；按作品数客户端排序）。
  Future<List<Map<String, dynamic>>> getAllVas() async {
    final response = await _dio.get('/api/vas/',
        queryParameters: {'pageSize': 1000});
    final data = response.data;
    return _sortByCount(data is List ? data : (data as Map)['vas']);
  }

  /// 全部社团（搜索选择器；按作品数客户端排序）。
  Future<List<Map<String, dynamic>>> getAllCircles() async {
    final response = await _dio.get('/api/circles/',
        queryParameters: {'pageSize': 1000});
    final data = response.data;
    return _sortByCount(data is List ? data : (data as Map)['circles']);
  }

  /// 按 count 字段降序（选择器「作品量优先」而非 A-Z，实机反馈 2026-09-02）。
  static List<Map<String, dynamic>> _sortByCount(dynamic raw) {
    return ((raw as List? ?? const [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList())
      ..sort((a, b) => ((b['count'] as num?) ?? 0)
          .compareTo((a['count'] as num?) ?? 0));
  }

  /// 作品评论（需登录 token；游客返回 null，2026-09-02）。
  ///
  /// 轮询多个候选端点（review / reviews / works/{id}/reviews），
  /// 取首个非空（2026-09-02 实测：kikoeru 不同部署端点不一致）。
  /// 404 = 无评论/未收录 → 空列表。
  Future<List<Map<String, dynamic>>?> getWorkReviews(int workId,
      {int page = 1, int pageSize = 20}) async {
    if (_token == null || _token!.isEmpty) return null;
    final endpoints = [
      '/api/review/$workId',
      '/api/reviews/$workId',
      '/api/works/$workId/reviews',
    ];
    for (final ep in endpoints) {
      try {
        final response = await _dio.get(ep,
            queryParameters: {'page': page, 'pageSize': pageSize});
        final extracted = _extractReviewList(response.data);
        if (extracted.isNotEmpty) {
          return extracted;
        }
        if (response.data is Map) {
          final keys = (response.data as Map).keys.take(12).toList();
          debugPrint('[Review] $ep 响应键 $keys 无条目');
        }
      } on DioException catch (e) {
        if (e.response?.statusCode == 404 || e.response?.statusCode == 401) {
          debugPrint('[Review] $ep -> ${e.response?.statusCode}');
          continue; // 该端点无数据/无权限 → 试下一个。
        }
        debugPrint('[Review] $ep 异常: $e');
        continue;
      }
    }
    return const [];
  }

  /// 评论列表多 key 递归提取（reviews/comments/data/items/results）。
  static List<Map<String, dynamic>> _extractReviewList(dynamic data) {
    final out = <Map<String, dynamic>>[];
    void walk(dynamic node) {
      if (node is List) {
        for (final item in node) {
          if (item is Map) {
            // 条目可能直接是评论，也可能包在 'review'/'comment' 下。
            final inner = (item['review'] ?? item['comment']) is Map
                ? (item['review'] ?? item['comment']) as Map
                : item;
            out.add(Map<String, dynamic>.from(inner));
          } else {
            walk(item);
          }
        }
      } else if (node is Map) {
        const keys = [
          'reviews', 'comments', 'data', 'items', 'results', 'list',
        ];
        for (final k in keys) {
          if (node[k] != null) walk(node[k]);
        }
      }
    }

    walk(data);
    // 去重（id/time+rating 相同判重）。
    final seen = <String>{};
    return out.where((m) {
      final id =
          '${m['id'] ?? m['time'] ?? m['rating']}_${m['comment'] ?? ''}';
      return seen.add(id);
    }).toList();
  }

  /// 声优的全部作品（搜索按 CV 选取后检索）。
  Future<List<OnlineWork>> getVaWorks(String vaId,
      {int page = 1, int pageSize = 20}) async {
    final response = await _dio.get('/api/vas/$vaId/works',
        queryParameters: {'page': page, 'pageSize': pageSize});
    final data = response.data as Map<String, dynamic>;
    return (((data['works'] ?? const []) as List))
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
  }

  /// 社团作品（分页 + 排序；社团模式页，2026-09-02）。
  Future<List<OnlineWork>> getCircleWorksPage(int circleId, int page,
      {int pageSize = 20, String order = 'release'}) async {
    final response = await _dio.get('/api/circles/$circleId/works',
        queryParameters: {
          'page': page,
          'pageSize': pageSize,
          'order': order,
          'sort': 'desc',
        });
    final data = response.data as Map<String, dynamic>;
    return (((data['works'] ?? const []) as List))
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
  }

  /// 同社团作品（本地详情页网络相关推荐，M5 用户需求）。
  Future<List<OnlineWork>> getCircleWorks(int circleId,
      {int pageSize = 10}) async {
    final response = await _dio.get('/api/circles/$circleId/works',
        queryParameters: {
          'page': 1,
          'pageSize': pageSize,
          'order': 'release',
          'sort': 'desc',
        });
    final data = response.data as Map<String, dynamic>;
    return (((data['works'] ?? data['pagination']?['works']) as List? ?? const []))
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
  }

  // ---- 收藏（服务端书签） ----

  Future<List<OnlineWork>> getFavorites({int page = 1}) async {
    final response = await _dio.get('/api/favourites', queryParameters: {
      'page': page,
      'pageSize': 20,
    });
    final data = response.data as Map<String, dynamic>;
    return (((data['works'] ?? data['favourites'] ?? []) as List))
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
  }

  Future<void> addToFavorites(int workId) =>
      _dio.put('/api/favourites/$workId');

  Future<void> removeFromFavorites(int workId) =>
      _dio.delete('/api/favourites/$workId');

  // ---- 作品标记/进度/评分（kikoeru /api/review 协议，2026-09-03）----
  // progress 取值与 kikoflu 一致：marked(想听)/listening/replayed/listened 见下。

  /// 写当前用户对该作品的标记（进度）+ 评分 + 评语。
  Future<void> saveReviewProgress(
    int workId, {
    String? progress,
    int? rating,
    String? reviewText,
  }) async {
    final data = <String, dynamic>{'work_id': workId};
    if (progress != null) data['progress'] = progress;
    if (rating != null) data['rating'] = rating;
    if (reviewText != null) data['review_text'] = reviewText;
    await _dio.put('/api/review', data: data);
  }

  /// 移除当前用户对该作品的标记（进度/评分/评语一并清除）。
  Future<void> deleteReview(int workId) async {
    await _dio.delete('/api/review', queryParameters: {'work_id': workId});
  }

  /// 当前用户标记列表（我的收藏/进度；filter 可选：marked/listening/…）。
  Future<List<Map<String, dynamic>>> fetchMyReviews({
    int page = 1,
    int pageSize = 20,
    String? filter,
  }) async {
    final query = <String, dynamic>{
      'page': page,
      'pageSize': pageSize,
      'order': 'updated_at',
      'sort': 'desc',
    };
    if (filter != null && filter.isNotEmpty) query['filter'] = filter;
    final response = await _dio.get('/api/review', queryParameters: query);
    final data = response.data;
    if (data is Map<String, dynamic>) {
      for (final key in const ['reviews', 'works', 'data', 'items', 'list']) {
        final list = data[key];
        if (list is List) return list.cast<Map<String, dynamic>>();
      }
    }
    return const [];
  }

  // ---- 账号播放列表（kikoeru/kikoflu 协议，2026-09-03）----

  /// 拉当前用户播放列表。优先 /api/playlist/get-playlists 风格
  /// （现代 kikoeru-express），失败回退 GET /api/playlists（官方风格）。
  Future<List<Map<String, dynamic>>> getAccountPlaylists() async {
    // 风格一：get-playlists 分页返回。
    try {
      final resp = await _dio.get('/api/playlist/get-playlists',
          queryParameters: {'page': 1, 'pageSize': 100, 'filterBy': 'all'});
      final data = resp.data;
      if (data is Map<String, dynamic>) {
        for (final key in const ['playlists', 'list', 'data', 'items']) {
          final l = data[key];
          if (l is List && l.isNotEmpty) {
            return l.cast<Map<String, dynamic>>();
          }
        }
        final l = data['playlists'];
        if (l is List) return l.cast<Map<String, dynamic>>();
      }
    } catch (_) {/* fallthrough */}
    // 风格二：官方 GET /api/playlists（可能直接是列表）。
    final resp = await _dio.get('/api/playlists');
    final data = resp.data;
    if (data is List) return data.cast<Map<String, dynamic>>();
    if (data is Map<String, dynamic>) {
      for (final key in const ['playlists', 'list', 'data', 'items']) {
        final l = data[key];
        if (l is List) return l.cast<Map<String, dynamic>>();
      }
    }
    return const [];
  }

  /// 新建播放列表并返回 id（未解析出 id 时返回 null）。
  Future<String?> createPlaylist(String name) async {
    final resp = await _dio.post('/api/playlist/create-playlist',
        data: {'name': name, 'privacy': 0, 'locale': 'zh-CN', 'works': []});
    final data = resp.data;
    if (data is Map<String, dynamic>) {
      final id = data['id'] ?? data['playlist_id'] ?? data['data']?['id'];
      if (id != null) return id.toString();
    }
    return null;
  }

  /// 添加作品（works 传 RJ 数字字符串）到账号播放列表。
  Future<void> addWorksToPlaylist(
      String playlistId, List<String> works) async {
    await _dio.post('/api/playlist/add-works-to-playlist',
        data: {'id': playlistId, 'works': works});
  }

  /// 歌单内作品（/api/playlist/get-playlist-works）。
  /// 分页拉取直到取完（服务器常见每页 12/20；2026-09-04 反馈只返回 12 条）。
  Future<List<Map<String, dynamic>>> getPlaylistWorks(
      String playlistId) async {
    final out = <Map<String, dynamic>>[];
    var page = 1;
    int? totalCount;
    while (page <= 100) {
      final resp = await _dio.get('/api/playlist/get-playlist-works',
          queryParameters: {'id': playlistId, 'page': page, 'pageSize': 100});
      final data = resp.data;
      List<dynamic>? pageItems;
      if (data is Map<String, dynamic>) {
        totalCount ??= data['pagination'] is Map
            ? ((data['pagination'] as Map)['totalCount'] as num?)?.toInt()
            : null;
        for (final key in const ['works', 'list', 'items', 'data']) {
          final l = data[key];
          if (l is List) {
            pageItems = l;
            break;
          }
        }
      }
      if (pageItems == null || pageItems.isEmpty) break;
      out.addAll(pageItems.cast<Map<String, dynamic>>());
      final size = pageItems.length;
      if (size < 100) break;
      if (totalCount != null && out.length >= totalCount) break;
      page++;
    }
    return out;
  }

  // ---- 媒体 URL（token 走查询参数，播放器无需 Authorization header） ----

  /// 下载封面字节（网络封面兜底落盘用）。
  Future<List<int>?> downloadCover(int workId) async {
    try {
      final response = await _dio.get<List<int>>(coverUrl(workId),
          options: Options(responseType: ResponseType.bytes));
      return response.data;
    } catch (_) {
      return null;
    }
  }

  String coverUrl(int workId) =>
      '$_host/api/cover/$workId${_token != null && _token!.isNotEmpty ? '?token=$_token' : ''}';

  String streamUrl(String hash, String fileName) =>
      '$_host/api/media/stream/$hash/$fileName';

  String downloadUrl(String hash, String fileName) =>
      '$_host/api/media/download/$hash/$fileName';

  /// 文件节点的下载 URL（优先服务端提供的 mediaDownloadUrl）。
  String nodeDownloadUrl(OnlineFileNode node) {
    final mediaDownloadUrl = node.mediaDownloadUrl;
    if (mediaDownloadUrl != null && mediaDownloadUrl.isNotEmpty) {
      return mediaDownloadUrl;
    }
    final hash = node.hash;
    if (hash == null || hash.isEmpty) {
      throw KikoeruApiException('文件缺少 hash，无法下载', null);
    }
    return downloadUrl(hash, Uri.encodeComponent(node.title));
  }

  /// 文件节点的流媒体 URL（优先服务端提供的 mediaStreamUrl）。
  String nodeStreamUrl(OnlineFileNode node) {
    final mediaStreamUrl = node.mediaStreamUrl;
    if (mediaStreamUrl != null && mediaStreamUrl.isNotEmpty) {
      return mediaStreamUrl;
    }
    final hash = node.hash;
    if (hash == null || hash.isEmpty) {
      throw KikoeruApiException('文件缺少 hash，无法播放', null);
    }
    return streamUrl(hash, Uri.encodeComponent(node.title));
  }


  /// 官方热门推荐（T-D02）。
  ///
  /// 实测（2026-10-07，游客）：POST /api/recommender/popular → 200，
  /// 响应 `{works:[…], pagination:{currentPage,pageSize,totalCount}}`，
  /// totalCount 恒 100 —— 这是**推荐池上限，不是总库量**。所以：
  /// - 不支持 order/sort：传了也被忽略（KikoFlu 同款注释"no sorting"），
  ///   UI 必须在热门模式下禁用排序切换，否则用户改了排序却看到同一批结果；
  /// - 不能拿 totalCount 当"共 N 页"的分母去显示"第 x / N 页"以外的含义
  ///   （它只到 100，与全部作品动辄上万不是一回事）。
  Future<OnlineWorksPage> getPopularWorks({
    int page = 1,
    int pageSize = 20,
  }) async {
    final response = await _dio.post(
      '/api/recommender/popular',
      data: {
        'keyword': ' ',
        'page': page,
        'pageSize': pageSize,
        'subtitle': 0,
        'localSubtitledWorks': <String>[],
        'withPlaylistStatus': <String>[],
      },
    );
    return _parseWorksPage(response.data);
  }

  /// 列表响应 → 分页模型。两个列表端点共用（字段名一致）。
  OnlineWorksPage _parseWorksPage(dynamic raw) {
    final data = raw as Map<String, dynamic>;
    final pagination = (data['pagination'] ?? {}) as Map<String, dynamic>;
    final works = ((data['works'] ?? []) as List)
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
    final currentPage =
        ((pagination['currentPage'] ?? 1) as num).toInt();
    final size = ((pagination['pageSize'] ?? 20) as num).toInt();
    final totalCount = ((pagination['totalCount'] ?? works.length) as num)
        .toInt();
    return OnlineWorksPage(
      works: works,
      currentPage: currentPage,
      totalItems: totalCount,
      // asmr.one 不直接给 totalPages，由 totalCount/pageSize 推导。
      totalPages: size > 0 ? (totalCount / size).ceil() : 1,
    );
  }
}

/// 作品列表分页。
class OnlineWorksPage {
  const OnlineWorksPage({
    required this.works,
    required this.currentPage,
    required this.totalPages,
    required this.totalItems,
  });

  final List<OnlineWork> works;
  final int currentPage;
  final int totalPages;
  final int totalItems;

  bool get hasMore => currentPage < totalPages;
}

class KikoeruApiException implements Exception {
  KikoeruApiException(this.message, this.originalError);

  final String message;
  final dynamic originalError;

  @override
  String toString() => message;
}
