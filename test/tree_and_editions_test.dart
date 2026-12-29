import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/services/file_tree_order.dart';
import 'package:kiko_local/src/widgets/file_tree_view.dart';

FileNode n(int id, String path, {bool folder = false, bool sub = false}) =>
    FileNode(
      id: id,
      workId: 1,
      isDirectory: folder,
      name: path.split('/').last,
      relativePath: path,
      parentPath: path.contains('/')
          ? path.substring(0, path.lastIndexOf('/'))
          : '',
      isSubtitleFile: sub,
      filePath: folder ? null : '/audio/$path',
    );
void main() {
  test(
    'expanded children remain below their own parent in natural sibling order',
    () {
      final nodes = [
        n(1, 'A', folder: true),
        n(2, 'B', folder: true),
        n(3, 'A/10.mp3'),
        n(4, 'B/01.mp3'),
        n(5, 'A/2.mp3'),
        n(6, 'Subs/中文/a.lrc', sub: true),
      ];
      final rows = orderedFileTree(
        nodes,
        expanded: {'A', 'B', 'Subs', 'Subs/中文'},
      );
      expect(rows.map((r) => r.relativePath), [
        'A',
        'A/2.mp3',
        'A/10.mp3',
        'B',
        'B/01.mp3',
        'Subs',
        'Subs/中文',
        'Subs/中文/a.lrc',
      ]);
      expect(
        orderedFileTree(nodes, expanded: {'B'}).map((r) => r.relativePath),
        ['A', 'B', 'B/01.mp3', 'Subs'],
      );
    },
  );
  test(
    'edition IDs use explicitly linked local server records and both directions exist',
    () {
      final original = OnlineWork.fromJson({
        'id': 1,
        'source_id': 'RJ000001',
        'title': 'original',
        'has_subtitle': false,
        'other_language_editions_in_db': [
          {
            'id': 99,
            'source_id': 'RJ000002',
            'lang': '繁體中文',
            'is_original': false,
          },
        ],
        'language_editions': [
          {'workno': 'RJ000002', 'lang': 'CHI_HANT'},
        ],
      });
      expect(original.editions.single.serverId, 99);
      expect(original.editions.single.code, 'RJ2');
      final translated = OnlineWork.fromJson({
        'id': 99,
        'source_id': 'RJ000002',
        'title': '【繁体中文版】fixture',
        'has_subtitle': true,
        'original_workno': 'RJ000001',
        'translation_info': {'lang': 'CHI_HANT'},
        'other_language_editions_in_db': [
          {
            'id': 1,
            'source_id': 'RJ000001',
            'is_original': true,
            'lang': 'JPN',
          },
        ],
      });
      expect(translated.editions.single.original, isTrue);
      expect(translated.editions.single.serverId, 1);
      expect(translated.siteCaptionLabel, '站点·繁中字幕');
      expect(original.siteCaptionLabel, isNull);
    },
  );
  testWidgets(
    'folder close/open keeps translated child directly below same folder',
    (tester) async {
      final nodes = [
        n(1, 'A', folder: true),
        n(2, 'B', folder: true),
        n(3, 'A/01.mp3'),
        n(4, 'B/02.mp3'),
      ];
      Future<void> mount() => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FileTreeView(
                nodes: List.of(nodes),
                displayName: (s) => '译文 $s',
                onTrackTap: (_) {},
                onTrackLongPress: (_) {},
              ),
            ),
          ),
        ),
      );
      await mount();
      await tester.pumpAndSettle();
      await tester.tap(find.text('展开全部'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('译文 01')).dy,
        lessThan(tester.getTopLeft(find.text('译文 B')).dy),
      );
      await mount();
      await tester.pumpAndSettle();
      expect(find.text('译文 02'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
