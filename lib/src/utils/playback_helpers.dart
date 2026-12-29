import '../models/audio_track.dart';
import '../models/work.dart';
import '../services/file_tree_order.dart';

bool _isPlayableAudioNode(FileNode node) =>
    !node.isDirectory &&
    !node.isSubtitleFile &&
    !node.isImageFile &&
    !node.isVideoFile &&
    node.filePath != null;

AudioTrack _trackFromNode(Work work, FileNode node) => AudioTrack(
  id: 'node_${node.id}',
  title: node.displayName,
  artist: work.title,
  source: node.filePath!,
  artworkPath: work.coverPath,
  lyricPath: node.lyricPath,
  // 字幕路径也要带上：原来只填 lyricPath，扫描期关联到的
  // .vtt/.srt/.ass 字幕在播放页永远取不到（T-B06 的真实缺口）。
  subtitlePath: node.subtitlePath,
  rjCode: work.rjCode,
  workId: work.id,
  onlineWorkId: work.onlineWorkId,
  originalFileName: node.name,
  relativePath: node.relativePath,
);

/// 从作品文件节点构建播放音轨队列（PRD §5.6.0 信息展示层级）。
///
/// 音轨名（去扩展名）、作品名、封面、歌词路径全部取本地值；
/// 网络元数据不进入播放队列。
List<AudioTrack> tracksOf(Work work, List<FileNode> nodes) {
  return orderedFileTree(nodes)
      .where(_isPlayableAudioNode)
      .map((node) => _trackFromNode(work, node))
      .toList();
}

/// 仅返回指定目录的直接子音轨（不递归），按全局 DFS/自然顺序。
List<AudioTrack> tracksInDirectoryOf(
  Work work,
  List<FileNode> nodes,
  String directoryPath,
) {
  final directory = treePath(directoryPath);
  return orderedFileTree(nodes)
      .where(
        (node) =>
            _isPlayableAudioNode(node) &&
            treePath(node.parentPath) == directory,
      )
      .map((node) => _trackFromNode(work, node))
      .toList();
}

/// 返回指定目录下递归的全部音轨（含所有子孙目录），按全局 DFS/自然顺序。
List<AudioTrack> tracksUnderDirectoryOf(
  Work work,
  List<FileNode> nodes,
  String directoryPath,
) {
  final directory = treePath(directoryPath);
  if (directory.isEmpty) return tracksOf(work, nodes);
  final prefix = '$directory/';
  return orderedFileTree(nodes)
      .where(
        (node) =>
            _isPlayableAudioNode(node) &&
            treePath(node.relativePath).startsWith(prefix),
      )
      .map((node) => _trackFromNode(work, node))
      .toList();
}
