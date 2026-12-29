import '../models/work.dart';

String treePath(String path) => path
    .replaceAll(r'\', '/')
    .split('/')
    .where((p) => p.isNotEmpty && p != '.')
    .join('/');

int naturalFileCompare(String a, String b) {
  final aa = RegExp(
    r'\d+|\D+',
  ).allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final bb = RegExp(
    r'\d+|\D+',
  ).allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < aa.length && i < bb.length; i++) {
    final an = int.tryParse(aa[i]), bn = int.tryParse(bb[i]);
    final result = an != null && bn != null
        ? an.compareTo(bn)
        : aa[i].compareTo(bb[i]);
    if (result != 0) return result;
  }
  return aa.length.compareTo(bb.length);
}

class FileTreeFolderInfo {
  const FileTreeFolderInfo({
    required this.path,
    required this.childFolders,
    required this.childFiles,
    required this.audioTracks,
    required this.subtitles,
  });

  /// treePath 规范化路径；'' = 作品根目录。
  final String path;

  /// 直接子目录数。
  final int childFolders;

  /// 直接子文件数。
  final int childFiles;

  /// 递归可播放音频数（含直接与所有子孙）。
  final int audioTracks;

  /// 递归字幕/歌词节点数。
  final int subtitles;

  int get directChildren => childFolders + childFiles;
}

class FileTreeSnapshot {
  const FileTreeSnapshot({
    required this.rootChildren,
    required this.childrenByFolder,
    required this.folders,
    required this.maxDepth,
  });

  final List<FileNode> rootChildren;
  final Map<String, List<FileNode>> childrenByFolder;
  final Map<String, FileTreeFolderInfo> folders;
  final int maxDepth;

  List<FileNode> childrenOf(String folderPath) =>
      childrenByFolder[treePath(folderPath)] ?? const [];

  FileTreeFolderInfo folderOf(String folderPath) {
    final key = treePath(folderPath);
    return folders[key] ??
        FileTreeFolderInfo(
          path: key,
          childFolders: 0,
          childFiles: 0,
          audioTracks: 0,
          subtitles: 0,
        );
  }
}

/// 把目录节点规范化并补全缺失的虚拟父目录，按父子关系分组排序。
/// orderedFileTree 与 analyzeFileTree 共用，保证排序与虚拟目录语义一致。
({Map<String, FileNode> nodes, Map<String, List<FileNode>> groups})
_normalizeFileTree(List<FileNode> source) {
  final nodes = <String, FileNode>{};
  for (final n in source) {
    nodes[treePath(n.relativePath)] = n;
  }
  // Older indexes may omit non-audio folders. Reconstruct only missing parents.
  for (final n in source) {
    var parent = treePath(n.parentPath);
    while (parent.isNotEmpty) {
      final parts = parent.split('/');
      final directory = parent;
      nodes.putIfAbsent(
        directory,
        () => FileNode(
          id: -1,
          workId: n.workId,
          isDirectory: true,
          name: parts.last,
          relativePath: directory,
          parentPath: parts.take(parts.length - 1).join('/'),
        ),
      );
      parent = parts.take(parts.length - 1).join('/');
    }
  }
  final groups = <String, List<FileNode>>{};
  for (final n in nodes.values) {
    groups.putIfAbsent(treePath(n.parentPath), () => []).add(n);
  }
  for (final rows in groups.values) {
    rows.sort(
      (a, b) => a.isDirectory == b.isDirectory
          ? naturalFileCompare(a.name, b.name)
          : a.isDirectory
          ? -1
          : 1,
    );
  }
  return (nodes: nodes, groups: groups);
}

bool _playableAudioNode(FileNode node) =>
    !node.isDirectory &&
    !node.isSubtitleFile &&
    !node.isImageFile &&
    !node.isVideoFile &&
    node.filePath != null;

/// 一次扫描得到目录统计、逐层子项与最大深度。
/// 空 source 返回空列表/空 map，maxDepth 为 0。
FileTreeSnapshot analyzeFileTree(List<FileNode> source) {
  if (source.isEmpty) {
    return const FileTreeSnapshot(
      rootChildren: [],
      childrenByFolder: {},
      folders: {},
      maxDepth: 0,
    );
  }
  final normalized = _normalizeFileTree(source);
  final nodes = normalized.nodes, groups = normalized.groups;
  final folderPaths = <String>{'', ...groups.keys};
  for (final n in nodes.values) {
    if (n.isDirectory) folderPaths.add(treePath(n.relativePath));
    folderPaths.add(treePath(n.parentPath));
  }
  final audioCounts = <String, int>{}, subtitleCounts = <String, int>{};
  for (final n in nodes.values) {
    if (n.isDirectory) continue;
    final audio = _playableAudioNode(n), subtitle = n.isSubtitleFile;
    if (!audio && !subtitle) continue;
    var path = treePath(n.parentPath);
    while (true) {
      folderPaths.add(path);
      if (audio) audioCounts[path] = (audioCounts[path] ?? 0) + 1;
      if (subtitle) subtitleCounts[path] = (subtitleCounts[path] ?? 0) + 1;
      if (path.isEmpty) break;
      final slash = path.lastIndexOf('/');
      path = slash <= 0 ? '' : path.substring(0, slash);
    }
  }
  final folders = <String, FileTreeFolderInfo>{};
  for (final path in folderPaths) {
    final rows = groups[path] ?? const <FileNode>[];
    folders[path] = FileTreeFolderInfo(
      path: path,
      childFolders: rows.where((n) => n.isDirectory).length,
      childFiles: rows.where((n) => !n.isDirectory).length,
      audioTracks: audioCounts[path] ?? 0,
      subtitles: subtitleCounts[path] ?? 0,
    );
  }
  var maxDepth = 0;
  for (final n in nodes.values) {
    final parent = treePath(n.parentPath);
    final depth = parent.isEmpty ? 0 : parent.split('/').length;
    if (depth > maxDepth) maxDepth = depth;
  }
  return FileTreeSnapshot(
    rootChildren: groups[''] ?? const [],
    childrenByFolder: groups,
    folders: folders,
    maxDepth: maxDepth,
  );
}

/// Depth-first siblings-only ordering. Child rows can never escape their folder.
List<FileNode> orderedFileTree(List<FileNode> source, {Set<String>? expanded}) {
  final groups = _normalizeFileTree(source).groups;
  final result = <FileNode>[], seen = <String>{};
  void walk(String path) {
    for (final n in groups[path] ?? <FileNode>[]) {
      final key = treePath(n.relativePath);
      if (!seen.add(key)) continue;
      result.add(n);
      if (n.isDirectory && (expanded == null || expanded.contains(key))) {
        walk(key);
      }
    }
  }

  walk('');
  return result;
}
