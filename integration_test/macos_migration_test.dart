import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';

import 'package:kiko_local/main.dart' as app;
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/providers/audio_provider.dart';
import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/preferences_provider.dart';
import 'package:kiko_local/src/providers/theme_provider.dart';
import 'package:kiko_local/src/providers/theme_mode.dart';
import 'package:kiko_local/src/providers/ui_settings_provider.dart';
import 'package:kiko_local/src/screens/main_screen.dart';
import 'package:kiko_local/src/screens/audio_player_screen.dart';
import 'package:kiko_local/src/screens/work_detail_screen.dart';
import 'package:kiko_local/src/screens/folder_picker_screen.dart';
import 'package:kiko_local/src/services/app_directories.dart';
import 'package:kiko_local/src/services/audio_player_service.dart';
import 'package:kiko_local/src/services/local_library_database.dart';
import 'package:kiko_local/src/services/local_library_scanner.dart';
import 'package:kiko_local/src/services/network_transport.dart';
import 'package:kiko_local/src/services/playback_session_store.dart';
import 'package:kiko_local/src/services/secure_storage.dart';
import 'package:kiko_local/src/services/subtitle_importer.dart';
import 'package:kiko_local/src/services/subtitle_library_service.dart';
import 'package:kiko_local/src/utils/playback_helpers.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets(
    'macOS native migration: files, database, codecs, subtitles and UI',
    (tester) async {
      final root = await Directory.systemTemp.createTemp('rlplayer-macos-');
      final evidence = Directory(
        p.join(
          const String.fromEnvironment(
            'RLPLAYER_EVIDENCE',
            defaultValue: '/tmp',
          ),
          'macos-integration',
        ),
      );
      await evidence.create(recursive: true);
      final results = <String, Object?>{};
      LocalLibraryDatabase? db;
      AudioPlayerHandler? handler;
      final prefs = await SharedPreferences.getInstance();
      final previousSession = prefs.getString('playback_session_v1');
      final savedPrefs = <String, Object?>{
        for (final key in ['pref_meta_enabled', 'theme_mode', 'ui_font_scale'])
          key: prefs.get(key),
      };
      addTearDown(() async {
        await handler?.stop();
        await handler?.player.dispose();
        await db?.close();
        if (previousSession == null) {
          await prefs.remove('playback_session_v1');
        } else {
          await prefs.setString('playback_session_v1', previousSession);
        }
        for (final entry in savedPrefs.entries) {
          final value = entry.value;
          if (value == null) {
            await prefs.remove(entry.key);
          } else if (value is bool) {
            await prefs.setBool(entry.key, value);
          } else if (value is int) {
            await prefs.setInt(entry.key, value);
          } else if (value is double) {
            await prefs.setDouble(entry.key, value);
          }
        }
        await root.delete(recursive: true);
        await File(
          p.join(evidence.path, 'results.json'),
        ).writeAsString(const JsonEncoder.withIndent('  ').convert(results));
      });

      await tester.pumpWidget(const MaterialApp(home: Scaffold()));

      await tester.runAsync(() async {
        await configureSystemNetwork();
        expect(
          await AppDirectories.downloadRoot(),
          endsWith('/Downloads/RLPlayer'),
        );
        expect(
          await SubtitleLibraryDirectory.resolve(),
          endsWith('/Music/RLPlayer/Subtitles'),
        );
        results['directories'] = true;
        final diagnostics = await const MethodChannel(
          'dev.rlplayer/storage',
        ).invokeMapMethod<String, Object?>('deviceDiagnostics');
        expect(diagnostics?['os'], 'macOS');
        results['nativeDiagnostics'] = diagnostics;
        results['systemProxy'] = {
          'configured': SystemNetworkOverrides.proxyHost.isNotEmpty,
          'port': SystemNetworkOverrides.proxyPort,
        };

        // The temporary key is removed immediately; no real credentials are read.
        final key =
            'rlplayer_macos_test_${DateTime.now().microsecondsSinceEpoch}';
        try {
          await accountStorage.write(key: key, value: 'encrypted-test-value');
          expect(await accountStorage.read(key: key), 'encrypted-test-value');
          results['keychain'] = true;
        } finally {
          await accountStorage.delete(key: key);
        }

        final workRoot = Directory(p.join(root.path, 'RJ999999 Mac 验收'));
        await workRoot.create();
        final bytes = await rootBundle.load('assets/demo/demo_track.m4a');
        final source = File(p.join(workRoot.path, '01-demo.m4a'));
        await source.writeAsBytes(bytes.buffer.asUint8List());
        await File(
          p.join(workRoot.path, '01-demo.lrc'),
        ).writeAsString('[00:00.00]Mac 本机字幕\n[00:02.00]字幕与播放进度同步\n');
        await File(p.join(workRoot.path, 'metadata.json')).writeAsString(
          jsonEncode({
            'title': 'RLPlayer · Mac 本机验收',
            'circle': {'name': '迁移验收'},
          }),
        );
        final scanned = await LocalLibraryScanner().scanRoots([root.path]);
        expect(scanned.length, 1);
        final raw = await openDatabase(p.join(root.path, 'test.sqlite'));
        await LocalLibraryDatabase.runMigrations(
          raw,
          from: 1,
          to: 17,
          withBaseTables: true,
        );
        db = LocalLibraryDatabase.fromDatabase(raw);
        await db!.replaceAll(scanned);
        final works = await db!.queryWorks();
        expect(works.length, 1);
        final nodes = await db!.queryNodes(works.single.id);
        expect(
          nodes.any((n) => n.lyricPath?.endsWith('01-demo.lrc') == true),
          isTrue,
        );
        results['scanAndNativeSqlite'] = true;

        final pack = File(p.join(root.path, 'RJ999999-captions.zip'));
        final archive = Archive()
          ..add(
            ArchiveFile.bytes('02-extra.lrc', utf8.encode('[00:00.00]中央库字幕')),
          );
        await pack.writeAsBytes(ZipEncoder().encodeBytes(archive));
        final subtitleRoot = Directory(p.join(root.path, 'Subtitles'));
        await subtitleRoot.create();
        final imported = await SubtitleImporter(
          db!.subtitles,
        ).run([pack.path], subtitleRoot.path);
        expect(imported.imported, 1);
        expect(imported.errors, 0);
        final again = await SubtitleImporter(
          db!.subtitles,
        ).run([pack.path], subtitleRoot.path);
        expect(again.duplicates, 1);
        results['zipImportAndIdempotentRetry'] = true;

        JustAudioMediaKit.ensureInitialized(macOS: true);
        VideoPlayerMediaKit.ensureInitialized(macOS: true);
        handler = await AudioService.init(builder: AudioPlayerHandler.new);
        await handler!.setUserVolume(
          0,
        ); // Exercise decoding without playing sound.
        final tracks = [
          AudioTrack(
            id: 'macos-test',
            title: 'Mac 本机验收',
            source: source.path,
            lyricPath: p.join(workRoot.path, '01-demo.lrc'),
            rjCode: 'RJ999999',
          ),
        ];
        await handler!.playTracks(tracks).timeout(const Duration(seconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 900));
        expect(handler!.player.playing, isTrue);
        expect(handler!.player.position.inMilliseconds, greaterThan(200));
        expect(handler!.player.duration?.inSeconds, greaterThan(5));
        await handler!.seek(const Duration(seconds: 3));
        await handler!.pause();
        await handler!.setGainDb(6);
        await handler!.setSpeed(1.25);
        await handler!.flushSession();
        final snapshot = await PlaybackSessionStore().load();
        expect(snapshot?.queue.single.id, 'macos-test');
        expect(snapshot?.positionMs, greaterThanOrEqualTo(2500));
        results['m4aPlaybackSeekRateGainAndSession'] = true;
        debugPrint('[MacTest] M4A playback and session passed');

        final fixtures = Directory(
          p.join(
            const String.fromEnvironment(
              'RLPLAYER_FIXTURES',
              defaultValue: '/tmp/rlplayer-codecs',
            ),
          ),
        );
        final decoded = <String>[];
        expect(
          await fixtures.exists(),
          isTrue,
          reason: 'Run tool/macos-fixtures.py before the integration test',
        );
        {
          final player = AudioPlayer();
          await player.setVolume(0);
          for (final extension in [
            'flac',
            'ogg',
            'opus',
            'wav',
            'mp3',
            'wma',
          ]) {
            debugPrint('[MacTest] Testing $extension');
            final path = p.join(fixtures.path, 'sample.$extension');
            expect(await File(path).exists(), isTrue, reason: path);
            final duration = await player
                .setFilePath(path)
                .timeout(const Duration(seconds: 15));
            expect(duration?.inMilliseconds, greaterThan(1000));
            unawaited(player.play());
            await Future<void>.delayed(const Duration(milliseconds: 450));
            expect(
              player.position.inMilliseconds,
              greaterThan(100),
              reason: extension,
            );
            await player.pause();
            decoded.add(extension);
          }
          await player.dispose();
          for (final ext in ['mp4', 'mkv', 'webm']) {
            debugPrint('[MacTest] Testing video $ext');
            final video = VideoPlayerController.file(
              File(p.join(fixtures.path, 'sample.$ext')),
            );
            await video.initialize().timeout(const Duration(seconds: 15));
            expect(video.value.size.width, greaterThan(0));
            await video.setVolume(0);
            await video.play();
            await Future<void>.delayed(const Duration(milliseconds: 450));
            expect(video.value.position.inMilliseconds, greaterThan(100));
            await video.dispose().timeout(const Duration(seconds: 10));
          }
          results['videoPreview'] = ['mp4', 'mkv', 'webm'];

          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          debugPrint('[MacTest] Testing authenticated streaming');
          var authorizedRequests = 0;
          server.listen((request) async {
            if (request.headers.value('X-RLPlayer-Test') != 'native-stream') {
              request.response.statusCode = HttpStatus.unauthorized;
              await request.response.close();
              return;
            }
            authorizedRequests++;
            final content = await source.readAsBytes();
            request.response.headers.contentType = ContentType('audio', 'mp4');
            request.response.contentLength = content.length;
            request.response.add(content);
            await request.response.close();
          });
          final streamed = AudioPlayer(useProxyForRequestHeaders: false);
          try {
            await streamed.setVolume(0);
            final duration = await streamed
                .setUrl(
                  'http://127.0.0.1:${server.port}/audio.m4a',
                  headers: {'X-RLPlayer-Test': 'native-stream'},
                )
                .timeout(const Duration(seconds: 15));
            expect(duration?.inSeconds, greaterThan(5));
            unawaited(streamed.play());
            await Future<void>.delayed(const Duration(milliseconds: 500));
            expect(streamed.position.inMilliseconds, greaterThan(100));
            expect(authorizedRequests, greaterThan(0));
            results['authenticatedHttpStreaming'] = true;
          } finally {
            await streamed.dispose();
            await server.close(force: true);
          }
        }
        results['additionalCodecs'] = decoded;
      });
      expect(tester.takeException(), isNull);

      final audio = AudioPlayerProvider(handler!);
      final library = LibraryProvider.forDatabase(db!);
      await tester.runAsync(() => library.ready);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: library),
            ChangeNotifierProvider.value(value: audio),
          ],
          child: const MaterialApp(home: FolderPickerScreen()),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('从 Finder 选择文件夹'), findsOneWidget);
      expect(find.text('外置磁盘'), findsOneWidget);
      results['finderAndVolumeUI'] = true;
      await tester.runAsync(() async {
        expect(await audio.floatingLyric.show(), isTrue);
        await audio.floatingLyric.pushLyric('RLPlayer · macOS 悬浮歌词验收');
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await audio.floatingLyric.hide();
        results['nativeFloatingLyrics'] = true;
        await const MethodChannel(
          'dev.rlplayer/desktop',
        ).invokeMethod<void>('focusWindow');
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      debugPrint('[MacTest] Building complete app');
      await tester.pumpWidget(const SizedBox.shrink());
      audio.dispose();
      library.dispose();
      expect(tester.takeException(), isNull);

      // Exercise the complete production provider tree and desktop shortcuts.
      final captureKey = GlobalKey();
      tester.view.physicalSize = const Size(1180, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        RepaintBoundary(
          key: captureKey,
          child: app.KikoLocalApp(handler: handler!),
        ),
      );
      debugPrint('[MacTest] App widget mounted');
      await tester.pump(const Duration(seconds: 1));
      final context = tester.element(find.byType(MainScreen));
      final appLibrary = context.read<LibraryProvider>();
      await tester.runAsync(() => appLibrary.ready);
      debugPrint('[MacTest] App library initialized');
      await tester.runAsync(() async {
        final scans = await LocalLibraryScanner().scanRoots([
          p.join(root.path, 'RJ999999 Mac 验收'),
        ]);
        await appLibrary.database!.replaceAll(scans, removeMissing: false);
        await appLibrary.reloadWorks();
        await context.read<PreferencesProvider>().setMetaEnabled(false);
      });
      final appWork = appLibrary.works.firstWhere(
        (w) => w.rootPath.startsWith(root.path),
      );
      final appDatabase = appLibrary.database!;
      addTearDown(() => appDatabase.deleteWork(appWork.id));
      Future<void> capture(String name) async {
        await tester.pump(const Duration(milliseconds: 500));
        final boundary =
            captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1.5);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await tester.runAsync(
          () => File(
            p.join(evidence.path, '$name.png'),
          ).writeAsBytes(bytes!.buffer.asUint8List()),
        );
        image.dispose();
      }

      Future<void> chord(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump(const Duration(milliseconds: 300));
      }

      await chord(LogicalKeyboardKey.digit2);
      expect(find.text('本地库'), findsWidgets);
      expect(
        tester
            .widget<NavigationRail>(find.byType(NavigationRail))
            .selectedIndex,
        1,
      );
      debugPrint(
        '[MacTest] local work: ${appWork.title}; visible: ${appLibrary.visibleWorks.length}',
      );
      await capture('local-library');
      expect(find.textContaining('Mac 本机验收'), findsWidgets);
      app.rootNavigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => WorkDetailScreen(work: appWork),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await capture('work-detail');
      await chord(LogicalKeyboardKey.bracketLeft);
      final appAudio = context.read<AudioPlayerProvider>();
      await tester.runAsync(() async {
        final nodes = await appLibrary.nodesOf(appWork);
        await appAudio.playTracks(tracksOf(appWork, nodes));
        await Future<void>.delayed(const Duration(milliseconds: 400));
        await appAudio.pause();
      });
      AudioPlayerScreen.open(
        app.rootNavigatorKey.currentState!,
        context: context,
      );
      await tester.pump(const Duration(milliseconds: 700));
      await capture('player-light');
      await tester.runAsync(
        () => context.read<ThemeSettingsProvider>().setThemeMode(
          AppThemeMode.dark,
        ),
      );
      await capture('player-dark');
      await chord(LogicalKeyboardKey.keyP);
      expect(appAudio.isPlaying, isTrue);
      await chord(LogicalKeyboardKey.keyP);
      expect(appAudio.isPlaying, isFalse);
      await chord(LogicalKeyboardKey.bracketLeft);
      await chord(LogicalKeyboardKey.comma);
      expect(find.text('设置'), findsWidgets);
      await capture('settings-dark');
      await tester.runAsync(
        () => context.read<UiSettingsProvider>().setUiFontScale(1.4),
      );
      tester.view.physicalSize = const Size(760, 560);
      await capture('compact-large-text');
      expect(tester.takeException(), isNull);
      results['desktopShortcutsAndResponsiveUI'] = true;
      await tester.runAsync(() async {
        await appLibrary.removeWork(appWork);
        await handler!.stop();
        for (final entry in savedPrefs.entries) {
          final value = entry.value;
          if (value == null) {
            await prefs.remove(entry.key);
          } else if (value is bool) {
            await prefs.setBool(entry.key, value);
          } else if (value is int) {
            await prefs.setInt(entry.key, value);
          } else if (value is double) {
            await prefs.setDouble(entry.key, value);
          } else if (value is String) {
            await prefs.setString(entry.key, value);
          }
        }
      });
      await tester.pumpWidget(const SizedBox.shrink());
      results['completed'] = true;
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
