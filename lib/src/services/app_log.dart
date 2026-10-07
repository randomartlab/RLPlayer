import 'dart:async';

/// 日志级别。
enum LogLevel { debug, info, warn, error }

/// 一条日志。
class LogEntry {
  LogEntry({
    required this.time,
    required this.level,
    required this.tag,
    required this.message,
  });

  final DateTime time;
  final LogLevel level;
  final String tag;
  final String message;

  String get line =>
      '${time.toIso8601String().substring(0, 19)} '
      '[${level.name.toUpperCase()}] [$tag] $message';
}

/// 应用内日志服务（借鉴 kikoflu LogService，去掉文件依赖）。
///
/// 为什么必须有：此前全项目只有散落的 `debugPrint`，用户报「某接口返回了什么」
/// 「为什么那首歌没响」时完全无法回溯。环形缓冲 + 级别 + 关键字，
/// 配合设置页的日志界面即可在不连 adb 的情况下取到现场证据。
class AppLog {
  AppLog._();

  static final AppLog instance = AppLog._();

  static const int _capacity = 5000;
  static const int _maxLineChars = 500;

  final List<LogEntry> _entries = [];
  final StreamController<LogEntry> _controller =
      StreamController<LogEntry>.broadcast();

  Stream<LogEntry> get onEntry => _controller.stream;
  List<LogEntry> get entries => List.unmodifiable(_entries);

  void debug(String tag, String message) => _add(LogLevel.debug, tag, message);
  void info(String tag, String message) => _add(LogLevel.info, tag, message);
  void warn(String tag, String message) => _add(LogLevel.warn, tag, message);
  void error(String tag, String message) => _add(LogLevel.error, tag, message);

  void _add(LogLevel level, String tag, String message) {
    // 自动解析 `[Tag]` 前缀：让散落的 debugPrint('[Auth] …') 之类
    // 不用改调用点也能按模块归类（kikoflu LogService 同款）。
    var effectiveTag = tag;
    var body = message;
    final match = RegExp(r'^\[(.*?)\]\s*').firstMatch(message);
    if (match != null && effectiveTag == 'App') {
      effectiveTag = match.group(1)!;
      body = message.substring(match.end);
    }
    // 关键字自动升级：接口/播放现场常把失败写在正文里而非级别上。
    var effective = level;
    final lower = body.toLowerCase();
    if (effective != LogLevel.error &&
        (lower.contains('exception') ||
            lower.contains('failed') ||
            lower.contains('失败') ||
            lower.contains('denied') ||
            lower.contains('禁止'))) {
      effective = LogLevel.warn;
    }
    final entry = LogEntry(
      time: DateTime.now(),
      level: effective,
      tag: effectiveTag,
      message: body.length > _maxLineChars
          ? '${body.substring(0, _maxLineChars)}…（截断）'
          : body,
    );
    _entries.add(entry);
    if (_entries.length > _capacity) {
      _entries.removeRange(0, _entries.length - _capacity);
    }
    if (!_controller.isClosed) _controller.add(entry);
    // 注：不在此调用 debugPrint —— main() 里把 debugPrint 接到了本服务，
    // 这里再打会递归。logcat 通道由那个包装负责。
  }

  void clear() => _entries.clear();

  /// 导出为纯文本（供复制/发送）。
  String exportText({String? keyword}) {
    final filtered = _applyFilter(_entries, keyword);
    return filtered.map((e) => e.line).join('\n');
  }

  List<LogEntry> query({String? keyword, LogLevel? minLevel}) {
    var out = _applyFilter(_entries, keyword);
    if (minLevel != null) {
      out = out.where((e) => e.level.index >= minLevel.index).toList();
    }
    return out;
  }

  static List<LogEntry> _applyFilter(List<LogEntry> source, String? keyword) {
    if (keyword == null || keyword.trim().isEmpty) return source;
    final k = keyword.toLowerCase();
    return source
        .where((e) =>
            e.message.toLowerCase().contains(k) ||
            e.tag.toLowerCase().contains(k))
        .toList();
  }
}
