import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/widgets/file_tree_view.dart';
import 'package:kiko_local/src/widgets/work_file_row.dart';

String _nameOfLength(int length, String stem, [String ext = '.mp3']) =>
    '$stem${'x' * (length - stem.length - ext.length)}$ext';

class _DeepFixture {
  _DeepFixture({
    required this.nodes,
    required this.collectionPath,
    required this.chain,
    required this.deepFile,
    required this.deepDisplayName,
  });

  final List<FileNode> nodes;
  final String collectionPath;
  final List<String> chain;
  final FileNode deepFile;
  final String deepDisplayName;

  List<String> get chainNames =>
      chain.map((path) => path.split('/').last).toList();
}

_DeepFixture _buildDeepFixture() {
  var nextId = 1;
  final nodes = <FileNode>[];

  String parentOf(String path) =>
      path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : '';

  FileNode addDir(String path) {
    final node = FileNode(
      id: nextId++,
      workId: 1,
      isDirectory: true,
      name: path.split('/').last,
      relativePath: path,
      parentPath: parentOf(path),
    );
    nodes.add(node);
    return node;
  }

  FileNode addAudio(String path, int duration) {
    final node = FileNode(
      id: nextId++,
      workId: 1,
      isDirectory: false,
      name: path.split('/').last,
      relativePath: path,
      parentPath: parentOf(path),
      filePath: '/audio/$path',
      durationSeconds: duration,
    );
    nodes.add(node);
    return node;
  }

  FileNode addImage(String path) {
    final node = FileNode(
      id: nextId++,
      workId: 1,
      isDirectory: false,
      name: path.split('/').last,
      relativePath: path,
      parentPath: parentOf(path),
      filePath: '/image/$path',
      isImageFile: true,
    );
    nodes.add(node);
    return node;
  }

  // 根：1 个音轨（名称长度 13）+ 1 个含 30 个子孙音轨的目录。
  addAudio(_nameOfLength(13, 'root'), 90);
  final collection = addDir('collection');
  final collectionPath = collection.relativePath;

  // 11 层嵌套链：collection -> p02 -> ... -> p11。
  final chain = <String>[collectionPath];
  var current = collectionPath;
  for (var level = 2; level <= 11; level++) {
    final segment = 'p${level.toString().padLeft(2, '0')}';
    current = '$current/$segment';
    addDir(current);
    chain.add(current);
  }

  // 空目录（用于逐层空态回归）。
  addDir('$collectionPath/empty_dir');

  // 目录名长度 24 的直接音轨。
  addAudio('$collectionPath/${_nameOfLength(24, 'direct')}', 40);

  // 分支 1：alpha（名称长度 13）→ nested（名称长度 18）。
  final alpha = '$collectionPath/branch_alpha1';
  addDir(alpha);
  for (var i = 1; i <= 3; i++) {
    addAudio('$alpha/alpha_$i.mp3', 10 + i);
  }
  final nested = '$alpha/nested_dir_18chars';
  addDir(nested);
  for (var i = 1; i <= 2; i++) {
    addAudio('$nested/nested_$i.mp3', 20 + i);
  }
  for (var i = 1; i <= 3; i++) {
    addImage('$alpha/alpha_pic_$i.png');
  }

  // 分支 2：p02/beta（名称长度 18）。
  final beta = '${chain[1]}/branch_beta_18char';
  addDir(beta);
  for (var i = 1; i <= 4; i++) {
    addAudio('$beta/beta_$i.mp3', 30 + i);
  }
  for (var i = 1; i <= 4; i++) {
    addImage('$beta/beta_pic_$i.png');
  }

  // 分支 3：p03/gamma（名称长度 24）。
  final gamma = '${chain[2]}/branch_gamma_24character';
  addDir(gamma);
  for (var i = 1; i <= 5; i++) {
    addAudio('$gamma/gamma_$i.mp3', 40 + i);
  }
  for (var i = 1; i <= 4; i++) {
    addImage('$gamma/gamma_pic_$i.png');
  }

  // p04..p10 各 1 首。
  for (var level = 4; level <= 10; level++) {
    final dir = chain[level - 1];
    addAudio('$dir/track_p${level.toString().padLeft(2, '0')}.mp3', 50);
  }

  // p11 共 8 首，其中 1 首名称长度 24 且深度为 11。
  final p11 = chain.last;
  final deepName = _nameOfLength(24, 'deep');
  final deepFile = addAudio('$p11/$deepName', 60);
  for (var i = 1; i <= 7; i++) {
    addAudio('$p11/p11_track_$i.mp3', 60 + i);
  }

  return _DeepFixture(
    nodes: nodes,
    collectionPath: collectionPath,
    chain: chain,
    deepFile: deepFile,
    deepDisplayName: deepFile.displayName,
  );
}

String _selectedMode(WidgetTester tester) {
  final finder = find.byWidgetPredicate(
    (widget) => widget.runtimeType.toString().startsWith('SegmentedButton'),
  );
  expect(finder, findsOneWidget);
  final selected = (tester.widget(finder) as dynamic).selected as Set;
  expect(selected.length, 1);
  return selected.single.toString();
}

void main() {
  testWidgets(
    'deep works default to browse mode with directory counts, breadcrumbs, empty state and folder play',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = _buildDeepFixture();
      FileNode? tapped, folderPlayed;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FileTreeView(
                nodes: fixture.nodes,
                onTrackTap: (node) => tapped = node,
                onTrackLongPress: (_) {},
                onFolderPlay: (node) => folderPlayed = node,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(_selectedMode(tester), contains('browse'));
      expect(find.text('根目录'), findsOneWidget);
      expect(find.text('collection'), findsOneWidget);
      expect(find.text('30 轨'), findsOneWidget);
      expect(find.text('rootxxxxx'), findsOneWidget);
      expect(find.text(fixture.deepDisplayName), findsNothing);
      expect(find.text('branch_alpha1'), findsNothing);
      expect(find.byTooltip('上一层'), findsNothing);

      // 目录播放按钮只触发 onFolderPlay，不进入目录。
      await tester.tap(find.byTooltip('播放此目录'));
      await tester.pump();
      expect(folderPlayed?.relativePath, fixture.collectionPath);
      expect(find.text('branch_alpha1'), findsNothing);
      expect(find.text('根目录'), findsOneWidget);

      // 点击目录进入逐层浏览。
      await tester.tap(find.text('collection'));
      await tester.pumpAndSettle();
      expect(find.text('collection'), findsOneWidget);
      expect(find.text('branch_alpha1'), findsOneWidget);
      expect(find.text('p02'), findsOneWidget);
      expect(find.text(fixture.deepDisplayName), findsNothing);
      expect(find.text('上一层'), findsOneWidget);
      expect(find.byTooltip('上一层'), findsOneWidget);

      // 空目录与上一层。
      await tester.tap(find.text('empty_dir'));
      await tester.pumpAndSettle();
      expect(find.text('此目录为空'), findsOneWidget);
      await tester.tap(find.byTooltip('上一层'));
      await tester.pumpAndSettle();
      expect(find.text('branch_alpha1'), findsOneWidget);
      expect(find.text('此目录为空'), findsNothing);

      // 逐层进入最深目录并点击深层音轨。
      for (final name in fixture.chainNames.skip(1)) {
        await tester.ensureVisible(find.text(name));
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(find.text(fixture.deepDisplayName));
      await tester.tap(find.text(fixture.deepDisplayName));
      await tester.pump();
      expect(tapped?.id, fixture.deepFile.id);

      // 面包屑根段可点击回到根。
      await tester.ensureVisible(find.text('根目录'));
      await tester.tap(find.text('根目录'));
      await tester.pumpAndSettle();
      expect(find.text('rootxxxxx'), findsOneWidget);
      expect(find.text('collection'), findsOneWidget);
      expect(find.text(fixture.deepDisplayName), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shallow works default to tree mode with expand/collapse, folder play and mode switch',
    (tester) async {
      const nodes = [
        FileNode(
          id: 1,
          workId: 1,
          isDirectory: true,
          name: 'A',
          relativePath: 'A',
          parentPath: '',
        ),
        FileNode(
          id: 2,
          workId: 1,
          isDirectory: false,
          name: '01.mp3',
          relativePath: 'A/01.mp3',
          parentPath: 'A',
          filePath: '/audio/A/01.mp3',
        ),
        FileNode(
          id: 3,
          workId: 1,
          isDirectory: true,
          name: 'B',
          relativePath: 'B',
          parentPath: '',
        ),
        FileNode(
          id: 4,
          workId: 1,
          isDirectory: false,
          name: 'sub.lrc',
          relativePath: 'B/sub.lrc',
          parentPath: 'B',
          filePath: '/audio/B/sub.lrc',
          isSubtitleFile: true,
        ),
      ];
      FileNode? folderPlayed;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FileTreeView(
                nodes: nodes,
                onTrackTap: (_) {},
                onFolderPlay: (node) => folderPlayed = node,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(_selectedMode(tester), contains('tree'));
      // 主文件夹 A 自动展开；B 收起。
      expect(find.text('01'), findsOneWidget);
      expect(find.text('sub.lrc'), findsNothing);
      expect(find.text('展开全部'), findsOneWidget);
      expect(find.text('收起全部'), findsOneWidget);

      // 点击 B 展开，再点击收起。
      await tester.tap(find.text('B'));
      await tester.pumpAndSettle();
      expect(find.text('sub.lrc'), findsOneWidget);
      await tester.tap(find.text('B'));
      await tester.pumpAndSettle();
      expect(find.text('sub.lrc'), findsNothing);

      // 只有 A 有音频可播放；点播放按钮不折叠 A。
      await tester.tap(find.byTooltip('播放此目录'));
      await tester.pump();
      expect(folderPlayed?.relativePath, 'A');
      expect(find.text('01'), findsOneWidget);

      // 收起全部 / 展开全部。
      await tester.tap(find.text('收起全部'));
      await tester.pumpAndSettle();
      expect(find.text('01'), findsNothing);
      await tester.tap(find.text('展开全部'));
      await tester.pumpAndSettle();
      expect(find.text('01'), findsOneWidget);

      // 切到逐层：根层只列目录，不显示 A/01；切回树形保留展开状态。
      await tester.tap(find.text('逐层'));
      await tester.pumpAndSettle();
      expect(_selectedMode(tester), contains('browse'));
      expect(find.text('01'), findsNothing);
      expect(find.text('展开全部'), findsNothing);
      expect(find.text('B'), findsOneWidget);
      await tester.tap(find.text('树形'));
      await tester.pumpAndSettle();
      expect(_selectedMode(tester), contains('tree'));
      expect(find.text('01'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'deep tree marks depth > 6 rows when expanded and survives 2x font width',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = _buildDeepFixture();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FileTreeView(nodes: fixture.nodes, onTrackTap: (_) {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('树形'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('展开全部'));
      await tester.pumpAndSettle();
      expect(find.textContaining('L12'), findsWidgets);
      expect(find.text('L10'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'deep tree and browse layouts have no overflow at 360x700 with 200% font',
    (tester) async {
      tester.view.physicalSize = const Size(360, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = _buildDeepFixture();
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 700),
              textScaler: TextScaler.linear(2),
            ),
            child: Scaffold(
              body: SingleChildScrollView(
                child: FileTreeView(
                  nodes: fixture.nodes,
                  onTrackTap: (_) {},
                  onFolderPlay: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('树形'));
      await tester.tap(find.text('树形'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('展开全部'));
      await tester.tap(find.text('展开全部'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('逐层'));
      await tester.tap(find.text('逐层'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('006 tree: 48dp play hit box edge taps play without entering; '
      'row semantics exposes expanded state and named play action', (
    tester,
  ) async {
    const nodes = [
      FileNode(
        id: 1,
        workId: 1,
        isDirectory: true,
        name: 'A',
        relativePath: 'A',
        parentPath: '',
      ),
      FileNode(
        id: 2,
        workId: 1,
        isDirectory: false,
        name: '01.mp3',
        relativePath: 'A/01.mp3',
        parentPath: 'A',
        filePath: '/audio/A/01.mp3',
      ),
      FileNode(
        id: 3,
        workId: 1,
        isDirectory: true,
        name: 'Empty',
        relativePath: 'Empty',
        parentPath: '',
      ),
    ];
    FileNode? folderPlayed;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: FileTreeView(
              nodes: nodes,
              onTrackTap: (_) {},
              onFolderPlay: (node) => folderPlayed = node,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 无音轨目录没有播放按钮；有音轨目录才有。
    final playFinder = find.byTooltip('播放此目录');
    expect(playFinder, findsOneWidget);

    // 实测热区 ≥ 48×48。
    final box = tester.getRect(playFinder);
    expect(box.width, greaterThanOrEqualTo(48));
    expect(box.height, greaterThanOrEqualTo(48));

    // 边缘点击（左上角内侧 1dp）仍触发播放，且不进入目录。
    await tester.tapAt(box.topLeft + const Offset(1, 1));
    await tester.pump();
    expect(folderPlayed?.relativePath, 'A');
    expect(find.text('01'), findsOneWidget, reason: '点播放不得折叠/进入目录');
    folderPlayed = null;

    // 行语义：开合操作 + 展开状态提示（widget 配置级断言）；
    // 播放语义带目录名，与目录行互为兄弟节点。
    Semantics rowSemanticsOf(String name) => tester
        .widgetList<Semantics>(
          find.ancestor(of: find.text(name), matching: find.byType(Semantics)),
        )
        .firstWhere((s) => (s.properties.hint ?? '').isNotEmpty);
    expect(rowSemanticsOf('Empty').properties.hint, contains('已收起'));
    final playSemantics = tester.widget<Semantics>(
      find
          .ancestor(
            of: find.byTooltip('播放此目录'),
            matching: find.byType(Semantics),
          )
          .first,
    );
    expect(playSemantics.properties.label, contains('播放此目录'));
    expect(playSemantics.properties.label, contains('A'), reason: '播放语义带目录名');

    // 展开后行语义翻转为已展开（Empty 初始收起；经语义激活证明
    // 键盘/读屏路径同样翻转状态）。
    // ignore: deprecated_member_use
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      tester.getSemantics(find.text('Empty')).id,
      SemanticsAction.tap,
    );
    await tester.pumpAndSettle();
    expect(rowSemanticsOf('Empty').properties.hint, contains('已展开'));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '006 tree: single pointer toggle animates 160ms; keyboard, reduced '
    'motion, bulk and rapid toggles render instantly',
    (tester) async {
      const nodes = [
        FileNode(
          id: 1,
          workId: 1,
          isDirectory: true,
          name: 'A',
          relativePath: 'A',
          parentPath: '',
        ),
        FileNode(
          id: 2,
          workId: 1,
          isDirectory: false,
          name: '01.mp3',
          relativePath: 'A/01.mp3',
          parentPath: 'A',
          filePath: '/audio/A/01.mp3',
        ),
        FileNode(
          id: 3,
          workId: 1,
          isDirectory: true,
          name: 'B',
          relativePath: 'B',
          parentPath: '',
        ),
        FileNode(
          id: 4,
          workId: 1,
          isDirectory: false,
          name: '02.mp3',
          relativePath: 'B/02.mp3',
          parentPath: 'B',
          filePath: '/audio/B/02.mp3',
        ),
      ];
      Widget host({bool disableAnimations = false, bool rtl = false}) =>
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: Scaffold(
                body: Directionality(
                  textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
                  child: SingleChildScrollView(
                    child: FileTreeView(
                      // 每次注入全新 State，避免上一段用例的展开集合残留。
                      key: UniqueKey(),
                      nodes: nodes,
                      onTrackTap: (_) {},
                      onFolderPlay: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          );

      AnimatedRotation arrowOf(WidgetTester t, String dir) =>
          t.widget<AnimatedRotation>(find.byKey(ValueKey('arrow-$dir')));

      // 1) 指针点击 A：160ms 过渡进行中，settle 后到位。
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      await tester.tap(find.text('B'));
      await tester.pump(const Duration(milliseconds: 60));
      expect(arrowOf(tester, 'B').duration, const Duration(milliseconds: 160));
      expect(arrowOf(tester, 'B').turns, 0.25);

      // 渲染图标基准：两态都是 chevron_right，方向完全由旋转产生
      //（不再是 expand_more 基准 + 旋转导致的视觉反向）。
      final arrowIcon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const ValueKey('arrow-B')),
          matching: find.byIcon(Icons.chevron_right),
        ),
      );
      expect(arrowIcon.size, 20);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('arrow-B')),
          matching: find.byIcon(Icons.expand_more),
        ),
        findsNothing,
      );

      // 2) 快速开合相邻目录：无串行动画，最终状态各自正确
      // （A 初始已自动展开 → 此tap收起；B 刚展开 → 保持）。
      await tester.tap(find.text('A'));
      await tester.pump(const Duration(milliseconds: 30));
      expect(arrowOf(tester, 'A').duration, const Duration(milliseconds: 160));
      await tester.pumpAndSettle();
      expect(find.text('01'), findsNothing, reason: 'A 已收起');
      expect(find.text('02'), findsOneWidget, reason: 'B 保持展开');

      // 3) 键盘/语义触发：零时长，下一帧直接到位。
      final semanticsHandle = tester.ensureSemantics();
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      // ignore: deprecated_member_use
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        tester.getSemantics(find.text('B')).id,
        SemanticsAction.tap,
      );
      await tester.pump();
      expect(find.text('02'), findsOneWidget);
      expect(arrowOf(tester, 'B').duration, Duration.zero);

      // 4) 减少动态：指针触发也零时长。
      await tester.pumpWidget(host(disableAnimations: true));
      await tester.pumpAndSettle();
      await tester.tap(find.text('B'));
      await tester.pump();
      expect(find.text('02'), findsOneWidget);
      expect(arrowOf(tester, 'B').duration, Duration.zero);

      // 4b) RTL：展开旋转反向（右→下 变 左→下，turns -0.25）。
      await tester.pumpWidget(host(rtl: true));
      await tester.pumpAndSettle();
      await tester.tap(find.text('B'));
      await tester.pumpAndSettle();
      expect(arrowOf(tester, 'B').turns, -0.25);
      expect(arrowOf(tester, 'B').duration, const Duration(milliseconds: 160));

      // 5) 批量展开全部：无动画（duration 零）。
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      await tester.tap(find.text('展开全部'));
      await tester.pump();
      expect(find.text('01'), findsOneWidget);
      expect(find.text('02'), findsOneWidget);
      expect(arrowOf(tester, 'B').duration, Duration.zero);
      expect(tester.takeException(), isNull);
      semanticsHandle.dispose();
    },
  );

  testWidgets('dense WorkFileRow single metadata line stays within 56dp', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: WorkFileRow(
              dense: true,
              name: 'short track',
              kind: WorkFileKind.audio,
              metadata: const ['0:01'],
              onTap: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      tester.getSize(find.byType(WorkFileRow)).height,
      lessThanOrEqualTo(56),
    );
    expect(tester.takeException(), isNull);
  });
}
