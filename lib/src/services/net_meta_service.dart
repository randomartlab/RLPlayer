import 'dart:io';
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'app_directories.dart';

import '../models/net_meta.dart';
import 'work_identity.dart';
import 'dlsite_review_parser.dart';
import 'voice_cast.dart';
import '../models/work.dart' show CoverSource;
import 'local_library_database.dart';
import '../providers/mirror_provider.dart';

/// 网络元数据补全服务（M11，PRD §5.11）。
///
/// 级联策略（决策 4）：asmr.one（当前最优镜像）→ 命中即止；
/// 未命中/超时 → DLsite 兜底；失败保留上次资料。
/// 串行队列 + 最多 2 并发，避免扫描万级库时请求风暴。
class NetMetaService {
  /// 最近一次 DLsite 评论抓取的诊断（CommentSection 空态展示用）。
  static String lastReviewDiag = '';
  NetMetaService({
    required this.mirror,
    required this.db,
    this.onUpdated,
    this.dlsiteClient,
  });
  final Dio? dlsiteClient;
  final Future<void> Function()? onUpdated;
  final Map<String, Future<NetMeta?>> _requests = {};
  final Map<String, DateTime> _castAttempts = {};

  final MirrorProvider mirror;

  /// 本地库 DB（LibraryProvider 异步初始化；null 时调用直接返回 null）。
  final LocalLibraryDatabase? db;

  /// 并发上限（PRD §5.11）。
  static const int maxConcurrent = 2;

  int _running = 0;

  /// 拉取（带缓存）：详情页打开与扫描后异步触发共用入口。
  /// 仅 Wi-Fi 拉取（PRD §5.11；手动刷新 forceRefresh 不受限）。
  Future<bool> _wifiOnlyAllowed() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool('pref_wifi_only') ?? false)) return true;
    final results = await Connectivity().checkConnectivity();
    return results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet);
  }

  Future<NetMeta?> getMeta(
    String rjCode, {
    bool forceRefresh = false,
    bool refreshCached = false,
  }) {
    final code = canonicalWorkKey(rjCode);
    if (code == null || db == null) return Future.value(null);
    return _requests.putIfAbsent(
      code,
      () =>
          _getMeta(
            code,
            forceRefresh: forceRefresh,
            refreshCached: refreshCached,
          ).whenComplete(() {
            _requests.remove(code);
          }),
    );
  }

  Future<NetMeta?> _getMeta(
    String code, {
    required bool forceRefresh,
    required bool refreshCached,
  }) async {
    final database = db!;
    var cached = await database.queryNetMeta(code);
    // Legacy rows can be zero-padded; retain their facts while upgrading the key.
    cached ??= await database.queryNetMeta(
      code.replaceFirstMapped(
        RegExp(r'^(RJ|BJ|VJ)([0-9]+)$'),
        (m) => '${m[1]}${m[2]!.padLeft(6, '0')}',
      ),
    );
    final prefs = await SharedPreferences.getInstance();
    if (!forceRefresh &&
        (!(prefs.getBool('pref_meta_enabled') ?? true) ||
            !await _wifiOnlyAllowed()))
      return cached;
    if (!forceRefresh &&
        !refreshCached &&
        cached != null &&
        !cached.needsRefresh() &&
        (cached.netVas.isNotEmpty ||
            DateTime.now()
                    .difference(_castAttempts[code] ?? DateTime(2000))
                    .inMinutes <
                30))
      return cached;
    return _enqueue(() async {
      final fresh = await _fetch(
        code,
        int.parse(code.substring(2)),
        forceRefresh || refreshCached || cached?.needsRefresh() == true,
        previous: cached,
      );
      // A proxy outage must never erase a usable last-known catalogue record.
      if (fresh?.noResult == true && cached != null && !cached.noResult) {
        await database.upsertNetMeta(cached);
        return cached;
      }
      await onUpdated?.call();
      return fresh;
    });
  }

  Future<T> _enqueue<T>(Future<T> Function() task) async {
    while (_running >= maxConcurrent) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    _running++;
    try {
      return await task();
    } finally {
      _running--;
    }
  }

  Future<NetMeta?> _fetch(
    String rjCode,
    int numeric,
    bool forceRefresh, {
    NetMeta? previous,
  }) async {
    final database = db;
    if (database == null) return null;
    final requestHost = mirror.api.host;
    // 1. asmr.one（结构化 API 首选）。
    try {
      final detail = await mirror.api.resolveWork(rjCode, force: forceRefresh);
      // An empty catalogue result is a healthy response, not an outage.
      mirror.reportRequestSuccess(host: requestHost);
      if (detail == null) throw StateError('作品未收录');
      final meta = NetMeta.fromJson(detail.id, {
        'source_id': rjCode,
        'title': detail.title,
        'titleTranslation': detail.titleTranslation,
        'circle': {'name': detail.circleName},
        'vas': detail.vas.map((v) => {'name': v}).toList(),
        'tags': detail.tags.map((t) => {'name': t}).toList(),
        'mainCover': mirror.api.coverUrl(detail.id),
        'description': detail.description,
        'release': detail.release?.toIso8601String(),
        'averageRating': detail.averageRating,
        'ratingCount': detail.ratingCount,
        'dl_count': detail.dlCount,
        'review_count': detail.reviewCount,
        'has_subtitle': detail.hasSubtitle,
        'caption_language': detail.captionLanguage,
      });
      var merged = meta;
      if (meta.netVas.isEmpty) {
        _castAttempts[rjCode] = DateTime.now();
        final official = await _fetchDlsiteCast(rjCode);
        merged = meta.copyWithVas(
          official.isNotEmpty ? official : previous?.netVas ?? const [],
        );
      }
      await database.upsertNetMeta(merged);
      debugPrint('[NetMeta] asmr.one 命中: $rjCode');
      await _backfillDisplayFields(
        database,
        rjCode,
        vas: merged.netVas,
        title: detail.title,
      );
      // 封面降级链第 3 级：本地无封面 → 网络封面下载落盘（断网后仍可用）。
      if (await _wifiOnlyAllowed()) {
        await _fetchNetworkCover(database, rjCode, detail.id);
      }
      return merged;
    } catch (e) {
      debugPrint('[NetMeta] asmr.one 未命中: $rjCode ($e)');
      mirror.reportRequestFailure(error: e, host: requestHost);
    }

    // 2. DLsite 兜底（PRD 决策 4：仅在 asmr.one 未命中时尝试一次；
    //    不可达/未命中则静默，无重试无弹窗）。
    final dlsiteMeta = await _fetchFromDlsite(
      rjCode,
      numeric,
      previous: previous,
    );
    _castAttempts[rjCode] = DateTime.now();
    if (dlsiteMeta != null) {
      await database.upsertNetMeta(dlsiteMeta);
      debugPrint('[NetMeta] DLsite 兜底命中: $rjCode');
      // DLsite 元数据也回填显示字段（标题/CV）。
      await _backfillDisplayFields(
        database,
        rjCode,
        vas: dlsiteMeta.netVas,
        title: dlsiteMeta.netTitle,
      );
      return dlsiteMeta;
    }

    if (previous != null && !previous.noResult) return previous;
    // Keep negative results briefly; a transient proxy failure is not permanent absence.
    final noResult = NetMeta(
      rjCode: rjCode,
      fetchedAt: DateTime.now(),
      noResult: true,
      source: 'none',
    );
    await database.upsertNetMeta(noResult);
    return noResult;
  }

  /// 显示字段回填（用户决策 2026-09-01）：CV 空时由网络补全；
  /// 标题仅当本地标题为纯 RJ 号（无信息量）时用网络标题。
  Future<void> _backfillDisplayFields(
    LocalLibraryDatabase database,
    String rjCode, {
    List<String> vas = const [],
    String? title,
  }) async {
    try {
      final workId = await database.queryWorkIdByRj(rjCode);
      if (workId == null) return;
      final work = await database.queryWork(workId);
      if (work == null) return;

      final netVas = vas;
      final netTitle = title ?? '';
      // 本地标题无信息量（空或纯 RJ 号）时才允许网络标题覆盖（本地优先）。
      final titleIsRjOnly = isBareWorkTitle(work.title, work.rjCode ?? rjCode);
      await database.updateWorkDisplayFields(
        workId,
        vasNames: work.vasNames.isEmpty && netVas.isNotEmpty ? netVas : null,
        title: titleIsRjOnly && netTitle.isNotEmpty ? netTitle : null,
      );
    } catch (e) {
      debugPrint('[NetMeta] 显示字段回填失败: $e');
    }
  }

  /// DLsite 兜底（产品 AJAX API，结构化 JSON 无需 HTML 解析）。
  /// 单独 Dio 实例（不同域名，10s 超时；不可达静默返回 null）。
  static final Dio _dlsiteDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 10),
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 Mobile Safari/537.36',
        'Accept': 'application/json',
        // R18 age 确认 + 语言/货币（作品页/评论区需成人 cookie）。
        'Cookie': 'adultchecked=1; age_check=1; is_over18=1; locale=zh-cn',
        'Referer': 'https://www.dlsite.com/maniax/',
      },
      validateStatus: (status) => status != null && status < 500,
    ),
  );

  /// 按偏好设置 DLsite Dio 的代理（规则 VPN 用户修正直连失败，
  /// 2026-09-02）。仅影响 DLsite 请求。
  Future<void> _applyDlsiteProxy() async {
    final prefs = await SharedPreferences.getInstance();
    final proxy = prefs.getString('pref_dlsite_proxy') ?? '';
    try {
      _dlsiteDio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () {
          final client = HttpClient();
          if (proxy.isNotEmpty) client.findProxy = (uri) => 'PROXY $proxy';
          return client;
        },
      );
    } catch (_) {
      // 旧 Dio 无 adapter 时忽略（保持默认直连）。
    }
  }

  /// 抓取 DLsite 作品页评论（真实浏览器可达环境下有效；
  /// 2026-09-02：asmr.one 不镜像评论正文，改用 DLsite 直抓）。
  Future<List<DlsiteReview>> fetchDlsiteReviews(
    String rjCode, {
    int limit = 30,
  }) async {
    try {
      await _applyDlsiteProxy();
      // DLsite 官方评论 API（dlsite-rs 同款；2026-09-02 实测可用）：
      // /maniax/api/review?product_id=..&limit=..&page=..&order=regist_d
      // 页面评论为 Vue AJAX 渲染，SSR HTML 无评论节点（HTML 抓取不可行）。
      final response = await _dlsiteDio.get(
        'https://www.dlsite.com/maniax/api/review',
        queryParameters: {
          'product_id': rjCode,
          'limit': limit,
          'mix_pickup': false,
          'page': 1,
          'order': 'regist_d',
          'locale': 'ja_JP',
        },
        options: Options(
          headers: {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/126.0 Safari/537.36',
          },
        ),
      );
      final data = response.data;
      if (data is! Map || data['is_success'] != true) {
        lastReviewDiag = 'api 非成功: ${response.statusCode}';
        debugPrint('[DlsiteReview] $rjCode $lastReviewDiag');
        return const [];
      }
      final list = (data['review_list'] as List?) ?? const [];
      final reviews = <DlsiteReview>[];
      for (final item in list) {
        if (item is! Map) continue;
        final text = (item['review_text'] as String?) ?? '';
        if (text.isEmpty && (item['review_title'] ?? '') == null) continue;
        reviews.add(
          DlsiteReview(
            name: (item['nick_name'] as String?) ?? '',
            rating: int.tryParse((item['rate'] ?? '').toString()),
            date: (item['regist_date'] as String?)?.split(' ').first,
            title: (item['review_title'] as String?) ?? '',
            comment: text,
          ),
        );
      }
      lastReviewDiag =
          'api ok found=${reviews.length} '
          '(total=${(data['total_count'] ?? data['review_total'] ?? '?')})';
      debugPrint('[DlsiteReview] $rjCode $lastReviewDiag');
      return reviews;
    } catch (e) {
      lastReviewDiag = 'exception: $e';
      debugPrint('[DlsiteReview] $rjCode $lastReviewDiag');
      return const [];
    }
  }

  /// DLsite 连通自检（设置页入口，2026-09-02）：返回可读结论。
  Future<String> healthCheckDlsite() async {
    try {
      await _applyDlsiteProxy();
      final sw = Stopwatch()..start();
      final response = await _dlsiteDio.get(
        'https://www.dlsite.com/maniax/product/info/ajax',
        queryParameters: {'product_id': 'RJ01000000'},
      );
      sw.stop();
      if (response.statusCode != null && response.statusCode! < 500) {
        return 'DLsite 可达（${sw.elapsedMilliseconds}ms）';
      }
      return 'DLsite 返回异常（HTTP ${response.statusCode}）';
    } catch (e) {
      return 'DLsite 不可达：$e';
    }
  }

  Future<NetMeta?> _fetchFromDlsite(
    String rjCode,
    int numeric, {
    NetMeta? previous,
  }) async {
    try {
      if (dlsiteClient == null) await _applyDlsiteProxy();
      final response = await (dlsiteClient ?? _dlsiteDio).get(
        'https://www.dlsite.com/maniax/product/info/ajax',
        queryParameters: {'product_id': dlsiteCode(rjCode)},
      );
      final data = response.data;
      final workJson =
          (data is Map
                  ? (data[dlsiteCode(rjCode)] ??
                        data[rjCode] ??
                        data['RJ$numeric'])
                  : null)
              as Map? ??
          const {};

      final workName = (workJson['work_name'] ?? '') as String;
      final makerName = ((workJson['maker_name'] ?? '') as String).trim();
      // work_name 或社团名至少一个存在才入库（2026-09-02：部分作品
      // ajax 对当前地区裁剪字段——标题缺失时用社团名保留可展示信息）。

      // CV/标签从 dlite 的 genres/authors 结构提取。
      var vas = voiceCastFromJson(workJson);
      if (vas.isEmpty) vas = await _fetchDlsiteCast(rjCode);
      if (workName.isEmpty && makerName.isEmpty && vas.isEmpty) return null;
      if (vas.isEmpty) vas = previous?.netVas ?? const [];
      final tags = ((workJson['genres'] ?? const []) as List)
          .whereType<Map>()
          .map((g) => (g['name'] ?? '') as String)
          .where((n) => n.isNotEmpty)
          .toList();

      return NetMeta(
        rjCode: rjCode,
        // DLsite does not report station caption availability. Preserve the
        // last verified station facts until a successful station refresh.
        workId: previous?.workId,
        siteHasSubtitle: previous?.siteHasSubtitle ?? false,
        captionLanguage: previous?.captionLanguage,
        netTitle: workName.isEmpty ? null : workName,
        netCircle: makerName.isEmpty ? null : makerName,
        netVas: vas,
        netTags: tags,
        netCoverUrl: workJson['work_image'] is Map
            ? (workJson['work_image']['main'] ??
                      workJson['work_image']['image_main'])
                  ?.toString()
            : null,
        netDlCount: int.tryParse('${workJson['dl_count'] ?? ''}'),
        netReviewCount: int.tryParse('${workJson['review_count'] ?? ''}'),
        netDescription: null,
        netRelease: DateTime.tryParse(
          (workJson['regist_date'] ?? '').toString().split(' ')[0],
        ),
        netRateAverage: (workJson['rate_average_2dp'] as num?)?.toDouble(),
        netRateCount: (workJson['rate_count'] as num?)?.toInt(),
        source: 'dlsite',
        fetchedAt: DateTime.now(),
      );
    } catch (e) {
      debugPrint('[NetMeta] DLsite 兜底不可达（静默）: $e');
      return null;
    }
  }

  Future<List<String>> _fetchDlsiteCast(String code) async {
    try {
      if (dlsiteClient == null) await _applyDlsiteProxy();
      final response = await (dlsiteClient ?? _dlsiteDio).get<String>(
        'https://www.dlsite.com/maniax/work/=/product_id/${dlsiteCode(code)}.html',
        queryParameters: {'locale': 'ja_JP'},
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 12),
        ),
      );
      final text = response.data;
      if (text == null || text.length > 3 * 1024 * 1024) return const [];
      return voiceCastFromHtml(text);
    } catch (e) {
      debugPrint('[NetMeta] CV作品页读取失败 ${e.runtimeType}');
      return const [];
    }
  }

  /// 网络封面兜底（PRD §5.11）：仅当本地作品封面为占位时下载落盘并回写。
  Future<void> _fetchNetworkCover(
    LocalLibraryDatabase database,
    String rjCode,
    int numeric,
  ) async {
    try {
      final workId = await database.queryWorkIdByRj(rjCode);
      if (workId == null) return; // 非本地作品（纯在线浏览）不处理。

      final work = await database.queryWork(workId);
      if (work == null) return;
      // 本地有任何可用封面（文件/内嵌）时禁止网络封面请求（PRD 验收）。
      if (work.coverSource != CoverSource.placeholder) return;

      final appDoc = await AppDirectories.dataDirectory();
      final coversDir = Directory(p.join(appDoc.path, 'covers', 'network'));
      await coversDir.create(recursive: true);
      final file = File(p.join(coversDir.path, '$rjCode.img'));

      if (!await file.exists()) {
        final bytes = await mirror.api.downloadCover(numeric);
        if (bytes == null || bytes.length < 100) return;
        await file.writeAsBytes(bytes);
      }
      await database.updateWorkCover(workId, file.path);
      debugPrint('[NetMeta] 网络封面已落盘: $rjCode');
    } catch (e) {
      // 封面兜底 best-effort：失败不影响元数据。
      debugPrint('[NetMeta] 封面兜底失败: $e');
    }
  }

  /// 缓存清理（设置页入口）。
  Future<void> clearCache() async => db?.clearNetMeta();

  /// 后台批量回填：对本地库缺 NetMeta 的作品逐个拉取。
  ///
  /// 筛选/排序（社团/CV/标签/评分）依赖 NetMeta——仅详情页按需拉取会
  /// 导致大部分作品无数据（实机反馈 2026-09-02：社团/标签筛选空白）。
  /// 串行 + 尊重 Wi-Fi 限制 + 偏好开关；单作品失败不中断。
  Future<void> backfillAll(Iterable<String> rjCodes) async {
    for (final rjCode in rjCodes) {
      // 偏好开关关闭 → 整体退出。
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool('pref_meta_enabled') ?? true)) return;
      try {
        await getMeta(rjCode);
      } catch (_) {
        // 单个失败继续下一个。
      }
    }
  }
}

/// DLsite uses six digits for legacy works and eight digits for newer codes.
String dlsiteCode(String code) {
  final key = canonicalWorkKey(code);
  if (key == null) return code;
  final digits = key.substring(2);
  return '${key.substring(0, 2)}${digits.padLeft(digits.length > 6 ? 8 : 6, '0')}';
}
