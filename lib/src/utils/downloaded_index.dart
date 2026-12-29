/// 在线文件树"已下载"标记的名字比对（T-F08）。
///
/// 抽成纯函数并单独成文的原因：这条判定的两种错法都是**静默的**——
/// 比对规则偏严则绿勾永远不亮（用户以为没下载、重复下载一遍），
/// 偏松则全部常亮（标记失去意义）。两种都不会报错，只能靠单测钉住。
///
/// 旧版名字索引用于兼容历史调用。完整下载及在线文件树已改用原相对路径，
/// 见 online_file_paths.dart 与 online_playback.dart，避免同名音轨误判。
library;

/// 本地作品内的相对路径 → 可比对的 basename 索引（小写）。
Set<String> localNameIndex(Iterable<String> relativePaths) => {
  for (final path in relativePaths)
    if (path.trim().isNotEmpty) baseName(path).toLowerCase(),
};

/// 在线节点标题是否命中本地索引。
bool isDownloadedLocally(Set<String> index, String onlineTitle) {
  if (index.isEmpty) return false;
  final name = baseName(onlineTitle).toLowerCase();
  // 空白标题（服务端偶发）不参与比对：否则一堆脏条目会因为同名而互标"已下载"。
  if (name.trim().isEmpty) return false;
  return index.contains(name);
}

/// 路径最后一段（'/' 与 '\' 都当分隔符：Windows 打包的 zip 里全是反斜杠）。
String baseName(String path) {
  final slash = path.replaceAll(r'\', '/').lastIndexOf('/');
  return slash < 0 ? path : path.substring(slash + 1);
}
