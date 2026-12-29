import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/backup_service.dart';
import 'package:kiko_local/src/services/cache_policy.dart';
import 'package:kiko_local/src/services/privacy_mode.dart';
import 'package:kiko_local/src/services/tts_backend.dart';
import 'package:kiko_local/src/services/tts_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// v1.16 新增服务的纯逻辑测试：TTS 后端/设置、备份编解码、封面缓存清理、
/// 隐私伪装自定义标题/作者/专辑。
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);
  final FutureOr<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => handler(options);

  @override
  void close({bool force = false}) {}
}

Uint8List _wav() => Uint8List.fromList([
  ...ascii.encode('RIFF'),
  0x24, 0, 0, 0,
  ...ascii.encode('WAVEfmt '),
  ...List<int>.filled(24, 0),
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TtsSettings', () {
    test('默认值对齐竞品页：VoiceBag、压低 90%、默认本机地址', () {
      const s = TtsSettings();
      expect(s.backendId, TtsBackendRegistry.voicebag);
      expect(s.duckPercent, 90);
      expect(s.duckFactor, closeTo(0.1, 1e-9));
      expect(s.voiceBagUrl, VoiceBagBackend.defaultBaseUrl);
    });

    test('duckFactor：0% 不压低=1.0，100% 静音=0.0，越界被夹住', () {
      expect(const TtsSettings(duckLevel: 0.0).duckFactor, 1.0);
      expect(const TtsSettings(duckLevel: 1.0).duckFactor, 0.0);
      expect(const TtsSettings(duckLevel: 2.0).duckFactor, 0.0);
      expect(const TtsSettings(duckLevel: -1.0).duckFactor, 1.0);
    });

    test('Store 读取已存值：有效后端、夹紧压低值、去尾斜杠地址', () async {
      SharedPreferences.setMockInitialValues({
        'tts_backend_id': 'voicebag',
        'tts_duck_level': 0.55,
        'tts_voicebag_url': 'http://192.168.1.9:8765',
      });
      final store = TtsSettingsStore.instance;
      store.debugReset();
      await store.reloadForTest();
      expect(store.current.backendId, 'voicebag');
      expect(store.current.duckPercent, 55);
      expect(store.current.voiceBagUrl, 'http://192.168.1.9:8765');
    });

    test('Store 忽略非 VoiceBag 的已存后端，回落 voicebag', () async {
      SharedPreferences.setMockInitialValues({'tts_backend_id': 'pokka'});
      final store = TtsSettingsStore.instance;
      store.debugReset();
      await store.reloadForTest();
      expect(store.current.backendId, 'voicebag');
    });

    test('setDuckLevel 夹到 0..1 并落盘', () async {
      SharedPreferences.setMockInitialValues({});
      final store = TtsSettingsStore.instance;
      store.debugReset();
      await store.reloadForTest();
      await store.setDuckLevel(1.7);
      expect(store.current.duckLevel, 1.0);
      await store.setDuckLevel(-0.2);
      expect(store.current.duckLevel, 0.0);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble('tts_duck_level'), 0.0);
    });

    test('setVoiceBagUrl 规范化空串/无协议/多斜杠', () async {
      SharedPreferences.setMockInitialValues({});
      final store = TtsSettingsStore.instance;
      store.debugReset();
      await store.reloadForTest();
      await store.setVoiceBagUrl('   ');
      expect(store.current.voiceBagUrl, VoiceBagBackend.defaultBaseUrl);
      await store.setVoiceBagUrl('192.168.1.9:8765///');
      expect(store.current.voiceBagUrl, 'http://192.168.1.9:8765');
    });
  });

  group('VoiceBagBackend', () {
    test('normalizeBaseUrl 规则', () {
      expect(VoiceBagBackend.normalizeBaseUrl(''), VoiceBagBackend.defaultBaseUrl);
      expect(VoiceBagBackend.normalizeBaseUrl('http://127.0.0.1:8765/'), 'http://127.0.0.1:8765');
      expect(VoiceBagBackend.normalizeBaseUrl('localhost:8765'), 'http://localhost:8765');
      expect(VoiceBagBackend.normalizeBaseUrl('https://host/x/'), 'https://host/x');
    });

    test('probe：2xx → ready 并请求 /health', () async {
      late String path;
      final dio = Dio()..httpClientAdapter = _FakeAdapter((o) {
        path = o.path;
        return ResponseBody.fromString('{"ok":true}', 200);
      });
      final backend = VoiceBagBackend(dio: dio);
      final health = await backend.probe();
      expect(path, '${VoiceBagBackend.defaultBaseUrl}/health');
      expect(health.status, TtsBackendStatus.ready);
    });

    test('probe：非 2xx → unreachable 带状态码', () async {
      final dio = Dio()..httpClientAdapter = _FakeAdapter((o) => ResponseBody.fromString('', 503));
      final health = await VoiceBagBackend(dio: dio).probe();
      expect(health.status, TtsBackendStatus.unreachable);
      expect(health.detail, contains('503'));
    });

    test('probe：连接异常 → unreachable 不抛', () async {
      final dio = Dio()..httpClientAdapter = _FakeAdapter((o) {
        throw DioException.connectionError(requestOptions: o, reason: 'connection refused');
      });
      final health = await VoiceBagBackend(dio: dio).probe();
      expect(health.status, TtsBackendStatus.unreachable);
      expect(health.detail, isNotNull);
    });

    test('synthesize：POST /tts 带 text+format，返回 WAV 字节', () async {
      RequestOptions? captured;
      final dio = Dio()
        ..httpClientAdapter = _FakeAdapter((o) {
          captured = o;
          return ResponseBody.fromBytes(_wav(), 200);
        });
      final audio = await VoiceBagBackend(dio: dio).synthesize('  你好  ');
      expect(captured!.path, '${VoiceBagBackend.defaultBaseUrl}/tts');
      expect(captured!.data, {'text': '你好', 'format': 'wav'});
      expect(audio.sublist(0, 4), ascii.encode('RIFF'));
    });

    test('synthesize：空文本直接拒绝', () async {
      final dio = Dio()..httpClientAdapter = _FakeAdapter((o) => ResponseBody.fromBytes(_wav(), 200));
      await expectLater(
        VoiceBagBackend(dio: dio).synthesize('   '),
        throwsA(isA<TtsBackendException>()),
      );
    });

    test('synthesize：非 2xx 抛异常', () async {
      final dio = Dio()..httpClientAdapter = _FakeAdapter((o) => ResponseBody.fromString('', 500));
      await expectLater(
        VoiceBagBackend(dio: dio).synthesize('你好'),
        throwsA(isA<TtsBackendException>()),
      );
    });

    test('synthesize：200 但返回 JSON 错误体 → 不当音频', () async {
      final dio = Dio()
        ..httpClientAdapter = _FakeAdapter((o) => ResponseBody.fromString('{"error":"no model"}', 200));
      await expectLater(
        VoiceBagBackend(dio: dio).synthesize('你好'),
        throwsA(isA<TtsBackendException>()),
      );
    });

    test('synthesize：空字节 → 抛异常', () async {
      final dio = Dio()
        ..httpClientAdapter = _FakeAdapter((o) => ResponseBody.fromBytes(Uint8List(0), 200));
      await expectLater(
        VoiceBagBackend(dio: dio).synthesize('你好'),
        throwsA(isA<TtsBackendException>()),
      );
    });

    test('synthesize：连接异常包装成 TtsBackendException', () async {
      final dio = Dio()..httpClientAdapter = _FakeAdapter((o) {
        throw DioException.connectionError(requestOptions: o, reason: 'refused');
      });
      await expectLater(
        VoiceBagBackend(dio: dio).synthesize('你好'),
        throwsA(isA<TtsBackendException>()),
      );
    });

    test('Registry：VoiceBag 与 ZipVoice 启用，未知 id 回落 VoiceBag', () {
      final enabled = TtsBackendRegistry.kinds.where((k) => k.enabled).map((k) => k.id).toList();
      expect(enabled, ['voicebag', 'zipvoice']);
      final b = TtsBackendRegistry.create('does-not-exist');
      expect(b.id, 'voicebag');
      expect(b.capabilities.referenceAudio, isTrue);
      expect(b.capabilities.languagePicker, isFalse);
      expect(b.capabilities.localModel, isFalse);
    });
  });

  group('BackupService 编码', () {
    Uint8List buildBytes(Map<String, dynamic> payload, {int versionByteTamper = 0}) {
      final raw = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
      final digest = sha256.convert(raw).bytes;
      final gz = Uint8List.fromList(gzip.encode(raw));
      return Uint8List.fromList([
        ...ascii.encode(BackupService.magic),
        ...digest,
        ...gz,
      ]);
    }

    Map<String, dynamic> good({int version = 1}) => {
      'format': 'rlplayer-backup',
      'version': version,
      'exportedAt': '2026-12-29T00:00:00.000',
      'prefs': {'tts_duck_level': 0.9, 'pref_resume_prompt': true, 'theme': 'dark'},
    };

    test('合法备份可解码并读到 prefs', () {
      final m = BackupService.decodeBackupBytes(buildBytes(good()));
      expect(m['format'], 'rlplayer-backup');
      expect((m['prefs'] as Map)['theme'], 'dark');
    });

    test('魔数不符被拒', () {
      final b = buildBytes(good());
      b[0] = 0x58;
      expect(
        () => BackupService.decodeBackupBytes(b),
        throwsA(isA<BackupException>()),
      );
    });

    test('文件过短被拒', () {
      expect(
        () => BackupService.decodeBackupBytes(Uint8List.fromList([1, 2, 3])),
        throwsA(isA<BackupException>()),
      );
    });

    test('篡改摘要后 SHA-256 校验失败', () {
      final b = buildBytes(good());
      b[10] ^= 0xFF;
      expect(
        () => BackupService.decodeBackupBytes(b),
        throwsA(isA<BackupException>()),
      );
    });

    test('gzip 载荷损坏被拒', () {
      final b = buildBytes(good());
      // 改坏 gzip 载荷中段：要么解压失败，要么解出后摘要不符，都必须是 BackupException。
      final corrupted = Uint8List.fromList(b);
      corrupted[corrupted.length ~/ 2] ^= 0xFF;
      expect(
        () => BackupService.decodeBackupBytes(corrupted),
        throwsA(isA<BackupException>()),
      );
    });

    test('format 不符被拒', () {
      final p = good()..['format'] = 'neiro';
      expect(
        () => BackupService.decodeBackupBytes(buildBytes(p)),
        throwsA(isA<BackupException>()),
      );
    });

    test('更高版本被拒并提示升级', () {
      expect(
        () => BackupService.decodeBackupBytes(buildBytes(good(version: 2))),
        throwsA(isA<BackupException>()),
      );
    });

    test('凭据类键不导出：token/secret/password/cookie/credential/auth 大小写不敏感', () {
      for (final k in ['api_token', 'CLIENT_SECRET', 'password_hash', 'sessionCookie', 'credential', 'authHeader']) {
        expect(BackupService.isSensitiveKey(k), isTrue, reason: k);
      }
      for (final k in ['tts_duck_level', 'pref_resume_prompt', 'privacy_custom_title', 'cache_cover_max_mb']) {
        expect(BackupService.isSensitiveKey(k), isFalse, reason: k);
      }
    });
  });

  group('CachePolicyStore 清理', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('cache_policy_test_');
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    Future<File> writeFile(String name, int bytes, DateTime mtime) async {
      final f = File('${dir.path}/$name');
      await f.writeAsBytes(List<int>.filled(bytes, 1));
      await f.setLastModified(mtime);
      return f;
    }

    test('目录不存在 → 零清理', () async {
      final missing = Directory('${dir.path}/nope');
      final r = await CachePolicyStore.pruneCoverCache(maxMb: 10, retentionDays: 7, directory: missing);
      expect(r.removedFiles, 0);
      expect(r.remainingBytes, 0);
    });

    test('超过保留期的文件先删，未超期的保留', () async {
      final now = DateTime.now();
      await writeFile('old.img', 1000, now.subtract(const Duration(days: 40)));
      final fresh = await writeFile('fresh.img', 1000, now.subtract(const Duration(days: 2)));
      final r = await CachePolicyStore.pruneCoverCache(maxMb: 0, retentionDays: 30, directory: dir);
      expect(r.removedFiles, 1);
      expect(r.freedBytes, 1000);
      expect(r.remainingBytes, 1000);
      expect(await fresh.exists(), isTrue);
    });

    test('未超期但超容量 → 从最旧开始删到不超', () async {
      final now = DateTime.now();
      final f1 = await writeFile('a.img', 600 * 1024, now.subtract(const Duration(minutes: 30)));
      final f2 = await writeFile('b.img', 600 * 1024, now.subtract(const Duration(minutes: 20)));
      final f3 = await writeFile('c.img', 600 * 1024, now.subtract(const Duration(minutes: 10)));
      // 上限 1MB，三份共 1.8MB → 删最旧的 a、b 后剩 600KB ≤ 1MB。
      final r = await CachePolicyStore.pruneCoverCache(maxMb: 1, retentionDays: 0, directory: dir);
      expect(r.removedFiles, 2);
      expect(await f1.exists(), isFalse);
      expect(await f2.exists(), isFalse);
      expect(await f3.exists(), isTrue);
      expect(r.remainingBytes, 600 * 1024);
      expect(r.freedBytes, 1200 * 1024);
    });

    test('保留期 0 与上限 0 = 不删任何文件', () async {
      final now = DateTime.now();
      await writeFile('a.img', 1024 * 1024, now.subtract(const Duration(days: 999)));
      final r = await CachePolicyStore.pruneCoverCache(maxMb: 0, retentionDays: 0, directory: dir);
      expect(r.removedFiles, 0);
      expect(await File('${dir.path}/a.img').exists(), isTrue);
    });
  });

  group('隐私伪装自定义标题/作者/专辑', () {
    const on = PrivacyModeSettings(enabled: true, blurCover: true, maskTitle: true);
    test('总开关关闭时 override 一律 null', () {
      const off = PrivacyModeSettings(enabled: false, maskTitle: true, customArtist: 'X');
      expect(off.artistOverride(), isNull);
      expect(off.albumOverride(), isNull);
      expect(off.titleOverride(), isNull);
    });
    test('不替换标题时 artistOverride 为 null；替换时用自定义名或空串隐去', () {
      const keepTitle = PrivacyModeSettings(enabled: true, maskTitle: false, customArtist: 'X');
      expect(keepTitle.artistOverride(), isNull);
      expect(on.artistOverride(), '');
      const hide = PrivacyModeSettings(enabled: true, maskTitle: true, customArtist: '播客');
      expect(hide.artistOverride(), '播客');
      const hideEmpty = PrivacyModeSettings(enabled: true, maskTitle: true);
      expect(hideEmpty.artistOverride(), '');
    });
    test('albumOverride 空串视为未设置（返回 null）', () {
      expect(on.albumOverride(), isNull);
      const withAlbum = PrivacyModeSettings(enabled: true, maskTitle: true, customAlbum: '私人电台');
      expect(withAlbum.albumOverride(), '私人电台');
    });
  });
}
