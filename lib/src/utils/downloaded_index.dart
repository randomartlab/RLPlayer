/// 在线文件树"已下载"标记的名字比对（T-F08）。
///
/// 抽成纯函数并单独成文的原因：这条判定的两种错法都是**静默的**——
/// 比对规则偏严则绿勾永远不亮（用户以为没下载、重复下载一遍），
/// 偏松则全部常亮（标记失去意义）。两种都不会报错，只能靠单测钉住。
///
/// 比对依据（本仓库的既成事实，不是假设）：
/// - `download_service` 落盘路径 = `workRoot / task.relativePath`，
///   而 `relativePath` 直接取 `node.title`（在线标题）；
/// - 本地扫描入库时 `FileNode.relativePath` 是相对作品根目录的路径。
/// 所以两边的 basename 归一后可直接比对；带子目录的在线条目也能命中
/// （在线标题可能就是 `AudioWorks/曲名.mp3`，取 basename 后一致）。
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
