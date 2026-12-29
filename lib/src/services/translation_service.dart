import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'app_log.dart';

/// 免费翻译服务（照抄 kikoflu 思路：Google 免费端点 + 失败回退原文）。
///
/// 端点选择（实测 2026-10-11，中国大陆直连）：
/// - `translate.google.com/m`（网页端点）→ 302 跳 `/sorry/` 人机验证，**已失效** ❌
///   实机表现为 v1.7.3「所有翻译按钮点了都没结果」：旧解析匹配不到
///   `result-container` 就静默返回 null，四个入口一律回落原文，看不出是失败。
/// - `translate_a/single?client=gtx&dt=t` → 200 可用 ✅
///   `dt=t` **不能缺**：缺了返回 `[null,null,""]` 空壳（200 但没有内容）。
/// - `clients5.google.com/translate_a/t?client=dict-chrome-ex` → 200 备用 ✅
///   仅 GET 可用（POST 会被跳 `/sorry/`），作备用项固定走 GET。
///
/// 请求方式：主路径用 POST form-encoded（评论正文可达数千字符，GET 拼 URL 有
/// 超长风险；实测 POST/GET 返回体一致），备用 host 走 GET。多 host 依次回退。
///
/// 仅对非中文文本生效（[isMostlyChinese] 判定），结果带内存缓存。
class TranslationService {
  TranslationService._();

  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 6),
      // 单 host 上限 6s：三个端点最坏情况（断网时全走连接超时）控制在
      // ~20s 内出 error，不会把「点了没反应」换成「转半天才报错」。
      sendTimeout: const Duration(seconds: 6),
      receiveTimeout: const Duration(seconds: 6),
      // 保留浏览器 UA：gtx 端点无 UA 也通，但网页类端点会因缺 UA 直接拒。
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
      },
    ),
  );

  /// 翻译缓存（进程内存级；同名文件树反复进出不再请求）。
  static final Map<String, String> _cache = <String, String>{};

  /// 失败记录：端点系统性挂掉时，60 秒内同一文本不再重试（不缓存"译文"，
  /// 过期后可以重试），避免整棵文件树几百行逐行撞超时、把 UI 拖成假死。
  /// 值存「上次失败原因」，冷却期间的提示能说出为什么。
  static final Map<String, String> _failures = <String, String>{};
  static const Duration _failureCooldown = Duration(seconds: 60);

  /// 全局熔断：连 [_breakerThreshold] 次全 host 失败（中间没有成功）则认为
  /// 翻译服务整体不可用，后续请求**不再碰网**直接报错，直到 [_breakerUntil]。
  ///
  /// 没它会很难看：600 行文件树碰上断网时，每行都要跑完整个重试周期，
  /// 用户看到的是“转了十几分钟还是没译文”。
  static const int _breakerThreshold = 3;
  static int _consecutiveFailures = 0;
  static DateTime? _breakerUntil;
  static String? _breakerReason;

  /// 一次尝试的结果标记。
  static const String okTag = 'ok';
  static const String skipTag = 'skip'; // 空/纯中文/原样返回：非错误，保持原文
  static const String errorTag = 'error'; // 端点不可用：计入失败率

  /// 判断文本是否主要为中日韩表意文字（是则无需翻译）。
  ///
  /// kikoflu 同款思路：仅对非中文标题/文件名生效（用户需求 2026-09-02）。
  /// 日文假名也算"无需翻译"以外的情形——但用户明确要求翻译日文文件名，
  /// 所以只豁免中文汉字为主（含少量假名混排时若汉字占比高也豁免）。
  static bool isMostlyChinese(String text) {
    final chars = text.replaceAll(RegExp(r'[\s\d\p{P}]', unicode: true), '');
    if (chars.isEmpty) return false;
    final cjk = chars.runes.where((r) => r >= 0x4E00 && r <= 0x9FFF).length;
    final kana = chars.runes
        .where((r) => (r >= 0x3040 && r <= 0x30FF) || r == 0x30FC)
        .length;
    // 无假名且汉字占绝大多数 → 中文。
    if (kana == 0) return cjk / chars.length > 0.5;
    // 有假名：假名占比低且汉字多 → 疑似中文夹杂符号，视为中文。
    return kana / chars.length < 0.15 && cjk / chars.length > 0.6;
  }

  /// 翻译文本；中文/失败返回 null（调用方保持原文）。
  ///
  /// 需要区分「没内容可译」和「端点挂了」的入口请用 [attemptOne] 或
  /// [translateBatchDetailed]，否则失败会被这次的静默回落问题重演一遍。
  static Future<String?> translate(String text, {String to = 'zh-CN'}) async {
    final (tag, payload) = await attemptOne(text, to: to);
    return tag == okTag ? payload : null;
  }

  /// 单条尝试并带结果标记：`(ok, 译文)` / `(skip, 原文)` / `(error, 原因)`。
  static Future<(String tag, String payload)> attemptOne(
    String text, {
    String to = 'zh-CN',
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || isMostlyChinese(trimmed)) {
      return (skipTag, trimmed);
    }
    final cacheKey = '$to|$trimmed';
    final cached = _cache[cacheKey];
    if (cached != null) return (okTag, cached);
    // 全局熔断优先：服务整体挂了时一行也不该再去撞网络。
    if (_breakerOpen()) {
      return (errorTag, _breakerReason ?? '翻译服务暂不可用');
    }
    if (_inCooldown(cacheKey)) {
      return (errorTag, _failures[cacheKey] ?? '翻译服务暂不可用');
    }

    final (tag, payload, systemic) = await _attempt(trimmed, to);
    if (tag == okTag) {
      _cache[cacheKey] = payload;
      _failures.remove(cacheKey);
      _consecutiveFailures = 0; // 成功一次就当服务已恢复
      return (okTag, payload);
    }
    _failures[cacheKey] = payload;
    _failureAt[cacheKey] = DateTime.now();
    if (systemic) {
      // IP 正被 /sorry/ 拦着：不再让剩下几百行逐行去撞（每撞一次都是
      // 在给这台 IP 的限流计时器续期）。
      _openBreaker(payload, immediate: true);
    } else {
      _consecutiveFailures++;
      if (_consecutiveFailures >= _breakerThreshold) {
        _openBreaker(payload, immediate: false);
      }
    }
    AppLog.instance.warn('翻译', '$payload ← ${_ellipsis(trimmed)}');
    return (tag, payload);
  }

  static void _openBreaker(String reason, {required bool immediate}) {
    _breakerUntil = DateTime.now().add(_failureCooldown);
    _breakerReason = reason;
    AppLog.instance.warn(
      '翻译',
      '熔断${immediate ? '（IP 级拦截，立即）' : '（$_consecutiveFailures 连失）'}：$reason（暂停 ${_failureCooldown.inSeconds}s）',
    );
  }

  static bool _breakerOpen() {
    final until = _breakerUntil;
    if (until == null) return false;
    if (DateTime.now().isAfter(until)) {
      _breakerUntil = null;
      _breakerReason = null;
      _consecutiveFailures = 0;
      return false;
    }
    return true;
  }

  /// 依次试各 host：单个 host 先 POST 再 GET（仅网络抖动类才重试）。
  ///
  /// 【为什么 block 不换 host 接着试】三个 host 共用 Google 一套限流，
  /// /sorry/ 是按 IP 判的：一条被拦后再挨个试完剩下 host，只是把同一个
  /// 拦截器多敲几下，反而延长了封禁（2026-10-11 实测：连续请求数百条后
  /// 三个 host 同时 302）。因此 block 直接带出 `systemic` 让上层熔断。
  ///
  /// 总耗时上限 [_attemptBudget]：断网时 host 各自走连接超时会堆到 ~30s，
  /// 那就只是把「点了没反应」换成「转半天才报错」，同样难用。
  static const Duration _attemptBudget = Duration(seconds: 14);

  /// 一次批量尝试的结果：`(标记, 内容, 是否 IP 级拦截)`。
  static Future<(String tag, String payload, bool systemic)> _attempt(
    String text,
    String to,
  ) async {
    String? lastError;
    var blocked = 0;
    final budget = Stopwatch()..start();
    for (final endpoint in _endpoints) {
      final bool isAlt = endpoint.contains('clients5');
      // 备用 host 只有 GET 可用，不必跑两轮。
      final rounds = isAlt ? 1 : 2;
      final host = Uri.parse(endpoint).host;
      for (var attempt = 0; attempt < rounds; attempt++) {
        if (budget.elapsed > _attemptBudget) {
          return (
            errorTag,
            '${lastError ?? '翻译端点均不可用'}（已超时，换网络后重试）',
            blocked > 0,
          );
        }
        final r = await _fetchRaw(endpoint, text, to, preferPost: attempt == 0);
        if (r.$1 == _FetchTag.ok) return (okTag, r.$2, false);
        if (r.$1 == _FetchTag.skip) {
          // 端点正常，只是这句本来就不需要/没法译（纯编号、罗马字等）。
          return (skipTag, text, false);
        }
        lastError = '$host ${r.$2}';
        if (r.$3) {
          blocked++;
          break; // 这个 host 在拦，换下一个（不做原地重试）
        }
        if (attempt < rounds - 1) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
    }
    // 两个及以上 host 同跳 /sorry/ → 就是 IP 级拦截，没跑完剩下那些也一样。
    return (errorTag, lastError ?? '翻译端点均不可用', blocked >= 2);
  }

  static final Map<String, DateTime> _failureAt = <String, DateTime>{};

  static bool _inCooldown(String cacheKey) {
    final at = _failureAt[cacheKey];
    if (at == null) return false;
    if (DateTime.now().difference(at) >= _failureCooldown) {
      _failureAt.remove(cacheKey);
      _failures.remove(cacheKey);
      return false;
    }
    return true;
  }

  /// 批量翻译（文件树整树翻译；逐条并发受限，分批小并发）。
  ///
  /// 返回 原文 → 译文 映射；失败/中文条目不在结果中。
  static Future<Map<String, String>> translateBatch(
    List<String> texts, {
    String to = 'zh-CN',
    void Function(int done, int total)? onProgress,
  }) async =>
      (await translateBatchDetailed(texts, to: to, onProgress: onProgress)).map;

  /// [translateBatch] 的详细版：额外给出 attempted / 失败数 / 首个失败原因，
  /// 调用方据此在「一条都没成」时明确告诉用户是端点不可用，
  /// 而不是显示「已翻译 0 句」这种看起来像没内容的假成功。
  ///
  /// [maxItems] 限定**单次**送译条数：逐条节流（~3.8 条/秒）是为了不把 IP
  /// 送进 /sorry/，碰到几百行的整树时不加上限就变成“转两三分钟还在转”。
  /// 超出部分保持原文（不谎称全部完成）。
  static const int defaultMaxItems = 80;

  static Future<BatchTranslation> translateBatchDetailed(
    List<String> texts, {
    String to = 'zh-CN',
    int? maxItems,
    void Function(int done, int total)? onProgress,
  }) async {
    final map = <String, String>{};
    // 去重：重复句只请求一次（省配额，也是整篇字幕的既有行为）。
    final pending = <String>[];
    final seen = <String>{};
    for (final t in texts) {
      final trimmed = t.trim();
      if (trimmed.isEmpty || seen.contains(trimmed)) continue;
      if (isMostlyChinese(trimmed)) continue;
      seen.add(trimmed);
      pending.add(trimmed);
    }
    final cap = (maxItems ?? defaultMaxItems).clamp(1, 400);
    final skippedOverCap = pending.length > cap;
    if (skippedOverCap) pending.removeRange(cap, pending.length);
    final total = pending.length;
    if (total == 0) return BatchTranslation(map: const {}, attempted: 0);

    var handled = 0;
    var errors = 0;
    String? firstError;
    var aborted = false;
    var index = 0;

    Future<void> worker() async {
      while (!aborted) {
        final i = index++;
        if (i >= total) return;
        final text = pending[i];
        final (tag, payload) = await attemptOne(text, to: to);
        if (tag == okTag) {
          map[text] = payload;
        } else if (tag == errorTag) {
          errors++;
          firstError ??= payload;
          // 熔断：已处理 ≥3 条、失败 ≥3 且失败率 >1/3 → 系统性故障，
          // 剩余条目不再逐行撞超时（容忍个别抖动，拦截端点被拦/断网）。
          final done = handled + 1;
          if (done >= 3 && errors >= 3 && errors * 3 > done) {
            aborted = true;
            AppLog.instance.warn('翻译', '批量中断：$errors/$done 条失败（$firstError）');
            return;
          }
        }
        handled++;
        onProgress?.call(handled, total);
      }
    }

    await Future.wait(
      List.generate(concurrency.clamp(1, total), (_) => worker()),
    );
    return BatchTranslation(
      map: map,
      attempted: total,
      errors: errors,
      firstError: firstError,
      truncated: skippedOverCap,
    );
  }

  /// 小并发（免费端点对高频请求敏感）。
  static const int concurrency = 3;

  /// 批量翻译的最小请求间隔。**这条是限流复发的直接预防**：
  /// 600 行文件树用 3 并发无间隔猛打，足以把自己的 IP 送进 Google 的
  /// /sorry/ 人机验证（2026-10-11 实测：连续数百条后三 host 同时 302，
  /// 且是 IP 级、几十分钟内所有翻译都废）。逐条节流 + 熔断才能不复发。
  static const Duration _minRequestGap = Duration(milliseconds: 260);

  /// 下一条请求允许发起的最早时刻（单调排队，不靠锁库：
  /// synchronized 只是传递依赖，直接 import 会被上游升级打断）。
  static DateTime _nextSlot = DateTime.fromMillisecondsSinceEpoch(0);

  /// 排队到属于自己的时间片；并发 worker 各自拿到不同间隔后的时刻。
  static Future<void> _pace() async {
    final now = DateTime.now();
    final mine = _nextSlot.isAfter(now) ? _nextSlot : now;
    _nextSlot = mine.add(_minRequestGap);
    final wait = mine.difference(now);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
  }

  // ---- 端点与解析 ----

  static const List<String> _endpoints = [
    'https://translate.googleapis.com/translate_a/single',
    'https://translate.google.com/translate_a/single',
    'https://clients5.google.com/translate_a/t',
  ];

  /// 单个 host 的一次请求结果：第三项 `blocked` 代403/429/302 这类「别重试、直接换 host」。
  static Future<(_FetchTag, String, bool)> _fetchRaw(
    String endpoint,
    String text,
    String to, {
    required bool preferPost,
  }) async {
    final bool isAlt = endpoint.contains('clients5');
    final bool usePost = preferPost && !isAlt;
    final params = <String, String>{
      'client': isAlt ? 'dict-chrome-ex' : 'gtx',
      if (!isAlt) 'dt': 't', // gtx 缺 dt=t 会返回空壳
      'sl': 'auto',
      'tl': to,
      'q': text,
    };
    await _pace();
    try {
      final response = await _dio.request<dynamic>(
        endpoint,
        // POST 时文本进 body（避开 URL 长度上限），GET 时才拼 query。
        queryParameters: usePost ? null : params,
        data: usePost ? params : null,
        options: Options(
          method: usePost ? 'POST' : 'GET',
          contentType: usePost ? Headers.formUrlEncodedContentType : null,
          responseType: ResponseType.plain,
          // 302 到 /sorry/ 不能算成功：按错误处理，好让上层换 host。
          followRedirects: false,
          validateStatus: (code) => code != null && code >= 200 && code < 300,
        ),
      );
      final body = response.data?.toString();
      if (body == null || body.trim().isEmpty) {
        return (_FetchTag.error, '返回空响应', false);
      }
      final parsed = isAlt ? parseChromeDict(body) : parseGtx(body);
      if (parsed == null || parsed.isEmpty) {
        // 空壳（缺 dt=t 的返回形状）或非 JSON（被拦到验证页）：
        // 该 host 不可用，换下一个而不是当成功。
        return (_FetchTag.error, '返回空响应', false);
      }
      if (parsed == text) {
        // 端点没坏，只是这句译不出差异（纯编号、罗马字、已是英文专有名）。
        // ⚠ 不能用 isMostlyChinese(parsed) 判「无需译」：目标语言就是中文，
        //   任何成功译文都会被它命中而误判成 skip（自测拓出来的坑）。
        return (_FetchTag.skip, text, false);
      }
      return (_FetchTag.ok, parsed, false);
    } on DioException catch (e) {
      return (_FetchTag.error, _describeDio(e), _isBlocked(e));
    } catch (e) {
      return (_FetchTag.error, '$e', false);
    }
  }

  static String _describeDio(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
        return '连接超时';
      case DioExceptionType.sendTimeout:
        return '发送超时';
      case DioExceptionType.receiveTimeout:
        return '接收超时';
      case DioExceptionType.badResponse:
        return 'HTTP ${e.response?.statusCode}';
      case DioExceptionType.cancel:
        return '已取消';
      default:
        return '网络不可达';
    }
  }

  /// 反爬拦截 / 被墙类错误：不要原地重试，直接换下一个 host。
  static bool _isBlocked(DioException e) {
    if (e.type == DioExceptionType.badResponse) {
      final code = e.response?.statusCode ?? 0;
      return code == 302 || code == 403 || code == 429;
    }
    return e.type == DioExceptionType.connectionError;
  }

  /// 解析 `translate_a/single?client=gtx&dt=t` 响应。
  ///
  /// 形如 `[[["译文1","原文1",null,…],["译文2","原文2",…]],null,"en",…]`：
  /// 长文本会被拆成分句段，译文必须**按顺序全部拼接**，只取第一段是错的
  /// （长评论、整篇字幕都靠这一步；旧版用正则只取一个 div 也是同类毛病）。
  /// 空壳 `[null,null,""]`、非 JSON、验证页 HTML 一律返回 null。
  @visibleForTesting
  static String? parseGtx(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! List || decoded.isEmpty) return null;
      final segments = decoded.first;
      if (segments is! List) return null;
      final out = StringBuffer();
      for (final seg in segments) {
        if (seg is List && seg.isNotEmpty && seg.first is String) {
          out.write(seg.first as String);
        }
      }
      final result = out.toString().trim();
      return result.isEmpty ? null : result;
    } on FormatException {
      return null;
    }
  }

  /// 解析 `clients5…?client=dict-chrome-ex` 响应：`[["译文","src"]]`。
  @visibleForTesting
  static String? parseChromeDict(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! List || decoded.isEmpty) return null;
      final first = decoded.first;
      if (first is List && first.isNotEmpty && first.first is String) {
        final result = (first.first as String).trim();
        return result.isEmpty ? null : result;
      }
      return null;
    } on FormatException {
      return null;
    }
  }

  static String _ellipsis(String text) =>
      text.length <= 40 ? text : '${text.substring(0, 40)}…';

  /// 仅供测试清缓存。
  static void clearCache() {
    _cache.clear();
    _failures.clear();
    _failureAt.clear();
    _consecutiveFailures = 0;
    _breakerUntil = null;
    _breakerReason = null;
  }
}

/// 单次 host 请求的结果类型（内部用，对外的 ok/skip/error 标记由 [attemptOne] 统一）。
enum _FetchTag { ok, skip, error }

/// 批量翻译结果：译文映射 + 送译条数 + 失败情况。
class BatchTranslation {
  const BatchTranslation({
    required this.map,
    required this.attempted,
    this.errors = 0,
    this.firstError,
    this.truncated = false,
  });

  /// 原文（trim 后）→ 译文。
  final Map<String, String> map;

  /// 实际送去翻译的条数（中文/空行已剔除）。
  final int attempted;

  /// 因端点不可用而失败的条数（中文跳过不计）。
  final int errors;

  /// 首个失败原因，用于给用户一句能看懂的话。
  final String? firstError;

  /// 因超过单次上限而未送译（这些行保持原文，不算失败）。
  final bool truncated;

  bool get isEmpty => map.isEmpty;
  int get translatedCount => map.length;

  /// 一条都没译出来、且确实有内容要译、且有失败 → 判端点故障。
  bool get unavailable => attempted > 0 && map.isEmpty && errors > 0;

  /// 给用户的失败说明（[unavailable] 为 true 时非空）。
  String get userMessage =>
      unavailable ? '翻译服务暂时不可用（$firstError），已尝试多个端点；稍后重试或检查网络' : '';
}

/// 端点整体不可用时抛出，让上层（整篇字幕）把它显示为失败原因，
/// 而不是「已翻译 0 句」这种看起来像字幕本身没内容的假成功。
class TranslationUnavailableException implements Exception {
  const TranslationUnavailableException(this.message);
  final String message;
  @override
  String toString() => message;
}
