import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/scan_rules.dart';

/// 主文件夹自动识别（T-F09）的规则回归。
class _Node {
  _Node(this.parent, {this.dir = false, this.audio = false, this.sub = false});

  final String parent;
  final bool dir;
  final bool audio;
  final bool sub;
}

void main() {
  String? mainOf(List<_Node> nodes) => identifyMainFolderFrom(
        nodes,
        isDirectory: (n) => n.dir,
        isAudio: (n) => n.audio,
        isSubtitle: (n) => n.sub,
        parentPath: (n) => n.parent,
      );

  group('identifyMainFolderFrom', () {
    test('音轨集中在子目录时选中它', () {
      final nodes = [
        _Node('', audio: false), // 根层的封面（既非音频也非字幕）
        _Node('AudioWorks', dir: true), // 目录行本身不计入音轨
        _Node('AudioWorks', audio: true),
        _Node('AudioWorks', audio: true),
        _Node('AudioWorks', audio: true),
        _Node('TextEnv', audio: false),
      ];
      expect(mainOf(nodes), 'AudioWorks');
    });

    test('音轨就在根层 → 不展开任何东西', () {
      final nodes = [_Node('', audio: true), _Node('', audio: true)];
      expect(mainOf(nodes), isNull);
    });

    test('音轨数并列时，字幕多的目录优先', () {
      final nodes = [
        _Node('MP3', audio: true),
        _Node('MP3', audio: true),
        _Node('FLAC', audio: true),
        _Node('FLAC', audio: true),
        _Node('FLAC', sub: true), // 带字幕 → FLAC 胜
      ];
      expect(mainOf(nodes), 'FLAC');
    });

    test('完全并列时取路径顺序靠前者（结果稳定，不随机）', () {
      final nodes = [
        _Node('A', audio: true),
        _Node('B', audio: true),
      ];
      expect(mainOf(nodes), 'A');
      // 顺序反过来则另一个胜 —— 证明规则是"稳定取首个"而非硬编码名字。
      expect(mainOf(nodes.reversed.toList()), 'B');
    });

    test('没有音轨（纯图片/字幕）→ null', () {
      expect(mainOf([_Node('pics'), _Node('subs', sub: true)]), isNull);
    });

    test('历史数据的 "." 父路径等价于根', () {
      expect(normalizeParentPath('.'), '');
      expect(normalizeParentPath(''), '');
      expect(normalizeParentPath('a/b'), 'a/b');
      // 根层（写作 '.'）与子目录音轨数并列 → 选根层 → 返回 null：
      // 根层文件本来就可见，没有需要展开的层，不该多点开一个目录。
      expect(mainOf([_Node('.', audio: true), _Node('deep', audio: true)]),
          isNull);
      // 子目录音轨更多时才展开它。
      expect(
          mainOf([
            _Node('.', audio: true),
            _Node('deep', audio: true),
            _Node('deep', audio: true),
          ]),
          'deep');
    });
  });

  group('expandChainOf', () {
    test('三层嵌套逐层给出前缀', () {
      expect(expandChainOf('AudioWorks/MP3/FLAC'),
          ['AudioWorks', 'AudioWorks/MP3', 'AudioWorks/MP3/FLAC']);
    });

    test('单层与空路径', () {
      expect(expandChainOf('MP3'), ['MP3']);
      expect(expandChainOf(''), isEmpty);
    });
  });
}
