/// [title] 是否只是空串或作品编号本身（如 `RJ01781490`），没有本地可读标题。
///
/// 只有这种无信息量的本地标题才允许用网络标题补全；文件夹/元数据里的
/// 中文或日文标题始终优先，不能用 dlsite 等网络标题覆盖。
bool isBareWorkTitle(String title, String? rjCode) {
  final trimmed = title.trim();
  if (trimmed.isEmpty) return true;
  if (!RegExp(
    r'^(RJ|BJ|VJ)\s*0*\d{1,8}$',
    caseSensitive: false,
  ).hasMatch(trimmed)) {
    return false;
  }
  if (rjCode == null || rjCode.trim().isEmpty) return true;
  return canonicalWorkKey(trimmed) == canonicalWorkKey(rjCode);
}

/// Stable work keys preserve RJ/BJ/VJ while folding numeric zero padding.
String? canonicalWorkKey(String? value) {
  if (value == null) return null;
  final match = RegExp(
    r'(RJ|BJ|VJ)0*(\d{1,8})(?!\d)',
    caseSensitive: false,
  ).firstMatch(value);
  if (match == null) return null;
  return '${match[1]!.toUpperCase()}${int.parse(match[2]!)}';
}

/// The nearest explicit component wins over an outer collection's name.
String? workKeyInPath(String path) {
  for (final part in path.replaceAll(r'\', '/').split('/').reversed) {
    final key = canonicalWorkKey(part);
    if (key != null) return key;
  }
  return null;
}
