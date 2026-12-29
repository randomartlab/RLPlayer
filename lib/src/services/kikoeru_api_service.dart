import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../models/online_models.dart';
import 'work_identity.dart';

/// Kikoeru API 客户端（M12，KikoFlu `kikoeru_api_service.dart` 精简移植）。
///
/// 所有请求发往当前镜像实例；镜像选择由 `MirrorProvider` 负责，
/// 切换镜像时调用 [switchHost]。
class KikoeruApiService {
  KikoeruApiService({Dio? client}) {
    _dio =
        client ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 15),
            headers: {'Accept': 'application/json', 'Accept-Encoding': 'gzip'},
          ),
        );
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          // 官方站（api.asmr.*）走 WAF，非浏览器 UA 会被 403 拦掉；
          // 自建 kikoeru 用应用标识（对齐 kikoflu ServerUtils.isOfficialServer）。
          if (isOfficialHost(options.uri.origin)) {
            options.headers['User-Agent'] = _browserUa;
            options.headers['Referer'] = 'https://www.asmr.one/';
            options.headers['Origin'] = 'https://www.asmr.one';
          } else {
            options.headers['User-Agent'] = 'RLPlayer';
          }
          // 登录/注册请求不得带旧会话（否则新账号会被旧 token 干扰）。
          final requestToken = _tokensByHost[options.uri.origin];
          final isAuthEndpoint =
              options.method == 'POST' &&
              (options.path.contains('/api/auth/me') ||
                  options.path.contains('/api/auth/signup') ||
                  options.path.contains('/api/auth/reg'));
          if (!isAuthEndpoint &&
              options.extra['sessionSnapshot'] != true &&
              requestToken != null &&
              requestToken.isNotEmpty) {
            options.headers['Authorization'] = 'Bearer $requestToken';
          }
          handler.next(options);
        },
        onError: (error, handler) async {
          // 连接超时重试一次（冷启动校验常见，避免把网络抖动当凭证失效）。
          if (error.requestOptions.method == 'GET' &&
              error.type == DioExceptionType.connectionTimeout &&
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
      ),
    );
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
  void close() => _dio.close();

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
    final normalized = host.trim().replaceFirst(RegExp(r'/+$'), '');
    if (normalized.startsWith('http://') || normalized.startsWith('https://')) {
      return normalized;
    }
    return 'https://$normalized';
  }

  // ---- 健康检查 / 测速（PRD 决策 1：超时 5s，取响应时间） ----

  /// 返回镜像延迟（ms）；不可达返回 null。
  static Future<int?> healthCheck(String host) async {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 5),
        validateStatus: (status) => status != null && status < 500,
      ),
    );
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
      response = await _dio.post(
        '/api/auth/me',
        data: {'name': name, 'password': password},
      );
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
    final response = await _dio.get(
      '/api/works',
      queryParameters: {
        'page': page,
        'pageSize': pageSize,
        'order': order,
        'sort': sort,
        'subtitle': 0,
      },
    );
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
    final totalPages =
        explicitTotalPages ??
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
    final url = '$host/api/work/$workId?v=2';
    final response = await _dio.get(
      url,
      options: Options(
        headers: mediaHeadersFor(url),
        extra: {'sessionSnapshot': true},
      ),
    );
    return OnlineWork.fromJson(response.data as Map<String, dynamic>);
  }

  final Map<(String, String?, String), Future<OnlineWork?>> _resolvedWorks = {};
  final Map<(String, String?, String), DateTime> _resolvedAt = {};
  Future<OnlineWork?> resolveWork(
    String code, {
    int? serverId,
    bool force = false,
  }) {
    final canonical = canonicalWorkKey(code);
    if (canonical == null) return Future.value(null);
    final key = (host, _token, canonical);
    if (force ||
        DateTime.now().difference(_resolvedAt[key] ?? DateTime(1970)) >
            const Duration(minutes: 5)) {
      _resolvedWorks.remove(key);
      _resolvedAt[key] = DateTime.now();
    }
    return _resolvedWorks
        .putIfAbsent(key, () async {
          Object? failure;
          StackTrace? failureStack;
          void retainFailure(Object error, StackTrace stack) {
            if (error is DioException && error.response?.statusCode == 404)
              return;
            failure = error;
            failureStack = stack;
          }

          final id =
              serverId ??
              (canonical.startsWith('RJ')
                  ? int.tryParse(canonical.substring(2))
                  : null);
          if (id != null) {
            try {
              final candidate = await getWork(id);
              if (canonicalWorkKey(candidate.rjCode) == canonical)
                return candidate;
            } catch (e, st) {
              retainFailure(e, st);
            }
          }
          try {
            if (key.$1 != host || key.$2 != _token) return null;
            final results = await searchWorks(canonical);
            final found = results
                .where((w) => canonicalWorkKey(w.rjCode) == canonical)
                .firstOrNull;
            // A successful search is authoritative for catalogue absence,
            // even when the numeric detail endpoint failed beforehand.
            return found;
          } catch (e, st) {
            retainFailure(e, st);
          }
          if (failure != null)
            Error.throwWithStackTrace(failure!, failureStack!);
          return null;
        })
        .then(
          (value) {
            // Only verified data is reused; transient failures can be retried.
            if (value == null) _resolvedWorks.remove(key);
            if (_resolvedWorks.length > 100) {
              final oldest = _resolvedWorks.keys.first;
              _resolvedWorks.remove(oldest);
              _resolvedAt.remove(oldest);
            }
            return value;
          },
          onError: (Object e, StackTrace st) {
            _resolvedWorks.remove(key);
            Error.throwWithStackTrace(e, st);
          },
        );
  }

  // ---- 文件树（独立接口，PRD §5.12 音轨树） ----

  final Map<
    (String, String?, int),
    ({DateTime at, Future<List<OnlineFileNode>> value})
  >
  _trackRequests = {};
  Future<List<OnlineFileNode>> getTracks(int workId, {bool force = false}) {
    final key = (host, _token, workId);
    final cached = _trackRequests[key];
    if (!force &&
        cached != null &&
        DateTime.now().difference(cached.at) < const Duration(minutes: 5))
      return cached.value;
    if (_trackRequests.length >= 80 && !_trackRequests.containsKey(key))
      _trackRequests.remove(_trackRequests.keys.first);
    late final Future<List<OnlineFileNode>> future;
    future = _getTracks(workId).catchError((Object e) {
      if (identical(_trackRequests[key]?.value, future)) {
        _trackRequests.remove(key);
      }
      throw e;
    });
    _trackRequests[key] = (at: DateTime.now(), value: future);
    return future;
  }

  Future<List<OnlineFileNode>> _getTracks(int workId) async {
    final url = '$host/api/tracks/$workId';
    final response = await _dio.get(
      url,
      options: Options(
        headers: mediaHeadersFor(url),
        extra: {'sessionSnapshot': true},
      ),
    );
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
    final response = await _dio.get(
      '/api/works',
      queryParameters: {
        'page': page,
        'pageSize': pageSize,
        'order': order,
        'sort': sort,
        'subtitle': subtitle ?? 0,
        'nsfw': ?nsfw,
      },
    );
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
    final totalPages =
        explicitTotalPages ??
        (pageSize > 0 ? (totalCount / pageSize).ceil() : 1);
    return OnlineWorksPage(
      works: works,
      currentPage: currentPage,
      totalPages: totalPages,
      totalItems: totalCount,
    );
  }

  /// 关键词搜索（在线标签过滤：标签名作关键词）。
  Future<List<OnlineWork>> searchWorks(
    String keyword, {
    int page = 1,
    int pageSize = 20,
  }) async {
    final encoded = Uri.encodeComponent(keyword);
    final response = await _dio.get(
      '/api/search/$encoded',
      queryParameters: {
        'page': page,
        'pageSize': pageSize,
        'order': 'release',
        'sort': 'desc',
      },
    );
    final data = response.data as Map<String, dynamic>;
    return (((data['works'] ?? const []) as List))
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
  }

  /// 全部标签（搜索选择器；按使用数排序——API 无 count 排序参数，
  /// 实测返回字母序，2026-09-02 客户端排序兜底）。
  Future<List<Map<String, dynamic>>> getAllTags() async {
    final response = await _dio.get(
      '/api/tags/',
      queryParameters: {'pageSize': 500},
    );
    final data = response.data;
    return _sortByCount(data is List ? data : (data as Map)['tags']);
  }

  /// 全部声优（搜索选择器；按作品数客户端排序）。
  Future<List<Map<String, dynamic>>> getAllVas() async {
    final response = await _dio.get(
      '/api/vas/',
      queryParameters: {'pageSize': 1000},
    );
    final data = response.data;
    return _sortByCount(data is List ? data : (data as Map)['vas']);
  }

  /// 全部社团（搜索选择器；按作品数客户端排序）。
  Future<List<Map<String, dynamic>>> getAllCircles() async {
    final response = await _dio.get(
      '/api/circles/',
      queryParameters: {'pageSize': 1000},
    );
    final data = response.data;
    return _sortByCount(data is List ? data : (data as Map)['circles']);
  }

  /// 按 count 字段降序（选择器「作品量优先」而非 A-Z，实机反馈 2026-09-02）。
  static List<Map<String, dynamic>> _sortByCount(dynamic raw) {
    return ((raw as List? ?? const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList())
      ..sort(
        (a, b) =>
            ((b['count'] as num?) ?? 0).compareTo((a['count'] as num?) ?? 0),
      );
  }

  /// 作品评论（需登录 token；游客返回 null，2026-09-02）。
  ///
  /// 轮询多个候选端点（review / reviews / works/{id}/reviews），
  /// 取首个非空（2026-09-02 实测：kikoeru 不同部署端点不一致）。
  /// 404 = 无评论/未收录 → 空列表。
  Future<List<Map<String, dynamic>>?> getWorkReviews(
    int workId, {
    int page = 1,
    int pageSize = 20,
  }) async {
    if (_token == null || _token!.isEmpty) return null;
    final endpoints = [
      '/api/review/$workId',
      '/api/reviews/$workId',
      '/api/works/$workId/reviews',
    ];
    for (final ep in endpoints) {
      try {
        final response = await _dio.get(
          ep,
          queryParameters: {'page': page, 'pageSize': pageSize},
        );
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
          'reviews',
          'comments',
          'data',
          'items',
          'results',
          'list',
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
      final id = '${m['id'] ?? m['time'] ?? m['rating']}_${m['comment'] ?? ''}';
      return seen.add(id);
    }).toList();
  }

  /// 声优的全部作品（搜索按 CV 选取后检索）。
  Future<List<OnlineWork>> getVaWorks(
    String vaId, {
    int page = 1,
    int pageSize = 20,
  }) async {
    final response = await _dio.get(
      '/api/vas/$vaId/works',
      queryParameters: {'page': page, 'pageSize': pageSize},
    );
    final data = response.data as Map<String, dynamic>;
    return (((data['works'] ?? const []) as List))
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
  }

  /// 社团作品（分页 + 排序；社团模式页，2026-09-02）。
  Future<List<OnlineWork>> getCircleWorksPage(
    int circleId,
    int page, {
    int pageSize = 20,
    String order = 'release',
  }) async {
    final response = await _dio.get(
      '/api/circles/$circleId/works',
      queryParameters: {
        'page': page,
        'pageSize': pageSize,
        'order': order,
        'sort': 'desc',
      },
    );
    final data = response.data as Map<String, dynamic>;
    return (((data['works'] ?? const []) as List))
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
  }

  /// 同社团作品（本地详情页网络相关推荐，M5 用户需求）。
  Future<List<OnlineWork>> getCircleWorks(
    int circleId, {
    int pageSize = 10,
  }) async {
    final response = await _dio.get(
      '/api/circles/$circleId/works',
      queryParameters: {
        'page': 1,
        'pageSize': pageSize,
        'order': 'release',
        'sort': 'desc',
      },
    );
    final data = response.data as Map<String, dynamic>;
    return (((data['works'] ?? data['pagination']?['works']) as List? ??
            const []))
        .map((w) => OnlineWork.fromJson(w as Map<String, dynamic>))
        .toList();
  }

  // ---- 收藏（服务端书签） ----

  Future<List<OnlineWork>> getFavorites({int page = 1}) async {
    final response = await _dio.get(
      '/api/favourites',
      queryParameters: {'page': page, 'pageSize': 20},
    );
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
    final response = await _dio.put(
      '/api/review',
      data: {
        'work_id': workId,
        'progress': progress,
        'rating': rating,
        'review_text': reviewText ?? '',
      },
      // Older self-hosted servers default to starOnly=true and otherwise
      // silently ignore progress. Send a complete snapshot for either server.
      queryParameters: isOfficialHost(host)
          ? null
          : {'starOnly': false, 'progressOnly': false},
    );
    _checkMutation(response.data);
  }

  Future<void> deleteReview(int workId) async {
    final response = await _dio.delete(
      '/api/review',
      queryParameters: {'work_id': workId},
    );
    _checkMutation(response.data);
  }

  Future<List<Map<String, dynamic>>> fetchMyReviews({
    int page = 1,
    int pageSize = 20,
    String? filter,
  }) async {
    final response = await _dio.get(
      '/api/review',
      queryParameters: {
        'page': page,
        'pageSize': pageSize,
        'order': 'updated_at',
        'sort': 'desc',
        if (filter != null && filter.isNotEmpty) 'filter': filter,
      },
    );
    return _items(response.data, const [
      'reviews',
      'works',
      'data',
      'items',
      'list',
    ]);
  }

  Future<List<Map<String, dynamic>>> getMyReviewsAll({String? filter}) =>
      _allPages(
        '/api/review',
        const ['reviews', 'works', 'data', 'items', 'list'],
        {
          'order': 'updated_at',
          'sort': 'desc',
          if (filter != null) 'filter': filter,
        },
      );

  Future<List<Map<String, dynamic>>> getAccountPlaylists() async {
    try {
      return await _allPages(
        '/api/playlist/get-playlists',
        const ['playlists', 'list', 'data', 'items'],
        {'filterBy': 'all'},
      );
    } on DioException catch (e) {
      // Authentication/network errors must remain visible, not look like an
      // empty legacy playlist list.
      if (e.response?.statusCode != 404 && e.response?.statusCode != 405)
        rethrow;
      final response = await _dio.get('/api/playlists');
      return _items(response.data, const [
        'playlists',
        'list',
        'data',
        'items',
      ]);
    }
  }

  Future<String> createPlaylist(String name) async {
    final response = await _dio.post(
      '/api/playlist/create-playlist',
      data: {'name': name.trim(), 'privacy': 0, 'locale': 'zh-CN', 'works': []},
    );
    _checkMutation(response.data);
    dynamic data = response.data;
    if (data is Map) {
      for (final key in ['playlist', 'data']) {
        if (data[key] is Map) {
          data = data[key];
          break;
        }
      }
      final id = data['id'] ?? data['playlist_id'] ?? data['playlistId'];
      if (id != null && id.toString().isNotEmpty) return id.toString();
    }
    throw KikoeruApiException('服务器未返回新歌单编号，请刷新后确认', null);
  }

  Future<void> addWorksToPlaylist(String playlistId, List<String> works) async {
    final response = await _dio.post(
      '/api/playlist/add-works-to-playlist',
      data: {'id': playlistId, 'works': works},
    );
    _checkMutation(response.data);
  }

  Future<void> removeWorksFromPlaylist(String id, List<int> works) async {
    final response = await _dio.post(
      '/api/playlist/remove-works-from-playlist',
      data: {'id': id, 'works': works},
    );
    _checkMutation(response.data);
  }

  Future<void> editPlaylist(
    String id, {
    required String name,
    required int privacy,
    required String description,
  }) async {
    final response = await _dio.post(
      '/api/playlist/edit-playlist-metadata',
      data: {
        'id': id,
        'data': {'name': name, 'privacy': privacy, 'description': description},
      },
    );
    _checkMutation(response.data);
  }

  Future<void> deletePlaylist(String id, {bool owned = true}) async {
    final response = await _dio.post(
      owned
          ? '/api/playlist/delete-playlist'
          : '/api/playlist/remove-like-playlist',
      data: {'id': id},
    );
    _checkMutation(response.data);
  }

  Future<List<Map<String, dynamic>>> getPlaylistWorks(String id) => _allPages(
    '/api/playlist/get-playlist-works',
    const ['works', 'list', 'items', 'data'],
    {'id': id},
  );

  static void _checkMutation(dynamic data) {
    if (data is Map && (data['success'] == false || data['error'] != null)) {
      throw KikoeruApiException(
        (data['error'] ?? data['message'] ?? '服务器未完成操作').toString(),
        null,
      );
    }
  }

  static List<Map<String, dynamic>> _items(dynamic data, List<String> keys) {
    _checkMutation(data);
    if (data is List)
      return data
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    if (data is Map) {
      for (final key in keys) {
        if (data[key] is List) return _items(data[key], keys);
        if (data[key] is Map) return _items(data[key], keys);
      }
    }
    throw KikoeruApiException('服务器返回的列表格式异常', null);
  }

  Future<List<Map<String, dynamic>>> _allPages(
    String path,
    List<String> keys,
    Map<String, dynamic> query,
  ) async {
    final out = <Map<String, dynamic>>[];
    final seenPages = <String>{};
    for (var page = 1; page <= 1000; page++) {
      final response = await _dio.get(
        path,
        queryParameters: {...query, 'page': page, 'pageSize': 100},
      );
      final items = _items(response.data, keys);
      if (items.isEmpty) return out;
      final fingerprint = items
          .map(
            (i) =>
                (i['work'] is Map
                        ? i['work']['id']
                        : i['id'] ?? i['work_id'] ?? i['playlist_id'])
                    .toString(),
          )
          .join('|');
      if (!seenPages.add(fingerprint)) {
        throw KikoeruApiException('服务器重复返回同一页，列表未完整获取，请重试', null);
      }
      out.addAll(items);
      final data = response.data;
      final pagination = data is Map ? data['pagination'] : null;
      final total = pagination is Map
          ? int.tryParse(
              '${pagination['totalCount'] ?? pagination['totalItems']}',
            )
          : null;
      if (total != null && out.length >= total) return out;
      if (data is List) return out; // Legacy unpaged endpoint.
      // Never compare count against the requested size: self-hosted servers
      // frequently cap every page to 12, official review pages to 20.
    }
    throw KikoeruApiException('列表超出安全分页上限，请缩小范围', null);
  }

  // ---- 媒体 URL（token 走查询参数，播放器无需 Authorization header） ----

  /// 下载封面字节（网络封面兜底落盘用）。
  Future<List<int>?> downloadCover(int workId) async {
    try {
      final response = await _dio.get<List<int>>(
        coverUrl(workId),
        options: Options(responseType: ResponseType.bytes),
      );
      return response.data;
    } catch (_) {
      return null;
    }
  }

  String coverUrl(int workId) =>
      '$_host/api/cover/$workId${_token != null && _token!.isNotEmpty ? '?token=$_token' : ''}';

  String streamUrl(String hash, String fileName) =>
      '$_host/api/media/stream/$hash${RegExp(r'^\d+/\d+$').hasMatch(hash) ? '' : '/$fileName'}';

  String downloadUrl(String hash, String fileName) =>
      '$_host/api/media/download/$hash${RegExp(r'^\d+/\d+$').hasMatch(hash) ? '' : '/$fileName'}';

  /// Media downloads run in a separate queue. Snapshot headers for this
  /// origin, and never send an account credential to an external raw host.
  Map<String, String> mediaHeadersFor(String url) {
    final origin = Uri.parse(host), target = Uri.parse(url);
    final headers = <String, String>{};
    if (isOfficialHost(host)) {
      headers.addAll({
        'User-Agent': _browserUa,
        'Referer': 'https://www.asmr.one/',
        'Origin': 'https://www.asmr.one',
      });
    }
    if (_token?.isNotEmpty == true &&
        origin.host == target.host &&
        origin.port == target.port &&
        origin.scheme == target.scheme) {
      headers['Authorization'] = 'Bearer $_token';
    }
    return headers;
  }

  /// 文件节点的下载 URL（优先服务端提供的 mediaDownloadUrl）。
  String nodeDownloadUrl(OnlineFileNode node) {
    final mediaDownloadUrl = node.mediaDownloadUrl;
    if (mediaDownloadUrl != null && mediaDownloadUrl.isNotEmpty) {
      return Uri.parse(host).resolve(mediaDownloadUrl).toString();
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
      return Uri.parse(host).resolve(mediaStreamUrl).toString();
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
  ///   客户端需完整读取榜单后在本机筛选和排序；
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

  Future<OnlineWorksPage> getRecommendedWorks({
    int page = 1,
    int pageSize = 100,
  }) async {
    final user = await getUserInfo();
    final profile = user['user'] is Map ? user['user'] as Map : user;
    final uuid = profile['recommenderUuid']?.toString() ?? '';
    final response = await _dio.post(
      '/api/recommender/recommend-for-user',
      data: {
        'keyword': ' ',
        'recommenderUuid': uuid,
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
    final currentPage = ((pagination['currentPage'] ?? 1) as num).toInt();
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
