import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/widgets/subtitle_badges.dart';
import 'package:kiko_local/src/widgets/work_detail_cover.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  for (final dark in [false, true]) {
    testWidgets(
      'two caption sources occupy one line over a narrow cover at 200% text $dark',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? AppTheme.darkTheme(null) : AppTheme.lightTheme(null),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: const Scaffold(
              body: Center(
                child: SizedBox(
                  width: 150,
                  height: 112.5,
                  child: SubtitleBadges(
                    siteLabel: '站点·繁中字幕',
                    localLabel: '本地·已匹配',
                    onCover: true,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.text('站·繁中 / 本·匹配'), findsOneWidget);
        expect(find.text('站点·繁中字幕'), findsNothing);
        final box = tester.getSize(find.byType(FittedBox));
        expect(box.height, lessThan(32));
        final semantics = tester.ensureSemantics();
        expect(find.bySemanticsLabel('站点·繁中字幕；本地·已匹配'), findsOneWidget);
        semantics.dispose();
        await tester.longPress(find.text('站·繁中 / 本·匹配'));
        await tester.pumpAndSettle();
        expect(find.text('站点·繁中字幕；本地·已匹配'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'detail header keeps its decoded artwork and 4:3 bounds after repeated offscreen flings',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      late Database raw;
      late Directory dir;
      late LibraryProvider library;
      late File cover;
      await tester.runAsync(() async {
        raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
        await LocalLibraryDatabase.runMigrations(
          raw,
          from: 1,
          to: 16,
          withBaseTables: true,
        );
        library = LibraryProvider.forDatabase(
          LocalLibraryDatabase.fromDatabase(raw),
        );
        await library.ready;
        dir = await Directory.systemTemp.createTemp('rl-cover-regression-');
        cover = File('${dir.path}/cover.png');
        final image = img.Image(width: 80, height: 60);
        img.fill(image, color: img.ColorRgb8(20, 100, 180));
        await cover.writeAsBytes(img.encodePng(image));
        await PrivacyModeStore.instance.reloadForTest();
      });
      final mirror = MirrorProvider(initialize: false);
      final subtitles = SubtitleLibraryProvider(
        dbProvider: () => library.database,
        collectSidecarNodes: () async => [],
      );
      final controller = ScrollController();
      final work = Work(
        id: 77,
        rjCode: 'RJ77',
        title: 'Scroll test',
        rootPath: dir.path,
        coverPath: cover.path,
        coverSource: CoverSource.localFile,
        trackCount: 2,
        addedAt: DateTime.now(),
      );
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: library),
            ChangeNotifierProvider.value(value: mirror),
            ChangeNotifierProvider.value(value: subtitles),
            ChangeNotifierProvider.value(value: PrivacyModeStore.instance),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ListView.builder(
                controller: controller,
                itemCount: 50,
                itemBuilder: (_, index) => index == 0
                    ? WorkDetailCover(key: const ValueKey('header'), work: work)
                    : SizedBox(height: 120, child: Text('File $index')),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pumpAndSettle();
      for (var attempt = 0; attempt < 20; attempt++) {
        final images = find.byType(RawImage);
        if (images.evaluate().isNotEmpty &&
            tester.renderObject<RenderImage>(images.first).image != null)
          break;
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
      }
      final header = find.byType(WorkDetailCover);
      final state = tester.state(header);
      final rawImage = find.descendant(
        of: header,
        matching: find.byType(RawImage),
      );
      final decoded = tester.renderObject<RenderImage>(rawImage).image;
      expect(decoded, isNotNull);
      final before = tester.getSize(find.byType(Hero));
      expect(before.width / before.height, closeTo(4 / 3, .001));
      for (var i = 0; i < 10; i++) {
        controller.jumpTo(3500);
        await tester.pump();
        expect(
          tester.state(find.byType(WorkDetailCover, skipOffstage: false)),
          same(state),
        );
        controller.jumpTo(0);
        await tester.pump();
        expect(tester.renderObject<RenderImage>(rawImage).image, same(decoded));
        expect(tester.getSize(find.byType(Hero)), before);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      subtitles.dispose();
      mirror.dispose();
      library.dispose();
      await tester.runAsync(() async {
        await raw.close();
        await dir.delete(recursive: true);
      });
    },
  );
}
