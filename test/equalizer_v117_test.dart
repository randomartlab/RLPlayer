import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/audio_track.dart';
import 'package:kiko_local/src/models/work.dart';
import 'package:kiko_local/src/services/blocklist.dart';
import 'package:kiko_local/src/services/bookmark_store.dart';
import 'package:kiko_local/src/services/equalizer.dart';
import 'package:kiko_local/src/services/listening_stats.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// v1.17 服务层测试：均衡器预设、声音书签、收听统计、屏蔽名单。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EqualizerPreset', () {
    test('10 段频率表单调递增，范围常量正确', () {
      expect(kEqualizerFrequencies.length, 10);
      expect(kEqualizerFrequencies, [31.0, 62.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0]);
      expect(kEqualizerMinDb, -12.0);
      expect(kEqualizerMaxDb, 12.0);
      expect(kEqualizerMaxCustomPresets, 30);
    });

    test('内置预设：flat 全 0，其余 10 段且在范围内', () {
      expect(EqualizerPresets.builtIn.length, 4);
      expect(EqualizerPresets.flat.gains.every((g) => g == 0), isTrue);
      expect(EqualizerPresets.flat.builtIn, isTrue);
      for (final p in EqualizerPresets.builtIn) {
        expect(p.gains.length, 10, reason: p.id);
        expect(p.gains.every((g) => g >= -12 && g <= 12), isTrue, reason: p.id);
      }
      expect(EqualizerPresets.byId('sleep')?.name, isNotEmpty);
      expect(EqualizerPresets.byId('nope'), isNull);
    });

    test('sampleGainAt：两端夹取、中间 log 插值', () {
      const p = EqualizerPreset(
        id: 'x',
        name: 'x',
        gains: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
      );
      expect(p.sampleGainAt(10), 1); // 低于 31Hz
      expect(p.sampleGainAt(31), 1);
      expect(p.sampleGainAt(16000), 10);
      expect(p.sampleGainAt(99000), 10);
      // 62→125 的中点是 sqrt(62*125)≈88Hz，应约 2.5。
      expect(p.sampleGainAt(88.03), closeTo(2.5, 0.01));
      // 非 10 段设备频率：等长输出、有限数值。
      final mapped = p.gainsForFrequencies([20.0, 60, 100, 250, 1000, 4000, 20000]);
      expect(mapped.length, 7);
      expect(mapped.every((g) => g.isFinite), isTrue);
      expect(p.gainsForFrequencies([]), isEmpty);
      expect(p.sampleGainAt(0), 1);
    });

    test('fromJson：非法输入拒绝，合法裁剪/夹紧', () {
      expect(EqualizerPreset.fromJson(null), isNull);
      expect(EqualizerPreset.fromJson({'id': '', 'name': 'a', 'gains': List.filled(10, 0)}), isNull);
      expect(EqualizerPreset.fromJson({'id': 'a', 'name': '  ', 'gains': List.filled(10, 0)}), isNull);
      expect(EqualizerPreset.fromJson({'id': 'a', 'name': 'a', 'gains': [1, 2]}), isNull);
      expect(EqualizerPreset.fromJson({'id': 'a', 'name': 'a', 'gains': List.filled(10, double.nan)}), isNull);
      final p = EqualizerPreset.fromJson({
        'id': 'a',
        'name': '  ${'名' * 40}  ',
        'gains': List.filled(10, 99.0),
      })!;
      expect(p.name.length, kEqualizerMaxNameLength);
      expect(p.gains.every((g) => g == 12), isTrue);
      expect(p.builtIn, isFalse);
      final round = EqualizerPreset.fromJson(p.toJson())!;
      expect(round.gains, p.gains);
      expect(round.name, p.name);
    });

    test('EqualizerSettings：未知 presetId 回落 flat，copyWith 不改原对象', () {
      const s = EqualizerSettings(enabled: true, presetId: 'missing');
      expect(s.activePreset.id, 'flat');
      expect(s.allPresets.length, 4);
      final withCustom = s.copyWith(
        customPresets: [const EqualizerPreset(id: 'c1', name: '我的', gains: [1, 0, 0, 0, 0, 0, 0, 0, 0, 0])],
        presetId: 'c1',
      );
      expect(withCustom.activePreset.name, '我的');
      expect(withCustom.allPresets.length, 5);
      expect(EqualizerSettings(enabled: false).enabled, isFalse);
      expect(s.copyWith(presetId: 'warm').presetId, 'warm');
    });
  });

  group('EqualizerStore', () {
    test('保存自定义预设：名称清洗、增益夹紧并落盘', () async {
      SharedPreferences.setMockInitialValues({});
      final store = EqualizerStore.instance;
      store.debugReset();
      await store.reloadForTest();
      await store.setEnabled(true);
      final p = await store.saveCustom(name: '   ', gains: [20, -20, 3, 0, 0, 0, 0, 0, 0, 0, 99]);
      expect(p, isNotNull);
      expect(p!.name, '我的预设');
      expect(p.gains.length, 10);
      expect(p.gains[0], 12);
      expect(p.gains[1], -12);
      expect(store.current.presetId, p.id);
      expect(store.current.enabled, isTrue);
      final prefs = await SharedPreferences.getInstance();
      final saved = jsonDecode(prefs.getString('eq_custom_presets') as String) as List;
      expect(saved.length, 1);
      expect(prefs.getBool('eq_enabled'), isTrue);
    });

    test('同 id 再保存是覆盖而不是新增；自定义上限 30 条', () async {
      SharedPreferences.setMockInitialValues({});
      final store = EqualizerStore.instance;
      store.debugReset();
      await store.reloadForTest();
      final first = await store.saveCustom(name: 'A', gains: List.filled(10, 1));
      await store.saveCustom(id: first!.id, name: 'A2', gains: List.filled(10, 2));
      expect(store.current.customPresets.length, 1);
      expect(store.current.customPresets.first.name, 'A2');
      expect(store.current.customPresets.first.gains.first, 2);
      for (var i = 0; i < 29; i++) {
        final p = await store.saveCustom(name: 'P$i', gains: List.filled(10, 0.5));
        expect(p, isNotNull);
      }
      expect(store.current.customPresets.length, 30);
      expect(await store.saveCustom(name: 'overflow', gains: List.filled(10, 0)), isNull);
      expect(store.current.customPresets.length, 30);
    });

    test('删除自定义：正在使用的回落 flat；不存在返回 false', () async {
      SharedPreferences.setMockInitialValues({});
      final store = EqualizerStore.instance;
      store.debugReset();
      await store.reloadForTest();
      final p = await store.saveCustom(name: 'T', gains: List.filled(10, 3));
      expect(await store.deleteCustom(p!.id), isTrue);
      expect(store.current.presetId, 'flat');
      expect(await store.deleteCustom('nope'), isFalse);
      expect(await store.deleteCustom('flat'), isFalse);
    });

    test('重新加载：已存 presetId 被删则回落 flat，增益越界存档被夹紧', () async {
      SharedPreferences.setMockInitialValues({
        'eq_enabled': true,
        'eq_preset_id': 'gone',
        'eq_custom_presets': jsonEncode([
          {'id': 'c1', 'name': 'X', 'gains': List.filled(10, 999)},
        ]),
      });
      final store = EqualizerStore.instance;
      store.debugReset();
      await store.reloadForTest();
      expect(store.current.presetId, 'flat');
      expect(store.current.enabled, isTrue);
      expect(store.current.customPresets.single.gains.first, 12);
    });
  });

  group('BookmarkStore', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('bookmark_test_');
    });
    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    AudioTrack track(String id) => AudioTrack(id: id, title: '标题 $id', source: '/tmp/$id.mp3');

    test('打点：备注清洗、负位置归零、按位置排序、持久化重载', () async {
      final store = BookmarkStore(directoryProvider: () async => dir);
      final a = await store.add(track('t1'), const Duration(seconds: 30), note: '  ${'长' * 100}  ');
      final b = await store.add(track('t1'), const Duration(seconds: -5));
      final c = await store.add(track('t1'), const Duration(seconds: 10), note: '进来');
      expect(a!.note.length, BookmarkStore.maxNoteLength);
      expect(b!.positionMs, 0);
      expect(c!.position, const Duration(seconds: 10));
      final list = store.forTrack('t1');
      expect(list.map((e) => e.positionMs).toList(), [0, 10000, 30000]);
      expect(store.forTrack('other'), isEmpty);

      final reloaded = BookmarkStore(directoryProvider: () async => dir);
      await reloaded.ensureLoaded();
      expect(reloaded.all.length, 3);
      expect(reloaded.forTrack('t1').map((e) => e.note).toList(), ['', '进来', a.note]);
      expect(File('${dir.path}/${BookmarkStore.fileName}').existsSync(), isTrue);
    });

    test('删除：存在返回 true 并持久化，重复删除 false', () async {
      final store = BookmarkStore(directoryProvider: () async => dir);
      final a = await store.add(track('t1'), const Duration(seconds: 1));
      expect(await store.remove(a!.id), isTrue);
      expect(store.all, isEmpty);
      expect(await store.remove(a.id), isFalse);
      final reloaded = BookmarkStore(directoryProvider: () async => dir);
      await reloaded.ensureLoaded();
      expect(reloaded.all, isEmpty);
    });

    test('上限 500 条：满后 add 返回 null', () async {
      final store = BookmarkStore(directoryProvider: () async => dir);
      await store.ensureLoaded();
      for (var i = 0; i < BookmarkStore.maxBookmarks; i++) {
        expect(await store.add(track('t$i'), Duration(milliseconds: i)), isNotNull);
      }
      expect(await store.add(track('t-over'), const Duration(seconds: 1)), isNull);
      expect(store.all.length, BookmarkStore.maxBookmarks);
    });

    test('损坏文件被忽略为空，clear 清空', () async {
      File('${dir.path}/${BookmarkStore.fileName}').writeAsStringSync('{not json');
      final store = BookmarkStore(directoryProvider: () async => dir);
      await store.ensureLoaded();
      expect(store.all, isEmpty);
      await store.add(track('t'), const Duration(seconds: 2));
      await store.clear();
      expect(store.all, isEmpty);
    });
  });

  group('ListeningStats', () {
    test('累计按日与小时桶、作品去重', () {
      final data = ListeningStatsData();
      final when = DateTime(2026, 12, 29, 22, 10);
      data.dailyMs['2026-12-29'] = 0;
      // 直接构造数据，验证聚合逻辑。
      final d = ListeningStatsData();
      d.dailyMs['2026-12-29'] = 60000;
      final buckets = List<int>.filled(24, 0);
      buckets[22] = 60000;
      d.heatMs['2026-12-29'] = buckets;
      d.trackIds.add('t1');
      expect(d.totalMs(), 60000);
      expect(d.heatMs[ListeningStatsData.dateKey(when)]![when.hour], 60000);
      expect(data.totalMs(), 0);
    });

    test('weekdayHourHeat：7×24、日期归到正确星期', () {
      final d = ListeningStatsData();
      // 2026-12-28 是周一，15 点；2026-12-30 是周三，9 点。
      d.heatMs['2026-12-28'] = List<int>.filled(24, 0)..[15] = 5000;
      d.heatMs['2026-12-30'] = List<int>.filled(24, 0)..[9] = 7000;
      d.heatMs['bad-key'] = List<int>.filled(24, 1);
      final heat = d.weekdayHourHeat();
      expect(heat.length, 7);
      expect(heat.every((r) => r.length == 24), isTrue);
      expect(heat[0][15], 5000);
      expect(heat[2][9], 7000);
      expect(heat[0][9], 0);
    });

    test('streakDays：当天不足 1 分钟从昨天数；低于阈值中断', () {
      final d = ListeningStatsData();
      final today = DateTime(2026, 12, 29);
      String k(int daysAgo) => ListeningStatsData.dateKey(today.subtract(Duration(days: daysAgo)));
      d.dailyMs[k(0)] = 1000; // 今天不足 1 分钟
      d.dailyMs[k(1)] = 60000;
      d.dailyMs[k(2)] = 120000;
      d.dailyMs[k(3)] = 59999;
      d.dailyMs[k(4)] = 600000;
      expect(d.streakDays(today), 2);
      d.dailyMs[k(0)] = 60000;
      expect(d.streakDays(today), 3);
    });

    test('fromJson 丢弃非法值、补齐 24 桶、截断多余桶', () {
      final d = ListeningStatsData.fromJson({
        'dailyMs': {'2026-12-29': 10, 'bad': -1, 3: 5},
        'heatMs': {'2026-12-29': [1, 2], 'x': 'no'},
        'trackIds': ['a', 1, 'b'],
      });
      expect(d.dailyMs, {'2026-12-29': 10});
      expect(d.heatMs['2026-12-29']!.length, 24);
      expect(d.heatMs['2026-12-29']!.sublist(0, 3), [1, 2, 0]);
      expect(d.heatMs.containsKey('x'), isFalse);
      expect(d.trackIds, {'a', 'b'});
      expect(ListeningStatsData.fromJson('junk').totalMs(), 0);
    });

    test('Store 落盘并可重载；recordNow 累计，flush 后文件存在', () async {
      final dir = await Directory.systemTemp.createTemp('stats_test_');
      addTearDown(() => dir.delete(recursive: true));
      final store = ListeningStatsStore(directoryProvider: () async => dir);
      final when = DateTime(2026, 12, 29, 8, 30);
      store.recordNow('t1', 1500, at: when);
      store.recordNow('t1', 500, at: when);
      store.recordNow('t1', 0, at: when);
      expect(store.data.dailyMs['2026-12-29'], 2000);
      expect(store.data.heatMs['2026-12-29']![8], 2000);
      expect(store.data.trackIds, {'t1'});
      await store.flush();
      final reloaded = ListeningStatsStore(directoryProvider: () async => dir);
      await reloaded.ensureLoaded();
      expect(reloaded.data.totalMs(), 2000);
      expect(reloaded.data.trackIds, {'t1'});
      await reloaded.clear();
      expect(reloaded.data.totalMs(), 0);
      reloaded.resetForTest();
    });
  });

  group('BlocklistStore', () {
    test('workKey：RJ 大写优先，否则标题去空白小写', () {
      expect(BlocklistStore.workKey(rjCode: ' rj0123 ', title: 'x'), 'rj:RJ0123');
      expect(BlocklistStore.workKey(title: '  Hello  '), 'title:hello');
    });

    test('作品/作者屏蔽、取消、落盘读写', () async {
      SharedPreferences.setMockInitialValues({});
      final store = BlocklistStore.instance;
      await store.ready;
      store.resetForTest();
      expect(store.isEmpty, isTrue);
      await store.blockWork(rjCode: 'RJ123');
      await store.blockWork(title: '某作品');
      await store.blockAuthor(' 社团A ');
      expect(store.isWorkBlocked(rjCode: 'rj123'), isTrue);
      expect(store.isWorkBlocked(title: ' 某作品 '), isTrue);
      expect(store.isWorkBlocked(title: '别的'), isFalse);
      expect(store.isAuthorBlocked('社团a'), isTrue);
      expect(store.isAuthorBlocked(null), isFalse);
      expect(await store.unblockWork('rj:RJ123'), isTrue);
      expect(await store.unblockWork('rj:RJ123'), isFalse);
      expect(await store.unblockAuthor('社团A'), isTrue);
      expect(store.isEmpty, isFalse);
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonDecode(prefs.getString('blocklist_v1') as String) as Map;
      expect((raw['works'] as Map).keys, ['title:某作品']);
      store.resetForTest();
    });

    test('hidesWork：命中作品键 / 社团 / CV 任一即隐藏', () {
      final store = BlocklistStore.instance;
      store.resetForTest();
      final w = Work(
        id: 1,
        rjCode: 'RJ555',
        title: '作品',
        circleName: '社团B',
        vasNames: ['CV甲'],
        rootPath: '/x',
        trackCount: 1,
        addedAt: DateTime(2026),
      );
      expect(store.hidesWork(w), isFalse);
      return store.blockAuthor('CV甲').then((_) {
        expect(store.hidesWork(w), isTrue);
        store.resetForTest();
      });
    });
  });
}
