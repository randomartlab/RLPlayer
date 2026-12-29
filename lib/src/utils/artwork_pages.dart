import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/work.dart';
import '../services/file_tree_order.dart';

/// 播放页画面舞台里的一页：本地图片文件，或一张网络封面。
class ArtworkPage {
  const ArtworkPage.file(String this.path, {this.isCover = false}) : url = null;

  const ArtworkPage.network(String this.url)
    : path = null,
      isCover = true;

  /// 无任何图源时的占位页，保证舞台至少有一页。
  const ArtworkPage.empty() : path = null, url = null, isCover = true;

  final String? path;
  final String? url;
  final bool isCover;

  /// 图片身份：用来区分同一路径被替换后的解码缓存键。
  String get identity => path ?? url ?? 'empty';
}

bool _existsOnDisk(String path) {
  try {
    return File(path).existsSync();
  } on FileSystemException {
    return false;
  }
}

/// 构建设定作品在播放页可切换的画面页：封面第一，其余为作品目录树内的图片。
///
/// 规则：
/// - 节点取 [orderedFileTree] 顺序（与文件树里看到的一致），只保留
///   `isImageFile`、非目录、有绝对路径且此刻仍在磁盘上的文件；
/// - 封面路径若命中某个节点，把该节点提到第一位；不在节点里（内嵌封面已
///   提取到应用目录）就前置为第一张；
/// - 没有封面路径时，用目录里的第一张图当封面；再没有就用网络封面；
/// - 一张都没有时返回空表，由调用方决定是否显示占位页。
List<ArtworkPage> buildArtworkPages({
  String? coverPath,
  String? coverUrl,
  required List<FileNode> nodes,
  bool Function(String path) fileExists = _existsOnDisk,
}) {
  final coverKey =
      (coverPath != null && coverPath.trim().isNotEmpty)
      ? p.normalize(coverPath.trim())
      : null;
  final images = <ArtworkPage>[];
  final seen = <String>{};
  if (coverKey != null) seen.add(coverKey);

  for (final node in orderedFileTree(nodes)) {
    final path = node.filePath;
    if (!node.isImageFile || node.isDirectory) continue;
    if (path == null || path.trim().isEmpty) continue;
    final key = p.normalize(path);
    if (!seen.add(key)) continue;
    if (!fileExists(path)) continue;
    images.add(ArtworkPage.file(path));
  }

  if (coverKey != null) {
    return [ArtworkPage.file(coverPath!.trim(), isCover: true), ...images];
  }
  if (coverUrl != null && coverUrl.trim().isNotEmpty) {
    return [ArtworkPage.network(coverUrl.trim()), ...images];
  }
  if (images.isEmpty) return const [];
  return [
    ArtworkPage.file(images.first.path!, isCover: true),
    ...images.skip(1),
  ];
}
