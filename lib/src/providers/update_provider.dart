import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/app_constants.dart';

/// 检查新版（T-D06）：GitHub release API + 底栏/设置页红点。
///
/// 失败一律静默（不弹错误、不改变界面状态）：这是后台顺手做的事，
/// 用户没主动点"检查更新"时弹个"网络失败"纯属打扰；api.github.com
/// 在未挂全局代理时也可能不可达（手机挂 FClash 规则模式，未必命中该域名）。
///
/// 源由用户 2026-10-07 选定：GitHub release API（不是自建下载页），
/// 理由是版本号权威且外网可用。

/// 语义化版本号。只用到 major/minor/patch 三段（本项目的实际形态）。
@immutable
class AppVersion {
  const AppVersion(this.major, this.minor, this.patch);

  final int major;
  final int minor;
  final int patch;

  /// 解析 `1.7.2` / `v1.7.2` / `1.7.2+59`。解析不出返回 null（不猜 0.0.0）。
  static AppVersion? tryParse(String raw) {
    final match = RegExp(r'v?(\d+)\.(\d+)\.(\d+)').firstMatch(raw.trim());
    if (match == null) return null;
    return AppVersion(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    );
  }

  int compareTo(AppVersion other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    return patch.compareTo(other.patch);
  }

  @override
  String toString() => '$major.$minor.$patch';

  @override
  bool operator ==(Object other) =>
      other is AppVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch);
}

/// [latest] 确实比 [current] 新才 true。
///
/// 两个都必须解析成功：任一解析不出就返回 false —— 服务端改了 tag 格式
/// （比如加前缀变成 `release-1.8`）时，宁可不提示，也不要因为字符串比较
/// 误报"有新版"，那会让用户白跑一趟下载。
bool isNewerVersion(String current, String latest) {
  final a = AppVersion.tryParse(current);
  final b = AppVersion.tryParse(latest);
  if (a == null || b == null) return false;
  return b.compareTo(a) > 0;
}

class UpdateProvider extends ChangeNotifier {
  UpdateProvider({Future<String?> Function()? fetchLatest})
    : _fetchLatest = fetchLatest ?? _fetchLatestFromGithub;

  static const _dismissedKey = 'update_dismissed_version';

  final Future<String?> Function() _fetchLatest;

  String? _latest;
  bool _checking = false;

  /// 用户已知晓的版本号（红点不再对它亮，避免每次进 App 都提醒）。
  String? _dismissed;

  bool get checking => _checking;
  String? get latestVersion => _latest;

  /// 有新版可提示。
  bool get hasUpdate =>
      _latest != null &&
      isNewerVersion(kAppVersion, _latest!) &&
      _dismissed != _latest;

  String? get updateUrl =>
      _latest == null ? null : 'https://github.com/$kUpdateRepo/releases';

  /// 静默检查：只在没有结果且没在查时发起（Tab 反复进出不打爆 API，
  /// 匿名访问 api.github.com 有 60 次/小时限流）。
  Future<void> checkSilently() async {
    if (_checking || _latest != null) return;
    await _loadDismissed();
    await _run();
  }

  /// 主动检查（设置页点「检查更新」）：必发请求，失败时把原因给 UI。
  Future<String?> checkManually() async {
    await _loadDismissed();
    return _run(returnError: true);
  }

  Future<void> _loadDismissed() async {
    if (_dismissed != null) return;
    final prefs = await SharedPreferences.getInstance();
    _dismissed = prefs.getString(_dismissedKey);
  }

  Future<String?> _run({bool returnError = false}) async {
    _checking = true;
    notifyListeners();
    try {
      final latest = await _fetchLatest();
      _latest = latest;
      return latest;
    } catch (e) {
      // 静默：保持"无结果"，下次进入还可再试（不把失败缓存成结论）。
      debugPrint('[Update] 检查新版失败（静默）：$e');
      if (returnError) return null;
      return null;
    } finally {
      _checking = false;
      notifyListeners();
    }
  }

  /// 用户点掉红点/已去下载 → 这个版本不再提醒。
  Future<void> dismiss() async {
    final version = _latest;
    if (version == null) return;
    _dismissed = version;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_dismissedKey, version);
  }

  static const String kUpdateRepo = 'randomartlab/RLPlayer';

  /// 取 latest release 的 tag（形如 `v1.6.12`）。
  static Future<String?> _fetchLatestFromGithub() async {
    final response =
        await Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 8),
            receiveTimeout: const Duration(seconds: 8),
            headers: const {'Accept': 'application/vnd.github+json'},
          ),
        ).get<dynamic>(
          'https://api.github.com/repos/$kUpdateRepo/releases/latest',
          options: Options(responseType: ResponseType.json),
        );
    final data = response.data;
    if (data is! Map) return null;
    final tag = data['tag_name'];
    return tag is String && tag.isNotEmpty ? tag : null;
  }
}
