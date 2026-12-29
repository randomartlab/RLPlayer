import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/subtitle_importer.dart';
import 'package:kiko_local/src/services/subtitle_reindexer.dart';

void main() {
  final archive = Platform.environment['RLPLAYER_SCALE_ZIP'];
  test(
    'production importer/reindexer: 5000 works, 100000 subtitles',
    () async {
      sqfliteFfiInit();
      final root = await Directory.systemTemp.createTemp(
        'rlplayer-scale-library-',
      );
      final dbDir = await Directory.systemTemp.createTemp('rlplayer-scale-db-');
      final raw = await databaseFactoryFfi.openDatabase(
        '${dbDir.path}/library.sqlite',
      );
      await LocalLibraryDatabase.runMigrations(raw, from: 12, to: 13);
      final db = LocalLibraryDatabase.fromDatabase(raw);
      final startRss = ProcessInfo.currentRss;
      var peak = startRss;
      final timer = Stopwatch()..start();
      var last = 0;
      try {
        final result = await SubtitleImporter(db.subtitles).run(
          [archive!],
          root.path,
          onProgress: (p) {
            if (ProcessInfo.currentRss > peak) peak = ProcessInfo.currentRss;
            if (p.imported - last >= 5000) {
              last = p.imported;
              print('${p.imported} imported in ${timer.elapsed.inSeconds}s');
            }
          },
        );
        final importedMs = timer.elapsedMilliseconds;
        final stats = await db.subtitles.stats(),
            availability = await db.subtitles.availability();
        expect(stats.count, 100000);
        expect(availability.length, 5000);
        expect(result.errors, 0);
        final replay = Stopwatch()..start();
        final again = await SubtitleImporter(
          db.subtitles,
        ).run([archive], root.path);
        final replayMs = replay.elapsedMilliseconds;
        expect(again.duplicates, 100000);
        expect(again.decompressed, 0);
        final reindex = Stopwatch()..start();
        await rebuildSubtitleIndex(db.subtitles, root.path);
        final after = await db.subtitles.stats();
        expect(after.count, stats.count);
        final report = {
          'scope':
              'Actual production importer/reindexer with desktop sqflite FFI; Android separate',
          'archive': archive,
          'imported': result.imported,
          'duplicates': result.duplicates,
          'errors': result.errors,
          'subtitles': stats.count,
          'works': availability.length,
          'import_ms': importedMs,
          'reimport_ms': replayMs,
          'reimport_decompressed': again.decompressed,
          'rebuild_ms': reindex.elapsedMilliseconds,
          'post_rebuild_subtitles': after.count,
          'start_rss': startRss,
          'peak_sampled_rss': peak,
          'process_max_rss': ProcessInfo.maxRss,
        };
        final reportPath = Platform.environment['RLPLAYER_SCALE_REPORT'];
        if (reportPath != null)
          await File(reportPath).writeAsString(
            '${const JsonEncoder.withIndent('  ').convert(report)}\n',
          );
        print(jsonEncode(report));
      } finally {
        await raw.close();
        await root.delete(recursive: true);
        await dbDir.delete(recursive: true);
      }
    },
    skip: archive == null
        ? 'Set RLPLAYER_SCALE_ZIP for actual 100k import'
        : false,
    timeout: const Timeout(Duration(minutes: 45)),
  );
}
