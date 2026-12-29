import '../models/work.dart';
import 'package:path/path.dart' as p;
import 'subtitle_matcher.dart';

/// Resolve newly discovered sidecars in the current detail snapshot. Stable
/// node IDs, user files and persisted library rows are never replaced.
List<FileNode> associateLocalCaptionNodes(List<FileNode> nodes) {
  final audio = nodes
      .where(
        (n) =>
            !n.isDirectory &&
            !n.isSubtitleFile &&
            !n.isImageFile &&
            !n.isVideoFile,
      )
      .toList();
  final captions = nodes.where((n) => n.isSubtitleFile).toList();
  final paths = audio.map((n) => n.relativePath).toList();
  final lyrics = captions
      .where(
        (n) =>
            n.name.toLowerCase().endsWith('.lrc') ||
            n.name.toLowerCase().endsWith('.lyric'),
      )
      .toList();
  final subtitles = captions.where((n) => !lyrics.contains(n)).toList();
  return nodes.map((n) {
    if (!audio.contains(n)) return n;
    String? find(List<FileNode> candidates) => matchSubtitlePath(
      n.relativePath,
      candidates,
      pathOf: (c) => c.relativePath,
      audioPaths: paths,
    )?.filePath;
    // Refresh historical one-audio/one-caption guesses rather than preserving
    // them forever. Manual user selection lives separately in the player.
    String? validStored(String? path) {
      if (path == null) return null;
      var captionPath = p.basename(path);
      if (n.filePath != null &&
          !p.isAbsolute(n.relativePath) &&
          !n.relativePath.split('/').contains('..')) {
        var root = n.filePath!;
        for (final _ in n.relativePath.split('/')) {
          root = p.dirname(root);
        }
        if (p.isWithin(root, path)) captionPath = p.relative(path, from: root);
      }
      return matchSubtitlePath(
        n.relativePath,
        [path],
        pathOf: (_) => captionPath,
        audioPaths: paths,
      );
    }

    final lyric = find(lyrics) ?? validStored(n.lyricPath),
        subtitle = find(subtitles) ?? validStored(n.subtitlePath);
    if (lyric == n.lyricPath && subtitle == n.subtitlePath) return n;
    return FileNode(
      id: n.id,
      workId: n.workId,
      isDirectory: false,
      name: n.name,
      relativePath: n.relativePath,
      parentPath: n.parentPath,
      filePath: n.filePath,
      durationSeconds: n.durationSeconds,
      lyricPath: lyric,
      subtitlePath: subtitle,
    );
  }).toList();
}
