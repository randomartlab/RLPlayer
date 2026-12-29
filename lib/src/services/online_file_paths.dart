import '../models/online_models.dart';

/// Original tree paths are the identity: disc A/01 and disc B/01 are distinct.
Map<OnlineFileNode, String> onlineFilePaths(
  List<OnlineFileNode> tree, {
  bool skipUnavailable = false,
}) {
  final out = <OnlineFileNode, String>{};
  final paths = <String>{};
  void walk(List<OnlineFileNode> nodes, String parent) {
    for (final node in nodes) {
      final String path;
      try {
        path = safeDownloadPath(
          parent.isEmpty ? node.title : '$parent/${node.title}',
        );
      } on FormatException {
        if (!skipUnavailable) rethrow;
        continue;
      }
      if (node.isFolder) {
        out[node] = path;
        walk(node.children, path);
      } else {
        if (!paths.add(path) && !skipUnavailable) {
          throw StateError('作品内存在重复文件路径：$path');
        }
        out[node] = path;
      }
    }
  }

  walk(tree, '');
  if (skipUnavailable) {
    // A duplicate resource path is ambiguous, not an alias for the first row.
    final counts = <String, int>{};
    for (final path in out.values) {
      counts.update(path, (count) => count + 1, ifAbsent: () => 1);
    }
    void removeAmbiguous(List<OnlineFileNode> nodes, {bool blocked = false}) {
      for (final node in nodes) {
        final path = out[node];
        final unavailable = blocked || path == null || counts[path] != 1;
        if (unavailable) out.remove(node);
        if (node.isFolder) removeAmbiguous(node.children, blocked: unavailable);
      }
    }

    removeAmbiguous(tree);
  }
  return out;
}

String safeDownloadPath(String value) {
  final path = value.replaceAll(r'\', '/');
  final parts = path.split('/');
  if (path.isEmpty ||
      path.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(path) ||
      parts.any(
        (s) =>
            s.isEmpty ||
            s == '.' ||
            s == '..' ||
            s.startsWith('.') ||
            RegExp(r'[\x00-\x1f]').hasMatch(s),
      )) {
    throw FormatException('文件路径不安全：$value');
  }
  return parts.join('/');
}
