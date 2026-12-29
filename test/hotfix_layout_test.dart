import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/widgets/account_login_dialog.dart';
import 'package:kiko_local/src/widgets/compact_playback_bar.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/services/storage_permission.dart';
import 'package:kiko_local/src/screens/subtitle_library_dialogs.dart';
import 'package:kiko_local/src/providers/subtitle_library_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'scoped-storage requires explicit all-files grant even if top directory is visible',
    () {
      for (final root in [
        '/storage/emulated/0/Music',
        '/sdcard/音声',
        '/storage/ABCD-1234/library',
      ]) {
        expect(requiresAllFilesAccess(root, sdk: 36, granted: false), isTrue);
        expect(requiresAllFilesAccess(root, sdk: 36, granted: true), isFalse);
      }
      expect(
        requiresAllFilesAccess(
          '/storage/emulated/0/Android/data/dev.rlplayer.app/files/downloads',
          sdk: 36,
          granted: false,
          privateRoots: [
            '/storage/emulated/0/Android/data/dev.rlplayer.app/files',
          ],
        ),
        isFalse,
      );
      expect(
        requiresAllFilesAccess(
          '/storage/emulated/0/Music',
          sdk: 29,
          granted: false,
        ),
        isFalse,
      );
      expect(
        requiresAllFilesAccess(
          '/storage/emulated/0/Android/data/dev.rlplayer.app/files-other',
          sdk: 36,
          granted: false,
          privateRoots: [
            '/storage/emulated/0/Android/data/dev.rlplayer.app/files',
          ],
        ),
        isTrue,
      );
    },
  );
  for (final size in [const Size(360, 640), const Size(640, 360)]) {
    testWidgets('subtitle import actions remain reachable at 200% text $size', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final library = SubtitleLibraryProvider(
        dbProvider: () => null,
        collectSidecarNodes: () async => [],
      );
      addTearDown(library.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme(null),
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(
              ctx,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () => showImportSheet(ctx, library),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('粘贴文本'));
      await tester.pumpAndSettle();
      expect(find.text('粘贴文本').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
    testWidgets(
      '200% text login checkbox remains reachable and never overlaps actions $size',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        AccountLoginData? result;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme(null),
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(
                ctx,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    result = await showDialog<AccountLoginData>(
                      context: ctx,
                      builder: (_) =>
                          const AccountLoginDialog(host: 'api.asmr-200.com'),
                    );
                  },
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('login-name')),
          'layout-test',
        );
        await tester.enterText(
          find.byKey(const Key('login-password')),
          'test-only',
        );
        await tester.ensureVisible(find.byKey(const Key('login-remember')));
        await tester.pumpAndSettle();
        final checkbox = find.byType(Checkbox);
        await tester.tap(checkbox);
        await tester.pumpAndSettle();
        expect(tester.widget<Checkbox>(checkbox).value, isTrue);
        final checkRect = tester.getRect(checkbox),
            saveRect = tester.getRect(find.widgetWithText(FilledButton, '登录'));
        expect(checkRect.overlaps(saveRect), isFalse);
        await tester.tap(find.widgetWithText(FilledButton, '登录'));
        await tester.pumpAndSettle();
        expect(result?.remember, isTrue);
        expect(result?.name, 'layout-test');
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'compact transport retains 48dp controls at 200% text and fits 64dp',
    (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme(null),
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(
              ctx,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                width: 320,
                child: CompactPlaybackBar(
                  title: '很长很长的正在播放曲目与作品名',
                  playing: true,
                  onOpen: () {},
                  onToggle: () => taps++,
                  onNext: () {},
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getSize(find.byType(CompactPlaybackBar)).height,
        lessThanOrEqualTo(64),
      );
      expect(
        tester.getSize(find.byTooltip('暂停')).height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(find.byTooltip('暂停'));
      expect(taps, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
