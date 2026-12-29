import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/utils/artwork_pages.dart';

FileNode _node(
  int id,
  String name, {
  bool directory = false,
  bool image = false,
  String? path,
}) => FileNode(
  id: id,
  workId: 1,
  isDirectory: directory,
  name: name,
  relativePath: name,
  parentPath: '',
  filePath: path,
  isImageFile: image,
);

void main() {
  bool allExist(String path) => true;

  final nodes = [
    _node(1, '01_cover.jpg', image: true, path: '/w/a/01_cover.jpg'),
    _node(2, '02.jpg', image: true, path: '/w/a/02.jpg'),
    _node(3, '03.png', image: true, path: '/w/a/03.png'),
    _node(4, 'track.mp3', path: '/w/a/track.mp3'),
    _node(5, 'sub', directory: true, path: '/w/a/sub'),
  ];

  test('封面命中某个节点时提到第一位，其余按文件树自然序，不重复', () {
    final pages = buildArtworkPages(
      coverPath: '/w/a/03.png',
      nodes: nodes,
      fileExists: allExist,
    );
    expect(pages.map((p) => p.path).toList(), [
      '/w/a/03.png',
      '/w/a/01_cover.jpg',
      '/w/a/02.jpg',
    ]);
    expect(pages.first.isCover, isTrue);
    expect(pages.skip(1).every((p) => !p.isCover), isTrue);
  });

  test('封面不在节点里（内嵌封面已提取）时前置为第一张', () {
    final pages = buildArtworkPages(
      coverPath: '/app/covers/embedded.jpg',
      nodes: nodes,
      fileExists: allExist,
    );
    expect(pages.map((p) => p.path).toList(), [
      '/app/covers/embedded.jpg',
      '/w/a/01_cover.jpg',
      '/w/a/02.jpg',
      '/w/a/03.png',
    ]);
  });

  test('没有封面路径时，目录内第一张图当封面', () {
    final pages = buildArtworkPages(nodes: nodes, fileExists: allExist);
    expect(pages.first.path, '/w/a/01_cover.jpg');
    expect(pages.first.isCover, isTrue);
    expect(pages.length, 3);
  });

  test('没有本地封面但有网络封面时，网络封面在前、本地插画在后', () {
    final pages = buildArtworkPages(
      coverUrl: 'https://example.invalid/cover.jpg',
      nodes: nodes,
      fileExists: allExist,
    );
    expect(pages.first.url, 'https://example.invalid/cover.jpg');
    expect(pages.first.path, isNull);
    expect(pages.skip(1).map((p) => p.path).toList(), [
      '/w/a/01_cover.jpg',
      '/w/a/02.jpg',
      '/w/a/03.png',
    ]);
  });

  test('磁盘上不存在的图片与重复路径被过滤', () {
    final pages = buildArtworkPages(
      coverPath: '/app/covers/embedded.jpg',
      nodes: [
        ...nodes,
        _node(6, '02 copy.jpg', image: true, path: '/w/a/02.jpg'),
        _node(7, 'gone.jpg', image: true, path: '/w/a/gone.jpg'),
      ],
      fileExists: (path) => path != '/w/a/gone.jpg',
    );
    expect(pages.map((p) => p.path).toList(), [
      '/app/covers/embedded.jpg',
      '/w/a/01_cover.jpg',
      '/w/a/02.jpg',
      '/w/a/03.png',
    ]);
  });

  test('空节点且无任何封面时返回空表', () {
    expect(buildArtworkPages(nodes: const [], fileExists: allExist), isEmpty);
  });

  test('filePath 为空的图片节点被忽略', () {
    final pages = buildArtworkPages(
      nodes: [
        _node(1, 'no_path.jpg', image: true),
        _node(2, 'ok.jpg', image: true, path: '/w/ok.jpg'),
      ],
      fileExists: allExist,
    );
    expect(pages.map((p) => p.path).toList(), ['/w/ok.jpg']);
  });
}
