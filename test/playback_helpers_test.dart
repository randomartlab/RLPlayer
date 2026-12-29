import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/utils/playback_helpers.dart';
import 'package:kiko_local/src/services/file_tree_order.dart';

FileNode _audio(int id, String path) {
  final dir = path.contains('/')
      ? path.substring(0, path.lastIndexOf('/'))
      : '';
  return FileNode(
    id: id,
    workId: 1,
    isDirectory: false,
    name: path.split('/').last,
    relativePath: path,
    parentPath: dir,
    filePath: '/music/$path',
  );
}

void main() {
  final work = Work(
    id: 1,
    title: 'Queue fixture',
    rootPath: '/music',
    trackCount: 6,
    addedAt: DateTime(2024),
  );
  final nodes = [
    _audio(1, 'root.mp3'),
    _audio(2, 'A/01.mp3'),
    _audio(3, 'A/02.mp3'),
    _audio(4, 'A/Sub/01.mp3'),
    _audio(5, 'A/Sub/10.mp3'),
    _audio(6, 'B/01.mp3'),
  ];

  test('tracksInDirectoryOf only queues direct audio in natural order', () {
    final tracks = tracksInDirectoryOf(work, nodes, 'A');
    expect(tracks.map((t) => t.relativePath), ['A/01.mp3', 'A/02.mp3']);
    expect(tracks.map((t) => t.id), ['node_2', 'node_3']);
    expect(tracks.map((t) => t.title), ['01', '02']);
    expect(tracks.every((t) => t.artist == work.title), isTrue);
    expect(tracks.map((t) => t.source), ['/music/A/01.mp3', '/music/A/02.mp3']);
  });

  test('root directory and unknown directory scopes are strict', () {
    expect(tracksInDirectoryOf(work, nodes, '').map((t) => t.relativePath), [
      'root.mp3',
    ]);
    expect(tracksInDirectoryOf(work, nodes, 'A/Sub').map((t) => t.id), [
      'node_4',
      'node_5',
    ]);
    expect(tracksInDirectoryOf(work, nodes, 'missing'), isEmpty);
  });

  test('tracksUnderDirectoryOf returns recursive DFS order', () {
    final tracks = tracksUnderDirectoryOf(work, nodes, 'A');
    expect(tracks.map((t) => t.relativePath), [
      'A/Sub/01.mp3',
      'A/Sub/10.mp3',
      'A/01.mp3',
      'A/02.mp3',
    ]);
    expect(tracks.map((t) => t.id), ['node_4', 'node_5', 'node_2', 'node_3']);
    expect(tracksUnderDirectoryOf(work, nodes, 'missing'), isEmpty);
  });

  test('root recursive queue matches tracksOf exactly', () {
    final all = tracksOf(work, nodes);
    final root = tracksUnderDirectoryOf(work, nodes, '');
    expect(root.length, all.length);
    expect(root.map((t) => t.id), all.map((t) => t.id));
    expect(root.map((t) => t.relativePath), all.map((t) => t.relativePath));
  });

  test(
    'analyzeFileTree aggregates directories and depth from normalized paths',
    () {
      final snapshot = analyzeFileTree([
        ...nodes,
        const FileNode(
          id: 7,
          workId: 1,
          isDirectory: false,
          name: 'A/01.lrc',
          relativePath: 'A/01.lrc',
          parentPath: 'A',
          filePath: '/music/A/01.lrc',
          isSubtitleFile: true,
        ),
        // Missing parent folders are reconstructed as virtual directories.
        _audio(8, 'Deep/Level/Leaf/track.mp3'),
      ]);
      expect(snapshot.maxDepth, 3);
      expect(snapshot.childrenOf('').map((n) => n.relativePath), [
        'A',
        'B',
        'Deep',
        'root.mp3',
      ]);
      expect(snapshot.folderOf('A').childFolders, 1);
      expect(snapshot.folderOf('A').childFiles, 3);
      expect(snapshot.folderOf('A').audioTracks, 4);
      expect(snapshot.folderOf('A').subtitles, 1);
      expect(snapshot.folderOf('A/Sub').audioTracks, 2);
      expect(snapshot.folderOf('Deep/Level/Leaf').audioTracks, 1);
      expect(snapshot.folderOf('').audioTracks, 7);
      expect(snapshot.folderOf('').subtitles, 1);
      expect(snapshot.folderOf('missing').directChildren, 0);
      expect(analyzeFileTree(const []).maxDepth, 0);
      expect(analyzeFileTree(const []).folders, isEmpty);
      expect(treePath(r'A\B\./C'), 'A/B/C');
    },
  );
}
