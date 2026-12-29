import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/app_log.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/widgets/diagnostic_error_panel.dart';
import 'package:kiko_local/src/widgets/work_file_row.dart';
import 'package:kiko_local/src/widgets/file_tree_view.dart';
import 'package:kiko_local/src/models/work.dart';

void main() {
  test(
    'diagnostics retain the last frame beyond the old 500-char cut, redact secrets and persist',
    () async {
      final root = await Directory.systemTemp.createTemp('rl-diagnostics-');
      final file = File('${root.path}/errors.txt');
      final log = AppLog.instance;
      log.clear();
      await log.enableIncidentHistory(file);
      log.context('Detail', 'work=RJ123456 font=2.0');
      log.capture(
        'Flutter',
        StateError('build failed token=not-for-export password=also-secret'),
        StackTrace.fromString(
          List.generate(180, (i) => '#$i layout_frame_$i').join('\n'),
        ),
      );
      final exported = log.exportDiagnostics();
      expect(exported, contains('layout_frame_179'));
      expect(exported, contains('work=RJ123456'));
      expect(exported, isNot(contains('not-for-export')));
      expect(exported, isNot(contains('also-secret')));
      expect(
        AppLog.redact('{"token":"private-json-token"}'),
        isNot(contains('private-json-token')),
      );
      for (var i = 0; i < 30 && !await file.exists(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await file.readAsString(), contains('layout_frame_179'));
      expect(
        AppLog.redact(
          'Authorization: Bearer private.jwt token=abc&password=xyz',
        ),
        isNot(contains('private.jwt')),
      );
      log.clear();
      await log.flush();
      await root.delete(recursive: true);
    },
  );
  testWidgets(
    'release error substitute stays bounded in a scrolling layout at 200% font',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: const Scaffold(
              body: SingleChildScrollView(child: DiagnosticErrorPanel()),
            ),
          ),
        ),
      );
      expect(
        tester.getSize(find.byType(DiagnosticErrorPanel)).height,
        lessThanOrEqualTo(132),
      );
      expect(tester.takeException(), isNull);
    },
  );
  for (final dark in [false, true]) {
    testWidgets(
      'file types stay neutral, names wrap, and only current audio is selected $dark',
      (tester) async {
        tester.view.physicalSize = const Size(360, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var tapped = '', held = false;
        final nodes = [
          FileNode(
            id: 1,
            workId: 1,
            isDirectory: false,
            name: '01.wav',
            relativePath: '01.wav',
            parentPath: '',
            filePath: '/music/01.wav',
          ),
          FileNode(
            id: 2,
            workId: 1,
            isDirectory: false,
            name: '01.wav.lrc',
            relativePath: '01.wav.lrc',
            parentPath: '',
            filePath: '/music/01.wav.lrc',
            isSubtitleFile: true,
          ),
          FileNode(
            id: 3,
            workId: 1,
            isDirectory: false,
            name: '说明图片.png',
            relativePath: '说明图片.png',
            parentPath: '',
            filePath: '/music/说明图片.png',
            isImageFile: true,
          ),
        ];
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? AppTheme.darkTheme(null) : AppTheme.lightTheme(null),
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: FileTreeView(
                    nodes: nodes,
                    currentFilePath: '/music/01.wav',
                    playing: true,
                    onTrackTap: (n) => tapped = n.name,
                    onTrackLongPress: (_) => held = true,
                  ),
                ),
              ),
            ),
          ),
        );
        final rows = tester
            .widgetList<WorkFileRow>(find.byType(WorkFileRow))
            .toList();
        expect(rows.map((r) => r.current), [true, false, false]);
        expect(rows.map((r) => r.kind), [
          WorkFileKind.audio,
          WorkFileKind.lyric,
          WorkFileKind.image,
        ]);
        expect(find.text('01.wav.lrc'), findsOneWidget);
        await tester.tap(find.text('01.wav.lrc'));
        expect(tapped, '01.wav.lrc');
        await tester.longPress(find.text('01'));
        expect(held, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
