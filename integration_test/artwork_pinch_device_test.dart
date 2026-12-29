import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kiko_local/src/models/lyric.dart';
import 'package:kiko_local/src/providers/player_lyric_settings.dart';
import 'package:kiko_local/src/providers/ui_settings_provider.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/utils/artwork_pages.dart';
import 'package:kiko_local/src/utils/theme.dart';
import 'package:kiko_local/src/widgets/player/artwork_stage.dart';
import 'package:kiko_local/src/widgets/player/lyric_view.dart';

/// 真设备（安卓模拟器）上的双指缩放冒烟：走真实引擎的手势竞技场与渲染，
/// 验证画面槽位里捏合放大、放大后单指平移不把外层「封面↔歌词」滑走、
/// 捏回原大后外层横滑恢复。设备上用 `flutter test integration_test/... -d <adb id>` 跑。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  double zoomScale(WidgetTester tester) => tester
      .widget<Transform>(find.byKey(const ValueKey('artwork_stage_zoom_0')))
      .transform
      .getMaxScaleOnAxis();

  Offset zoomOffset(WidgetTester tester) {
    final t = tester
        .widget<Transform>(find.byKey(const ValueKey('artwork_stage_zoom_0')))
        .transform
        .getTranslation();
    return Offset(t.x, t.y);
  }

  testWidgets('设备：双指放大图片、放大后拖动平移不翻页、捏回原大恢复横滑', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('rl-pinch-device-');
    final file = File('${dir.path}/art.png');
    file.writeAsBytesSync(img.encodePng(img.Image(width: 64, height: 64)));

    final outer = PageController();
    addTearDown(outer.dispose);
    final pages = [ArtworkPage.file(file.path, isCover: true)];
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: PrivacyModeStore.instance),
          ChangeNotifierProvider(create: (_) => PlayerLyricSettingsProvider()),
          ChangeNotifierProvider(create: (_) => UiSettingsProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme(null),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                height: 320,
                child: PageView(
                  controller: outer,
                  children: [
                    Center(
                      child: ArtworkStage(
                        pages: pages,
                        lyricController: LyricController(),
                      ),
                    ),
                    const Center(child: Text('歌词页')),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pager = find.byKey(const ValueKey('artwork_stage_pager'));
    final center = tester.getCenter(pager);
    expect(zoomScale(tester), 1.0, reason: '初始原大');

    // 双指从 ±10 张开 6 步到 ±40：4 倍。
    final a = await tester.startGesture(center - const Offset(10, 0));
    await tester.pump();
    final b = await tester.startGesture(center + const Offset(10, 0));
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await a.moveBy(const Offset(-5, 0));
      await b.moveBy(const Offset(5, 0));
      await tester.pump();
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    expect(zoomScale(tester), closeTo(4.0, 0.05), reason: '双指张开到 4 倍并保持');
    expect(outer.page, closeTo(0.0, 0.01), reason: '捏合过程中外层不翻页');

    // 放大后向左横拖：只平移画面，外层保持在第 0 页。
    final g = await tester.startGesture(center);
    for (var i = 0; i < 30; i++) {
      await g.moveBy(const Offset(-8, 0));
      await tester.pump();
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(zoomScale(tester), closeTo(4.0, 0.05), reason: '拖动不改变倍数');
    expect(zoomOffset(tester).dx, lessThan(-100), reason: '画面随手指左移');
    expect(outer.page, closeTo(0.0, 0.01), reason: '放大时横拖不把外层滑到歌词');
    debugPrint('[ArtworkPinch] zoomed drag offset=${zoomOffset(tester)}');

    // 两指从 ±90 内收到 ±20：4 倍 × (40/180) < 1，缩回原大归位。
    final c = await tester.startGesture(center - const Offset(90, 0));
    await tester.pump();
    final d = await tester.startGesture(center + const Offset(90, 0));
    await tester.pump();
    for (var i = 0; i < 14; i++) {
      await c.moveBy(const Offset(5, 0));
      await d.moveBy(const Offset(-5, 0));
      await tester.pump();
    }
    await c.up();
    await d.up();
    await tester.pumpAndSettle();
    expect(zoomScale(tester), 1.0, reason: '捏回原大归位');
    expect(zoomOffset(tester), Offset.zero, reason: '平移清零');
    expect(outer.page, closeTo(0.0, 0.01));

    // 原大时单指左滑：外层「封面↔歌词」翻页恢复。
    await tester.fling(find.byKey(const ValueKey('artwork_stage_pager')), const Offset(-260, 0), 1200);
    await tester.pumpAndSettle();
    expect(outer.page, closeTo(1.0, 0.01), reason: '回到原大后横滑正常翻到歌词页');
    expect(find.text('歌词页'), findsOneWidget);
    debugPrint('[ArtworkPinch] ALL PASSED');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
}
