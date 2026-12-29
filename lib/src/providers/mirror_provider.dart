import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../services/secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/online_models.dart';
import '../services/kikoeru_api_service.dart';
import '../services/work_identity.dart';

/// 镜像实例（PRD 决策 1：多镜像 + 自动测速选优）。
class MirrorInstance {
  const MirrorInstance({
    required this.host,
    required this.label,
    this.enabled = true,
    this.latencyMs,
  });

  /// 域名或完整 URL。
  final String host;
  final String label;
  final bool enabled;

  /// 最近一次测速延迟；null = 未测/不可达。
  final int? latencyMs;

  MirrorInstance copyWith({
    bool? enabled,
    int? latencyMs,
    bool clearLatency = false,
  }) {
    return MirrorInstance(
      host: host,
      label: label,
      enabled: enabled ?? this.enabled,
      latencyMs: clearLatency ? null : (latencyMs ?? this.latencyMs),
    );
  }
}

/// 镜像管理与选优提供者（PRD §5.12 / 决策 1）。
///
/// - 内置 asmr.one 默认实例 + 用户自定义镜像；
/// - 自动测速选优（可关闭 → 手动固定）；
/// - 当前镜像连续失败 ≥3 次自动触发重测切换；
/// - Token 按实例独立加密存储（flutter_secure_storage / Android Keystore）。
class MirrorProvider extends ChangeNotifier {
  static const String _mirrorsKey = 'mirror_instances';
  static const String _autoSelectKey = 'mirror_auto_select';
  static const String _pinnedHostKey = 'mirror_pinned_host';
  static const String _activeHostKey = 'mirror_active_host';
  static const String _followSourceForWorksKey = 'mirror_follow_source_for_works';
  static const String _worksHostKey = 'mirror_works_host';
  static const String _userKeyPrefix = 'mirror_user_';
  static const String _rememberKeyPrefix = 'mirror_remember_';

  /// 内置默认实例（PRD：asmr.one）。
  static const String defaultHost = 'api.asmr.one';

  /// 内置镜像全集（用户需求 2026-09-01：预置 asmr-100/200/300）。
  static const List<MirrorInstance> builtinMirrors = [
    MirrorInstance(host: 'api.asmr.one', label: 'asmr.one（官方）'),
    MirrorInstance(host: 'api.asmr-100.com', label: 'asmr-100 镜像'),
    MirrorInstance(host: 'api.asmr-200.com', label: 'asmr-200 镜像'),
    MirrorInstance(host: 'api.asmr-300.com', label: 'asmr-300 镜像'),
  ];

  /// v1.0.x 遗留的虚构镜像域名（NXDOMAIN，测速/登录全挂）。
  /// 实机反馈 2026-09-02：预置列表曾写 asmr-100.one 等不存在域名。
  static const Map<String, String> _legacyHostFix = {
    'asmr-100.one': 'api.asmr-100.com',
    'asmr-200.one': 'api.asmr-200.com',
    'asmr-300.one': 'api.asmr-300.com',
  };

  final KikoeruApiService api = KikoeruApiService();

  List<MirrorInstance> _mirrors = List.of(builtinMirrors);
  bool _autoSelect = true;
  String? _pinnedHost;
  bool _followSourceForWorks = true;
  String? _fixedWorksHost;

  /// 当前生效镜像 host（自动模式下 = 延迟最低的可用实例）。
  String _activeHost = defaultHost;

  /// 各实例登录状态（host → 用户）；Token 在 secure storage。
  final Map<String, OnlineUser> _users = {};

  /// 已勾选"记住账号"的镜像（供设置页同步展示）。
  final Set<String> _rememberedHosts = {};
  Set<String> get rememberedHosts => Set<String>.of(_rememberedHosts);

  /// 连续失败计数（触发自动重测切换，PRD 决策 1）。
  int _consecutiveFailures = 0;

  bool _initializing = true;

  List<MirrorInstance> get mirrors => List.unmodifiable(_mirrors);
  bool get autoSelect => _autoSelect;
  String? get pinnedHost => _pinnedHost;
  String get activeHost => _activeHost;
  bool get followSourceForWorks => _followSourceForWorks;

  /// 作品请求与媒体地址的实际来源；关闭跟随后独立于账号站点。
  String get worksHost => _followSourceForWorks
      ? activeHost
      : (_fixedWorksHost ?? activeHost);
  bool get initializing => _initializing;

  MirrorInstance? get activeMirror => _mirrors
      .where((m) => m.host == _activeHost)
      .cast<MirrorInstance?>()
      .firstOrNull;

  /// 当前显示用的登录用户。
  ///
  /// 自动测速会把 `_activeHost` 切到别的镜像（那上面没有会话），
  /// 因此必须回落到"任意一个已登录镜像"，否则界面会在切镜像后
  /// 显示「未登录（游客浏览）」——实机反馈的"掉登录"观感即来源于此。
  OnlineUser? get currentUser =>
      _users[_activeHost] ?? _users[defaultHost] ?? _users.values.firstOrNull;

  /// 会话实际所在的镜像（与"当前浏览用的镜像"区分开）。
  String? get loginHost {
    if (_activeToken?.isNotEmpty == true) return _activeHost;
    if (_defaultToken != null && _defaultToken!.isNotEmpty) return defaultHost;
    for (final e in _customTokens.entries) {
      if (e.value.isNotEmpty) return e.key;
    }
    return null;
  }

  /// 任一镜像有登录会话（评论等需要登录的功能判断，2026-09-02）。
  bool get hasAnyLogin =>
      _defaultToken != null || _customTokens.values.any((t) => t.isNotEmpty);

  MirrorProvider({bool initialize = true}) {
    api.init(defaultHost);
    if (initialize) _init();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = prefs.getStringList(_mirrorsKey) ?? [];
    _mirrors = encoded
        .map((json) {
          try {
            final map = jsonDecode(json) as Map<String, dynamic>;
            var host = map['host'] as String;
            // 历史坏域名迁移 → 官方真实镜像。
            host = _legacyHostFix[host] ?? host;
            return MirrorInstance(
              host: host,
              label: map['label'] as String,
              enabled: map['enabled'] != false,
            );
          } catch (_) {
            return null;
          }
        })
        .whereType<MirrorInstance>()
        .toList();
    // 去重（迁移后可能与内置镜像重复）。
    final seen = <String>{};
    _mirrors = _mirrors.where((m) => seen.add(m.host)).toList();
    if (_mirrors.isEmpty) {
      _mirrors = List.of(builtinMirrors);
    } else {
      // 旧数据补齐内置镜像（去重）。
      for (final builtin in builtinMirrors) {
        if (!_mirrors.any((m) => m.host == builtin.host)) {
          _mirrors.add(builtin);
        }
      }
    }

    _autoSelect = prefs.getBool(_autoSelectKey) ?? true;
    _pinnedHost = prefs.getString(_pinnedHostKey);
    if (_pinnedHost != null) {
      _pinnedHost = _legacyHostFix[_pinnedHost] ?? _pinnedHost;
    }
    _activeHost = prefs.getString(_activeHostKey) ?? _pinnedHost ?? defaultHost;
    _activeHost = _legacyHostFix[_activeHost] ?? _activeHost;
    if (!_mirrors.any((m) => m.host == _activeHost)) {
      _activeHost = defaultHost;
    }
    _followSourceForWorks = prefs.getBool(_followSourceForWorksKey) ?? true;
    _fixedWorksHost = prefs.getString(_worksHostKey);
    if (!_mirrors.any((m) => m.host == _fixedWorksHost)) {
      _fixedWorksHost = _activeHost;
    }
    _applyActiveMirror();
    _initializing = false;
    notifyListeners();

    // 恢复各实例登录态（本地优先，不等网络）。
    await _restoreSessions();

    // 冷启动后台自动测速选优（PRD 决策 1）。
    if (_autoSelect) {
      unawaited(speedTest());
    } else {
      _applyActiveMirror();
    }
    await _persistSourceSelection();

    // 后台校验会话有效性（仅 401 视为凭证作废）。
    unawaited(_validateSessions());
  }

  /// 会话诊断流水（供「服务器与账号」页直接查看，不必连 adb logcat）。
  final List<String> _authLog = [];
  List<String> get authLog => List.unmodifiable(_authLog);
  String? _tokenStoreError;
  String? get tokenStoreError => _tokenStoreError;

  void _logAuth(String message) {
    _authLog.add(message);
    if (_authLog.length > 24) _authLog.removeAt(0);
    debugPrint('[Auth] $message');
  }

  /// 冷启动恢复：**先按本地已有 token + 用户名判定已登录**，再做后台校验。
  ///
  /// 修复实机反馈 2026-10-05「退出再打开就要重新登录」的两处根因：
  /// 1) 旧实现在恢复时同步打 `/api/favourites` 校验，该业务端点返回
  ///    401/403 就 `storage.delete` 把有效 token 删了（每天冷启动删一次）；
  /// 2) 旧实现只在校验通过后才填 `_users`，校验抛错时即使 token 已在内存，
  ///    `currentUser` 仍为 null → 界面显示「未登录（游客浏览）」，
  ///    而收藏/标记其实还是登录态（`hasAnyLogin` 为 true）。
  Future<void> _restoreSessions() async {
    const storage = accountStorage;
    // 插件自检（Android）：主版本升级后旧数据可能已无法解密。
    // flutter_secure_storage 10.x → 11.0.0 属破坏性变更，官方文档明确
    // "data saved using deprecated algorithms will be unusable"；11.0.0 的
    // key-cipher marker 读取缺陷到 11.1.1 才修。这条日志能一眼区分
    // 「token 被误删」与「加密存储根本读不出来」。
    try {
      final up = await storage.checkUpgradeStatus();
      _logAuth(
        '加密存储自检 state=${up.state.name} reason=${up.reason.name} '
        '条目=${up.entryCount} 下次访问将丢弃=${up.willDiscardOnNextAccess}'
        '${up.details == null ? '' : ' · ${up.details}'}',
      );
    } catch (e) {
      _logAuth('加密存储自检不可用：${e.runtimeType}');
    }
    final prefs = await SharedPreferences.getInstance();
    for (final mirror in _mirrors) {
      String? token;
      try {
        token = await storage.read(key: _tokenKey(mirror.host));
      } catch (e) {
        // 读加密存储抛错（Keystore 异常/系统杀策略）→ 不删数据，只记录。
        _logAuth('读取失败 ${mirror.host}：${e.runtimeType}（保留已存数据）');
        continue;
      }
      if (token == null || token.isEmpty) {
        _logAuth('无已存会话：${mirror.host}');
        continue;
      }
      if (mirror.host == defaultHost) {
        _defaultToken = token;
      } else {
        _customTokens[mirror.host] = token;
      }
      final name = prefs.getString(_userKeyPrefix + mirror.host) ?? '';
      if (name.isNotEmpty) {
        _users[mirror.host] = OnlineUser(id: 0, name: name);
      }
      if (prefs.getBool(_rememberKeyPrefix + mirror.host) ?? false) {
        _rememberedHosts.add(mirror.host);
      }
      _logAuth(
        '已恢复会话 ${mirror.host}（token ${token.length} 位'
        '${name.isEmpty ? '' : '，$name'}）',
      );
      notifyListeners();
    }
    _applyActiveMirror();
    notifyListeners();
  }

  /// 会话里当前持有 token 的镜像（host → token）。
  Map<String, String> get _sessionsWithToken {
    final out = <String, String>{};
    final def = _defaultToken;
    if (def != null && def.isNotEmpty) out[defaultHost] = def;
    for (final e in _customTokens.entries) {
      if (e.value.isNotEmpty) out[e.key] = e.value;
    }
    return out;
  }

  /// 后台校验：GET /api/auth/me。**只有 401 才判定凭证作废**。
  ///
  /// 403 = WAF/风控（asmr.one 对非浏览器 UA 常见），5xx/超时 = 服务端或网络，
  /// 这些都不能证明 token 无效，一律保留会话。
  Future<void> _validateSessions() async {
    final sessions = _sessionsWithToken;
    if (sessions.isEmpty) return;
    for (final entry in sessions.entries) {
      final host = entry.key;
      final validationApi = KikoeruApiService()..init(host, entry.value);
      try {
        final info = await validationApi.getUserInfo();
        final name =
            (info['name'] ??
                    (info['user'] is Map
                        ? (info['user'] as Map)['name']
                        : null))
                ?.toString();
        final prefs = await SharedPreferences.getInstance();
        if (name != null && name.isNotEmpty) {
          _users[host] = OnlineUser(
            id: (info['id'] as num?)?.toInt() ?? 0,
            name: name,
          );
          await prefs.setString(_userKeyPrefix + host, name);
        } else if (!_users.containsKey(host)) {
          _users[host] = OnlineUser(id: 0, name: host.split('.').first);
        }
        _logAuth('会话有效 $host');
      } catch (e) {
        final status = e is DioException ? e.response?.statusCode : null;
        if (status == 401) {
          _logAuth('凭证已失效 $host（401）→ 尝试用已记住的账号静默重登');
          final revived = await _trySilentRelogin(host);
          if (!revived) {
            await _dropSession(host, '401 且无可用凭据');
          } else {
            _logAuth('静默重登成功 $host');
          }
        } else {
          _logAuth('暂无法校验 $host（${status ?? e.runtimeType}）→ 保留会话');
        }
      }
      validationApi.close();
      notifyListeners();
    }
    _applyActiveMirror();
    notifyListeners();
  }

  /// 丢弃某镜像会话（token + 用户名 + 记住的账号）。
  Future<void> _dropSession(String host, String reason) async {
    if (host == defaultHost) {
      _defaultToken = null;
    } else {
      _customTokens.remove(host);
    }
    _users.remove(host);
    _rememberedHosts.remove(host);
    api.forgetToken(host);
    const storage = accountStorage;
    await storage.delete(key: _tokenKey(host));
    await storage.delete(key: _accountKey(host));
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_userKeyPrefix + host);
    await prefs.setBool(_rememberKeyPrefix + host, false);
    _logAuth('已清除会话 $host（$reason）');
    notifyListeners();
  }

  static String _tokenKey(String host) => 'kikoeru_token_$host';
  static String _accountKey(String host) => 'kikoeru_account_$host';

  // ---- 镜像管理 ----

  static String _normalizeMirrorAddress(String address) {
    final input = address.trim();
    final uri = Uri.tryParse(
      input.contains('://') ? input : 'https://$input',
    );
    if (uri == null ||
        !const ['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        RegExp(r'\s').hasMatch(input) ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
      throw const FormatException('请输入有效的 HTTP(S) API 根地址，不含路径、参数或账号密码');
    }
    final host = uri.host.toLowerCase();
    final officialHost = host.startsWith('www.') ? host.substring(4) : host;
    if (!uri.hasPort) {
      if (officialHost == 'asmr.one') return defaultHost;
      for (final number in [100, 200, 300]) {
        if (officialHost == 'asmr-$number.com' ||
            officialHost == 'asmr-$number.one') {
          return 'api.asmr-$number.com';
        }
      }
    }
    return uri.origin.startsWith('https://')
        ? uri.origin.substring(8)
        : uri.origin;
  }

  Future<bool> addMirror(String host, {String? label}) async {
    final normalized = _normalizeMirrorAddress(host);
    if (_mirrors.any((m) =>
        KikoeruApiService.normalizeHost(m.host) ==
        KikoeruApiService.normalizeHost(normalized))) {
      return false;
    }
    _mirrors.add(
      MirrorInstance(
        host: normalized,
        label: label?.isNotEmpty == true ? label! : normalized,
      ),
    );
    await _persistMirrors();
    notifyListeners();
    return true;
  }

  Future<void> removeMirror(String host) async {
    if (host == defaultHost) return; // 默认实例不可删。
    _mirrors.removeWhere((m) => m.host == host);
    if (_pinnedHost == host) _pinnedHost = null;
    if (_activeHost == host) {
      _activeHost = defaultHost;
    }
    if (_fixedWorksHost == host) {
      _fixedWorksHost = _activeHost;
    }
    _applyActiveMirror();
    await _persistMirrors();
    await _persistSourceSelection();
    notifyListeners();
  }

  Future<void> setMirrorEnabled(String host, bool enabled) async {
    _mirrors = _mirrors
        .map((m) => m.host == host ? m.copyWith(enabled: enabled) : m)
        .toList();
    await _persistMirrors();
    notifyListeners();
  }

  Future<void> _persistMirrors() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _mirrorsKey,
      _mirrors
          .map(
            (m) => jsonEncode({
              'host': m.host,
              'label': m.label,
              'enabled': m.enabled,
            }),
          )
          .toList(),
    );
  }

  // ---- 测速选优（PRD 决策 1 / 验收 #18） ----

  /// 并发测速全部启用镜像，自动切换到延迟最低的可用实例。
  /// 返回按延迟排序的结果（手动测速入口展示用）。
  Future<List<MirrorInstance>>? _speedTesting;
  Future<List<MirrorInstance>> speedTest() {
    return _speedTesting ??= _runSpeedTest().whenComplete(() {
      _speedTesting = null;
    });
  }

  Future<List<MirrorInstance>> _runSpeedTest() async {
    final startingHost = _activeHost;
    final enabled = _mirrors.where((m) => m.enabled).toList();
    final results = await Future.wait(
      enabled.map((m) async {
        final latency = await KikoeruApiService.healthCheck(m.host);
        return m.copyWith(latencyMs: latency, clearLatency: latency == null);
      }),
    );

    _mirrors = _mirrors.map((m) {
      final tested = results.where((r) => r.host == m.host).firstOrNull;
      return tested ?? m;
    }).toList();
    notifyListeners();

    // 选优：延迟最低的可达实例。
    final reachable = results.where((m) =>
        m.latencyMs != null &&
        _mirrors.any((current) => current.host == m.host && current.enabled))
        .toList()
      ..sort((a, b) => a.latencyMs!.compareTo(b.latencyMs!));

    if (reachable.isNotEmpty) {
      final best = reachable.first;
      if (_autoSelect &&
          _activeHost == startingHost &&
          best.host != _activeHost) {
        debugPrint('[Mirror] 自动切换到最优镜像: ${best.host} (${best.latencyMs}ms)');
        _activeHost = best.host;
        _consecutiveFailures = 0;
        _applyActiveMirror();
      }
    }
    await _persistSourceSelection();
    notifyListeners();
    return results
      ..sort((a, b) => (a.latencyMs ?? 99999).compareTo(b.latencyMs ?? 99999));
  }

  /// 手动固定镜像（关闭自动选优），或传 null 恢复自动。
  Future<void> pinMirror(String? host) async {
    if (host != null && !_mirrors.any((m) => m.host == host)) {
      throw const FormatException('请先添加该备用源');
    }
    final enableMirror = host != null &&
        _mirrors.any((m) => m.host == host && !m.enabled);
    _autoSelect = host == null;
    _pinnedHost = host;
    if (host != null) {
      if (enableMirror) {
        _mirrors = _mirrors
            .map((m) => m.host == host ? m.copyWith(enabled: true) : m)
            .toList();
      }
      _activeHost = host;
      _applyActiveMirror();
    }
    notifyListeners();
    if (enableMirror) await _persistMirrors();
    await _persistSourceSelection();
    if (host == null) unawaited(speedTest());
  }

  Future<void> setFollowSourceForWorks(bool follow) async {
    if (_followSourceForWorks == follow) return;
    _fixedWorksHost = worksHost;
    _followSourceForWorks = follow;
    _applyActiveMirror();
    notifyListeners();
    await _persistSourceSelection();
  }

  Future<void> _persistSourceSelection() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoSelectKey, _autoSelect);
    await prefs.setString(_activeHostKey, _activeHost);
    await prefs.setBool(_followSourceForWorksKey, _followSourceForWorks);
    await prefs.setString(_worksHostKey, worksHost);
    if (_pinnedHost == null) {
      await prefs.remove(_pinnedHostKey);
    } else {
      await prefs.setString(_pinnedHostKey, _pinnedHost!);
    }
  }

  void _applyActiveMirror() {
    final host = worksHost;
    final token = host == defaultHost ? _defaultToken : _customTokens[host];
    if (api.host != KikoeruApiService.normalizeHost(host)) {
      _consecutiveFailures = 0;
    }
    api.switchHost(host, token ?? '');
  }

  /// 登录使用独立客户端，避免切换账号源或后台续登改变作品请求来源。
  Future<(OnlineUser, String)> _loginAt(
    String host,
    String name,
    String password,
  ) async {
    final scoped = KikoeruApiService()..init(host, '');
    try {
      final user = await scoped.login(name, password);
      return (user, scoped.token ?? '');
    } finally {
      scoped.close();
    }
  }

  String? get _activeToken =>
      _activeHost == defaultHost ? _defaultToken : _customTokens[_activeHost];

  // Token 缓存（启动时从 secure storage 恢复；写穿）。
  final Map<String, String> _customTokens = {};
  String? _defaultToken;

  // ---- 登录 / 登出（Token 加密存储，PRD 决策 2） ----

  /// 在任一已登录镜像上执行需登录的请求（收藏等，2026-09-03）。
  /// 返回任务结果；无登录会话返回 null。
  Future<T?> withLoginHost<T>(
    Future<T> Function(KikoeruApiService api) task,
  ) async {
    final target = loginHost;
    if (target == null) return null;
    final scoped = KikoeruApiService()
      ..init(
        target,
        target == defaultHost ? _defaultToken : _customTokens[target],
      );
    try {
      return await task(scoped);
    } finally {
      scoped.close();
    }
  }

  int _accountRevision = 0;
  int get accountRevision => _accountRevision;
  String get accountKey => loginHost == null
      ? 'local'
      : '${KikoeruApiService.normalizeHost(loginHost!)}|${_users[loginHost]?.name ?? ''}';
  String? get accountUserName => _users[loginHost]?.name;
  void accountDataChanged() {
    _accountRevision++;
    notifyListeners();
  }

  /// 登录态标记/评分写入（/api/review）。返回是否成功（未登录返回 false）。
  Future<bool> saveReviewProgress(
    int workId, {
    String? progress,
    int? rating,
    String? reviewText,
  }) async {
    final ok = await withLoginHost((api) async {
      await api.saveReviewProgress(
        workId,
        progress: progress,
        rating: rating,
        reviewText: reviewText,
      );
      return true;
    });
    if (ok == true) accountDataChanged();
    return ok ?? false;
  }

  /// 登录态移除标记。返回是否成功。
  Future<bool> deleteReview(int workId) async {
    final ok = await withLoginHost((api) async {
      await api.deleteReview(workId);
      return true;
    });
    if (ok == true) accountDataChanged();
    return ok ?? false;
  }

  /// 拉取当前用户全部标记（分页合并）；未登录返回空表。
  Future<List<Map<String, dynamic>>> fetchMyReviewsAll({
    int pageSize = 50,
    String? filter,
  }) async {
    return await withLoginHost((api) => api.getMyReviewsAll(filter: filter)) ??
        const [];
  }

  Future<List<Map<String, dynamic>>> fetchAccountPlaylists() async =>
      await withLoginHost((api) => api.getAccountPlaylists()) ?? const [];

  Future<String?> createAccountPlaylist(String name) async {
    final id = await withLoginHost((api) => api.createPlaylist(name));
    if (id != null) accountDataChanged();
    return id;
  }

  Future<bool> addWorkToAccountPlaylist(
    String playlistId,
    String workId, {
    int? serverWorkId,
  }) async {
    final code = RegExp(r'^(RJ|BJ|VJ)', caseSensitive: false).hasMatch(workId)
        ? workId.toUpperCase()
        : 'RJ$workId';
    bool contains(List<Map<String, dynamic>> items) => items.any((row) {
      final w = row['work'] is Map ? row['work'] as Map : row;
      final id = int.tryParse('${w['id'] ?? w['work_id']}');
      return id ==
              (serverWorkId ??
                  int.tryParse(code.replaceFirst(RegExp(r'^[A-Z]+'), ''))) ||
          canonicalWorkKey(w['source_id']?.toString()) ==
              canonicalWorkKey(code);
    });
    final ok = await withLoginHost((api) async {
      if (contains(await api.getPlaylistWorks(playlistId))) return true;
      await api.addWorksToPlaylist(playlistId, [code]);
      for (var attempt = 0; attempt < 3; attempt++) {
        if (contains(await api.getPlaylistWorks(playlistId))) return true;
        await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
      }
      throw KikoeruApiException('服务器尚未确认作品已加入，请刷新歌单后重试', null);
    });
    if (ok == true) accountDataChanged();
    return ok ?? false;
  }

  Future<List<Map<String, dynamic>>> fetchPlaylistWorks(String id) async =>
      await withLoginHost((api) => api.getPlaylistWorks(id)) ?? const [];

  Future<void> editAccountPlaylist(
    String id, {
    required String name,
    required int privacy,
    required String description,
  }) async {
    if (!hasAnyLogin) throw StateError('请先登录');
    await withLoginHost(
      (api) => api.editPlaylist(
        id,
        name: name,
        privacy: privacy,
        description: description,
      ),
    );
    accountDataChanged();
  }

  Future<void> deleteAccountPlaylist(String id, {bool owned = true}) async {
    if (!hasAnyLogin) throw StateError('请先登录');
    await withLoginHost((api) => api.deletePlaylist(id, owned: owned));
    accountDataChanged();
  }

  Future<void> removeAccountPlaylistWork(String id, int workId) async {
    if (!hasAnyLogin) throw StateError('请先登录');
    await withLoginHost((api) async {
      await api.removeWorksFromPlaylist(id, [workId]);
      final remaining = await api.getPlaylistWorks(id);
      if (remaining.any(
        (r) => '${(r['work'] is Map ? r['work']['id'] : r['id'])}' == '$workId',
      ))
        throw StateError('服务器尚未确认移除，请刷新后重试');
    });
    accountDataChanged();
  }

  /// 作品评论拉取：优先走「当前镜像已登录」的会话；若当前镜像未登录
  /// 但其他镜像登录过（自动测速切换场景），临时用登录过的镜像请求并
  /// 恢复（实机反馈 2026-09-02：one 登录后激活镜像切走 → 评论 404）。
  Future<List<Map<String, dynamic>>?> fetchWorkReviews(
    int workId, {
    int page = 1,
    int pageSize = 20,
  }) async {
    return withLoginHost<List<Map<String, dynamic>>?>(
      (api) => api.getWorkReviews(workId, page: page, pageSize: pageSize),
    );
  }

  /// 登录当前镜像。[remember] = true 时把账号一并存入加密存储，
  /// 服务端 token 过期（401）后冷启动可自动重新登录（kikoflu 同款做法）。
  /// 默认不记——密码存本地由用户显式勾选决定。
  Future<OnlineUser> login(
    String name,
    String password, {
    bool remember = false,
  }) async {
    final host = _activeHost;
    final (user, token) = await _loginAt(host, name, password);
    _users[host] = user;
    _tokenStoreError = null;

    const storage = accountStorage;
    if (token.isEmpty) {
      _tokenStoreError = '服务端未返回 token，无法保持登录';
      _logAuth('登录异常 $host：服务端未返回 token');
    } else {
      if (host == defaultHost) {
        _defaultToken = token;
      } else {
        _customTokens[host] = token;
      }
      _applyActiveMirror();
      try {
        await storage.write(key: _tokenKey(host), value: token);
        _logAuth('已写入 token $host（${token.length} 位）');
      } catch (e) {
        // 关键取证点：写入失败 = 本次会话有效但下次冷启动必然掉登录。
        _tokenStoreError = '登录态写入加密存储失败：$e';
        _logAuth('写入 token 失败 $host：${e.runtimeType} —— 冷启动会掉登录');
      }
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_userKeyPrefix + host, user.name);
    await prefs.setBool(_rememberKeyPrefix + host, remember);
    if (remember && token.isNotEmpty) {
      try {
        await storage.write(
          key: _accountKey(host),
          value: jsonEncode({'name': name, 'password': password}),
        );
        _rememberedHosts.add(host);
        _logAuth('已记住账号 $host（token 过期可自动重登）');
      } catch (e) {
        _logAuth('账号存入失败 $host：${e.runtimeType}');
      }
    } else {
      _rememberedHosts.remove(host);
      await storage.delete(key: _accountKey(host));
    }
    notifyListeners();
    return user;
  }

  /// 用记住的账号静默重登（校验 401 后调用）。成功返回 true。
  Future<bool> _trySilentRelogin(String host) async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_rememberKeyPrefix + host) ?? false)) return false;
    String? raw;
    try {
      raw = await accountStorage.read(key: _accountKey(host));
    } catch (e) {
      _logAuth('读取记住的账号失败 $host：${e.runtimeType}');
      return false;
    }
    if (raw == null || raw.isEmpty) return false;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final name = map['name'] as String;
      final password = map['password'] as String;
      final (user, token) = await _loginAt(host, name, password);
      if (token.isEmpty) return false;
      if (host == defaultHost) {
        _defaultToken = token;
      } else {
        _customTokens[host] = token;
      }
      _applyActiveMirror();
      _users[host] = user;
      await accountStorage.write(key: _tokenKey(host), value: token);
      await prefs.setString(_userKeyPrefix + host, name);
      _rememberedHosts.add(host);
      notifyListeners();
      return true;
    } catch (e) {
      _logAuth('静默重登失败 $host：${e.runtimeType}');
      return false;
    }
  }

  /// 登出：清除该镜像的 token、用户名与记住的账号。
  Future<void> logout() async {
    final host = _activeHost;
    await _dropSession(host, '用户主动登出');
  }

  // ---- 失败自动切换（连续失败 ≥3 次，PRD 决策 1） ----

  /// Catalogue misses, auth requirements and local parsing/storage errors do
  /// not establish a broken mirror. Ignore responses from an old host too.
  void reportRequestFailure({required Object error, String? host}) {
    if (host != null &&
        KikoeruApiService.normalizeHost(host) !=
            KikoeruApiService.normalizeHost(worksHost))
      return;
    if (!_isConnectionFailure(error)) return;
    _consecutiveFailures++;
    debugPrint('[Mirror] 请求失败 ($_consecutiveFailures/3): $worksHost');
    if (_followSourceForWorks && _autoSelect && _consecutiveFailures >= 3) {
      _consecutiveFailures = 0;
      unawaited(speedTest());
    }
  }

  static bool _isConnectionFailure(Object error) {
    if (error is KikoeruApiException) {
      final original = error.originalError;
      return original is int
          ? original >= 500 && original <= 599
          : original is Object && _isConnectionFailure(original);
    }
    if (error is! DioException) return false;
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.connectionError => true,
      DioExceptionType.badResponse => (error.response?.statusCode ?? 0) >= 500,
      _ => false,
    };
  }

  void reportRequestSuccess({String? host}) {
    if (host == null ||
        KikoeruApiService.normalizeHost(host) ==
            KikoeruApiService.normalizeHost(worksHost)) {
      _consecutiveFailures = 0;
    }
  }
}
