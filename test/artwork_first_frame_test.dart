import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/utils/ui_tokens.dart';
import 'package:kiko_local/src/widgets/artwork_image.dart';
import 'package:kiko_local/src/widgets/enhanced_work_card.dart';
import 'package:kiko_local/src/widgets/library_visuals.dart';
import 'package:kiko_local/src/widgets/work_detail_cover.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _DeferredImage extends ImageProvider<_DeferredImage> {
  final result = Completer<ImageInfo>();
  int _loads = 0;
  int get loads => _loads;

  @override
  Future<_DeferredImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _DeferredImage key,
    ImageDecoderCallback decode,
  ) {
    _loads++;
    return OneFrameImageStreamCompleter(result.future);
  }
}

Uint8List _png(int size, int red, int green) => img.encodePng(
  img.fill(
    img.Image(width: size, height: size),
    color: img.ColorRgb8(red, green, 50),
  ),
);

Future<ImageInfo> _decoded(WidgetTester tester, Uint8List bytes) async =>
    (await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        return ImageInfo(image: (await codec.getNextFrame()).image);
      } finally {
        codec.dispose();
      }
    }))!;

final _loading = find.byWidgetPredicate(
  (widget) => widget is ArtworkPlaceholder && widget.loading,
);
final _raw = find.byType(RawImage);
const _bounds = Key('artwork-bounds');
const _label = '仅用于试听的封面说明';

Future<List<int>> _sample(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_bounds),
  );
  return (await tester.runAsync(() async {
    final screenshot = await boundary.toImage();
    try {
      final bytes = (await screenshot.toByteData())!;
      final offset = (20 * screenshot.width + 20) * 4;
      return [for (var i = 0; i < 3; i++) bytes.getUint8(offset + i)];
    } finally {
      screenshot.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  SharedPreferences.setMockInitialValues({});
  final privacy = PrivacyModeStore.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await privacy.reloadForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  Widget surface(
    ImageProvider image, {
    bool reduced = false,
    Object? identity,
  }) => ChangeNotifierProvider.value(
    value: privacy,
    child: MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
        child: child!,
      ),
      home: Scaffold(
        body: Center(
          child: RepaintBoundary(
            key: _bounds,
            child: SizedBox(
              width: 160,
              height: 120,
              child: ArtworkImage(
                image: image,
                identity: identity,
                fallbackLabel: _label,
              ),
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets(
    'async decode fades once; cached and reduced frames show immediately',
    (tester) async {
      final first = _DeferredImage();
      final frame = await _decoded(tester, _png(7, 220, 50));
      await tester.pumpWidget(surface(first));
      final before = tester.getRect(find.byKey(_bounds));
      expect(_loading, findsOneWidget);
      expect(_raw, findsNothing);
      final pendingPixels = await _sample(tester);
      first.result.complete(frame);
      await tester.pump();
      expect(tester.renderObject<RenderImage>(_raw).image!.width, 7);
      final opacity = find
          .ancestor(of: _raw, matching: find.byType(Opacity))
          .first;
      expect(tester.widget<Opacity>(opacity).opacity, 0);
      expect(await _sample(tester), pendingPixels);
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        tester.widget<Opacity>(opacity).opacity,
        closeTo(UiMotion.entryCurve.transform(.5), .001),
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(_loading, findsNothing);
      expect(await _sample(tester), [220, 50, 50]);
      expect(tester.getRect(find.byKey(_bounds)), before);
      await tester.pumpWidget(surface(first, identity: 'warm'));
      expect(_loading, findsNothing);
      expect(tester.renderObject<RenderImage>(_raw).image!.width, 7);
      expect(first.loads, 1);

      final second = _DeferredImage();
      final reducedFrame = await _decoded(tester, _png(9, 50, 220));
      await tester.pumpWidget(surface(second, reduced: true));
      expect(_loading, findsOneWidget);
      second.result.complete(reducedFrame);
      await tester.idle();
      await tester.pump();
      expect(_loading, findsNothing);
      expect(tester.renderObject<RenderImage>(_raw).image!.width, 9);
      expect(tester.getRect(find.byKey(_bounds)), before);
    },
  );

  testWidgets('rapid source changes cannot paint the prior or late image', (
    tester,
  ) async {
    final first = _DeferredImage(),
        stale = _DeferredImage(),
        latest = _DeferredImage();
    final firstFrame = await _decoded(tester, _png(7, 220, 50));
    final staleFrame = await _decoded(tester, _png(9, 50, 220));
    final latestFrame = await _decoded(tester, _png(13, 200, 220));
    await tester.pumpWidget(surface(first));
    first.result.complete(firstFrame);
    await tester.pumpAndSettle();
    expect(tester.renderObject<RenderImage>(_raw).image!.width, 7);
    await tester.pumpWidget(surface(stale));
    expect(_raw, findsNothing);
    await tester.pumpWidget(surface(latest));
    stale.result.complete(staleFrame);
    await tester.pumpAndSettle();
    expect(_raw, findsNothing);
    expect(_loading, findsOneWidget);
    await privacy.setEnabled(true);
    latest.result.complete(latestFrame);
    await tester.pump();
    expect(tester.renderObject<RenderImage>(_raw).image!.width, 13);
    expect(
      find.ancestor(of: _raw, matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    await privacy.setBlurCover(false);
    await tester.pump();
    expect(find.byType(ImageFiltered), findsNothing);
    expect(tester.renderObject<RenderImage>(_raw).image!.width, 13);
    expect(latest.loads, 1);
  });

  testWidgets(
    'failure preserves geometry and masks the fallback label independently',
    (tester) async {
      final failed = _DeferredImage();
      await tester.pumpWidget(surface(failed));
      final before = tester.getRect(find.byKey(_bounds));
      failed.result.completeError(StateError('unavailable fixture'));
      await tester.pumpAndSettle();
      expect(_loading, findsNothing);
      expect(find.text(_label), findsOneWidget);
      expect(_raw, findsNothing);
      await privacy.setEnabled(true);
      await privacy.setBlurCover(false);
      await tester.pump();
      expect(find.text(_label), findsNothing);
      await privacy.setMaskTitle(false);
      await tester.pump();
      expect(find.text(_label), findsOneWidget);
      expect(tester.getRect(find.byKey(_bounds)), before);
    },
  );

  testWidgets('real WorkCover fallback and Hero honor privacy during flight', (
    tester,
  ) async {
    late Database raw;
    late Directory fixture;
    late LibraryProvider library;
    late Work work;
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
      fixture = await Directory.systemTemp.createTemp('rl-artwork-');
      final broken = File('${fixture.path}/broken.png')
        ..writeAsStringSync('not an image');
      work = Work(
        id: 77,
        rjCode: 'RJ000077',
        title: '用于试听的搜索标题',
        rootPath: fixture.path,
        coverPath: broken.path,
        coverSource: CoverSource.localFile,
        trackCount: 1,
        addedAt: DateTime(2026),
      );
    });
    final mirror = MirrorProvider(initialize: false);
    final subtitles = SubtitleLibraryProvider(
      dbProvider: () => library.database,
      collectSidecarNodes: () async => [],
    );
    final nav = GlobalKey<NavigatorState>();
    const sourceWidth = 160.0;
    const detailWidth = sourceWidth / .82;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async {
      mirror.dispose();
      subtitles.dispose();
      library.dispose();
      await raw.close();
      await fixture.delete(recursive: true);
    });
    final imageFrame = await _decoded(tester, _png(11, 220, 40));
    // Seed the production resized-network key before the local decode can
    // fail. The corrupt file still exercises the real WorkCover error chain.
    final fallback = ResizeImage(
      NetworkImage(mirror.api.coverUrl(77)),
      width: sourceWidth.toInt(),
    );
    final fallbackKey = await fallback.obtainKey(ImageConfiguration.empty);
    PaintingBinding.instance.imageCache.putIfAbsent(
      fallbackKey,
      () => OneFrameImageStreamCompleter(Future.value(imageFrame)),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: privacy),
          ChangeNotifierProvider.value(value: library),
          ChangeNotifierProvider.value(value: mirror),
          ChangeNotifierProvider.value(value: subtitles),
        ],
        child: MaterialApp(
          navigatorKey: nav,
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: sourceWidth,
                    child: EnhancedWorkCard(
                      work: work,
                      onTap: () => nav.currentState!.push(
                        MaterialPageRoute<void>(
                          builder: (_) => Scaffold(
                            body: Center(
                              child: SizedBox(
                                width: detailWidth,
                                child: WorkDetailCover(work: work),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 15 && _raw.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(tester.renderObject<RenderImage>(_raw).image!.width, 11);
    expect(find.text(work.rjCode!), findsOneWidget);
    await tester.tap(find.text(work.title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    // A freshly mounted flight may retry the corrupt file before using the
    // cached fallback. Let the file IO finish without advancing route time.
    for (var i = 0; i < 20 && _raw.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump();
    }
    expect(_raw, findsWidgets);
    await privacy.setEnabled(true);
    await tester.pump();
    expect(find.text(work.rjCode!), findsNothing);
    expect(_loading, findsWidgets);
    for (final element in _raw.evaluate()) {
      expect(
        find.ancestor(
          of: find.byWidget(element.widget),
          matching: find.byType(ImageFiltered),
        ),
        findsWidgets,
      );
    }
    await tester.pumpAndSettle();
    final detail = find.byType(WorkDetailCover);
    for (var i = 0; i < 20 && _raw.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(_raw, findsOneWidget);
    expect(
      find.ancestor(of: _raw, matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    final hero = find.descendant(of: detail, matching: find.byType(Hero));
    final size = tester.getSize(hero);
    expect(size.width / size.height, closeTo(4 / 3, .001));
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    for (var i = 0; i < 20 && _raw.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text(work.title), findsOneWidget);
    expect(_raw, findsOneWidget);
    expect(find.text(work.rjCode!), findsNothing);
    expect(find.byType(ImageFiltered), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
