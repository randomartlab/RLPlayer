import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/ref_audio_processor.dart';
import 'package:kiko_local/src/services/tts_backend.dart';
import 'package:kiko_local/src/services/tts_service.dart';
import 'package:kiko_local/src/services/tts_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// v1.18：TTS 参考音处理（F12/F13）、ZipVoice 后端（F06）、语种选择（F14）。
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);
  final FutureOr<ResponseBody> Function(RequestOptions options) handler;
  RequestOptions? last;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    last = options;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

/// 构造 WAV：segments 为 (毫秒, 幅值, 频率Hz)；幅值 0 即静音段。
Uint8List buildWav(
  List<(int, int, double)> segments, {
  int sampleRate = 16000,
  int channels = 1,
}) {
  final total = segments.fold<int>(0, (a, s) => a + sampleRate * s.$1 ~/ 1000);
  final pcm = Int16List(total * channels);
  var idx = 0;
  for (final (ms, amp, freq) in segments) {
    final n = sampleRate * ms ~/ 1000;
    for (var i = 0; i < n; i++) {
      final v = amp == 0
          ? 0
          : (amp * math.sin(2 * math.pi * freq * (idx + i) / sampleRate)).round();
      for (var c = 0; c < channels; c++) {
        pcm[(idx + i) * channels + c] = v;
      }
    }
    idx += n;
  }
  return WavPcm16.encode(
    pcm: Uint8List.view(pcm.buffer),
    sampleRate: sampleRate,
    channels: channels,
    bitsPerSample: 16,
  );
}

double rms(Uint8List wavBytes, int startMs, int endMs, {int sampleRate = 16000}) {
  final wav = WavPcm16.parse(wavBytes);
  final view = ByteData.sublistView(wav.pcm);
  final start = sampleRate * startMs ~/ 1000;
  final end = sampleRate * endMs ~/ 1000;
  var sum = 0.0;
  for (var i = start; i < end; i++) {
    final v = view.getInt16(i * 2, Endian.little).toDouble();
    sum += v * v;
  }
  return math.sqrt(sum / (end - start));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WavPcm16 解析', () {
    test('非 RIFF / 非 16-bit / 缺数据都被拒绝', () {
      expect(() => WavPcm16.parse(Uint8List(60)), throwsA(isA<FormatException>()));
      final wav = buildWav([(100, 5000, 440)]);
      final bad = Uint8List.fromList(wav);
      // 改 bitsPerSample（偏移 34）为 8
      bad[34] = 8;
      expect(() => WavPcm16.parse(bad), throwsA(isA<FormatException>()));
    });

    test('encoded durationMs 正确', () {
      final wav = buildWav([(250, 4000, 200), (250, 0, 0)]);
      final parsed = WavPcm16.parse(wav);
      expect(parsed.durationMs, 500);
      expect(parsed.sampleRate, 16000);
      expect(parsed.channels, 1);
    });
  });

  group('RefAudioProcessor 首尾静音裁剪 (F13)', () {
    test('只裁首尾，中间停顿保留', () {
      final wav = buildWav([
        (300, 0, 0),
        (400, 8000, 300),
        (300, 0, 0),
        (400, 8000, 300),
        (300, 0, 0),
      ]);
      expect(WavPcm16.parse(wav).durationMs, 1700);
      final res = RefAudioProcessor.process(wav, trimSilence: true);
      // 起点 ≈ 300ms − 20ms 余量；终点 ≈ 1100ms + 20ms 余量。
      expect(res.durationMsBefore, 1700);
      expect(res.durationMsAfter, inInclusiveRange(1100, 1160));
      expect(res.trimmed, isTrue);
      // 中间 300ms 停顿仍在：裁剪后起点在 ~280ms 处，第一段朗读 20..420ms，
      // 让出的 420..720ms 应是静音。
      final parsed = WavPcm16.parse(res.wav);
      final view = ByteData.sublistView(parsed.pcm);
      final gapStart = 16000 * 440 ~/ 1000;
      final gapEnd = 16000 * 700 ~/ 1000;
      var peakGap = 0;
      for (var i = gapStart; i < gapEnd; i++) {
        peakGap = math.max(peakGap, view.getInt16(i * 2, Endian.little).abs());
      }
      expect(peakGap, lessThan(200));
    });

    test('默认关闭时不改动音频字节', () {
      final wav = buildWav([(200, 0, 0), (300, 6000, 500), (200, 0, 0)]);
      final res = RefAudioProcessor.process(wav);
      expect(res.durationMsAfter, res.durationMsBefore);
      expect(res.trimmed, isFalse);
      expect(res.denoised, isFalse);
      expect(ResampleCompare.equal(res.wav, wav), isTrue);
    });

    test('全静音文件不被裁成空', () {
      final wav = buildWav([(400, 0, 0)]);
      final res = RefAudioProcessor.process(wav, trimSilence: true);
      expect(res.durationMsAfter, 400);
    });
  });

  group('RefAudioProcessor 谱减降噪 (F13)', () {
    test('白噪声底噪被压低，长度不变，无溢出', () {
      const n = 16000; // 1s
      final rnd = math.Random(42);
      final pcm = Int16List(n);
      for (var i = 0; i < n; i++) {
        final noise = (rnd.nextDouble() * 2 - 1) * 1500;
        final tone = i >= 9600 && i < 12800
            ? 7000 * math.sin(2 * math.pi * 440 * i / 16000)
            : 0.0;
        pcm[i] = (noise + tone).round().clamp(-32768, 32767);
      }
      final wav = WavPcm16.encode(
        pcm: Uint8List.view(pcm.buffer),
        sampleRate: 16000,
        channels: 1,
        bitsPerSample: 16,
      );
      final res = RefAudioProcessor.process(wav, denoise: true);
      expect(res.denoised, isTrue);
      expect(res.durationMsAfter, res.durationMsBefore);
      // 纯噪声段（100..400ms，落在稳定重叠区）RMS 应明显降低。
      final before = rms(wav, 100, 400);
      final after = rms(res.wav, 100, 400);
      expect(after, lessThan(before * 0.6));
      // 有声段能量保持（不能被一刀切静音）。
      final toneAfter = rms(res.wav, 620, 780);
      expect(toneAfter, greaterThan(3000));
    });

    test('立体声双声道各自处理，长度不变', () {
      final wav = buildWav([(200, 5000, 300), (200, 0, 0)], channels: 2);
      final res = RefAudioProcessor.process(wav, denoise: true, trimSilence: true);
      final parsed = WavPcm16.parse(res.wav);
      expect(parsed.channels, 2);
      expect(parsed.pcm.length % 4, 0);
    });
  });

  group('ZipVoiceBackend (F06)', () {
    test('能力位：referenceText + languagePicker', () {
      final b = TtsBackendRegistry.create(TtsBackendRegistry.zipvoice);
      expect(b.id, TtsBackendRegistry.zipvoice);
      expect(b.capabilities.referenceText, isTrue);
      expect(b.capabilities.languagePicker, isTrue);
      expect(b.capabilities.localModel, isFalse);
    });

    test('缺参考文本或参考音直接拒绝，不发请求', () async {
      var called = false;
      final dio = Dio()..httpClientAdapter = _FakeAdapter((o) {
        called = true;
        return ResponseBody.fromBytes([1, 2, 3], 200);
      });
      final b = ZipVoiceBackend(dio: dio);
      await expectLater(b.synthesize('你好'), throwsA(isA<TtsBackendException>()));
      await expectLater(
        b.synthesize('你好', options: TtsSynthesisOptions(referenceText: '参考')),
        throwsA(isA<TtsBackendException>()),
      );
      expect(called, isFalse);
    });

    test('请求体携带 ref_text / language / base64 参考音，返回音频字节', () async {
      final adapter = _FakeAdapter((o) {
        return ResponseBody.fromBytes(utf8.encode('RIFFfakewav'), 200);
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final ref = Uint8List.fromList([82, 73, 70, 70, 9, 8]);
      final out = await ZipVoiceBackend(
        baseUrl: '127.0.0.1:9000/',
        dio: dio,
      ).synthesize(
        ' 你好 ',
        options: TtsSynthesisOptions(
          referenceText: '参考文本',
          referenceAudioWav: ref,
          language: 'en',
        ),
      );
      expect(utf8.decode(out), 'RIFFfakewav');
      final data = adapter.last!.data as Map;
      expect(data['text'], '你好');
      expect(data['ref_text'], '参考文本');
      expect(data['language'], 'en');
      expect(data['ref_audio_wav_base64'], base64Encode(ref));
      expect(adapter.last!.uri.toString(), 'http://127.0.0.1:9000/tts');
    });

    test('非 2xx 与 JSON 错误体被识别为失败', () async {
      final dio500 = Dio()
        ..httpClientAdapter = _FakeAdapter((o) => ResponseBody.fromString('err', 500));
      await expectLater(
        ZipVoiceBackend(dio: dio500).synthesize(
          'x',
          options: TtsSynthesisOptions(referenceText: 'r', referenceAudioWav: Uint8List(2)),
        ),
        throwsA(isA<TtsBackendException>()),
      );
      final dioJson = Dio()
        ..httpClientAdapter = _FakeAdapter(
          (o) => ResponseBody.fromBytes(utf8.encode('{"detail":"bad"}'), 200),
        );
      await expectLater(
        ZipVoiceBackend(dio: dioJson).synthesize(
          'x',
          options: TtsSynthesisOptions(referenceText: 'r', referenceAudioWav: Uint8List(2)),
        ),
        throwsA(isA<TtsBackendException>()),
      );
    });

    test('probe：2xx 就绪，非 2xx 不可达', () async {
      final ok = ZipVoiceBackend(
        dio: Dio()..httpClientAdapter = _FakeAdapter((o) => ResponseBody.fromString('ok', 200)),
      );
      expect((await ok.probe()).status, TtsBackendStatus.ready);
      final bad = ZipVoiceBackend(
        dio: Dio()..httpClientAdapter = _FakeAdapter((o) => ResponseBody.fromString('no', 503)),
      );
      expect((await bad.probe()).status, TtsBackendStatus.unreachable);
    });

    test('normalizeBaseUrl 规则', () {
      expect(ZipVoiceBackend.normalizeBaseUrl(''), ZipVoiceBackend.defaultBaseUrl);
      expect(ZipVoiceBackend.normalizeBaseUrl(' 127.0.0.1:8766///'), 'http://127.0.0.1:8766');
    });
  });

  group('TtsSettings v1.18 字段', () {
    test('默认值：ZipVoice 地址、无参考音、降噪与裁剪默认关、语种自动', () {
      const s = TtsSettings();
      expect(s.zipVoiceUrl, ZipVoiceBackend.defaultBaseUrl);
      expect(s.refAudioPath, '');
      expect(s.refText, '');
      expect(s.refDenoise, isFalse);
      expect(s.refTrimSilence, isFalse);
      expect(s.language, 'auto');
      expect(s.hasReference, isFalse);
      expect(s.languageLabel, '自动（推荐）');
    });

    test('Store 持久化 ZipVoice 地址、参考音、开关、语种；非法值回落', () async {
      SharedPreferences.setMockInitialValues({
        'tts_backend_id': 'zipvoice',
        'tts_zipvoice_url': 'http://10.0.0.2:8766/',
        'tts_ref_audio_path': ' /tmp/ref.wav ',
        'tts_ref_text': '参考文本',
        'tts_ref_denoise': true,
        'tts_ref_trim_silence': true,
        'tts_language': 'ja',
      });
      final store = TtsSettingsStore.instance;
      store.debugReset();
      await store.reloadForTest();
      expect(store.current.backendId, 'zipvoice');
      expect(store.current.zipVoiceUrl, 'http://10.0.0.2:8766');
      expect(store.current.refAudioPath, '/tmp/ref.wav');
      expect(store.current.refText, '参考文本');
      expect(store.current.refDenoise, isTrue);
      expect(store.current.refTrimSilence, isTrue);
      expect(store.current.language, 'ja');
      await store.setLanguage('klingon');
      expect(store.current.language, 'auto');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('tts_backend_id'), 'zipvoice');
      expect(prefs.getBool('tts_ref_denoise'), isTrue);
    });
  });

  group('TtsService 使用参考音选项', () {
    test('ZipVoice 路线：读文件、按开关处理并随请求发送', () async {
      final dir = await Directory.systemTemp.createTemp('rlplayer_v118_');
      addTearDown(() => dir.delete(recursive: true));
      final refFile = File('${dir.path}/ref.wav');
      await refFile.writeAsBytes(
        buildWav([(300, 0, 0), (400, 7000, 300), (300, 0, 0)]),
      );
      final adapter = _FakeAdapter((o) => ResponseBody.fromBytes(utf8.encode('RIFFout'), 200));
      final dio = Dio()..httpClientAdapter = adapter;
      final settings = TtsSettings(
        backendId: TtsBackendRegistry.zipvoice,
        refAudioPath: refFile.path,
        refText: 'こんにちは',
        refTrimSilence: true,
        refDenoise: false,
        language: 'ja',
      );
      final service = TtsService(
        settings: settings,
        backend: ZipVoiceBackend(dio: dio),
      );
      service.applySettings(settings);
      final out = await service.synthesize('你好');
      expect(utf8.decode(out), 'RIFFout');
      final data = adapter.last!.data as Map;
      expect(data['ref_text'], 'こんにちは');
      expect(data['language'], 'ja');
      final sentWav = base64Decode(data['ref_audio_wav_base64'] as String);
      // 首尾裁剪生效：900ms → ~440ms。
      final duration = WavPcm16.parse(sentWav).durationMs;
      expect(duration, lessThan(560));
      expect(service.status, TtsBackendStatus.ready);
    });

    test('参考音文件缺失时报错，不调用后端', () async {
      var called = false;
      final dio = Dio()
        ..httpClientAdapter = _FakeAdapter((o) {
          called = true;
          return ResponseBody.fromBytes([1], 200);
        });
      const settings = TtsSettings(
        backendId: TtsBackendRegistry.zipvoice,
        refAudioPath: '/definitely/not/exist/ref.wav',
        refText: '参考',
      );
      final service = TtsService(
        settings: settings,
        backend: ZipVoiceBackend(dio: dio),
      );
      service.applySettings(settings);
      await expectLater(service.synthesize('你好'), throwsA(isA<TtsBackendException>()));
      expect(called, isFalse);
      expect(service.lastError, contains('参考音'));
    });

    test('VoiceBag 路线不读参考音文件（音色归 VoiceBag）', () async {
      final adapter = _FakeAdapter((o) => ResponseBody.fromBytes(utf8.encode('RIFFvb'), 200));
      final dio = Dio()..httpClientAdapter = adapter;
      const settings = TtsSettings(
        refAudioPath: '/definitely/not/exist/ref.wav',
        refText: '参考',
      );
      final service = TtsService(settings: settings, backend: VoiceBagBackend(dio: dio));
      service.applySettings(settings);
      final out = await service.synthesize('你好');
      expect(utf8.decode(out), 'RIFFvb');
      expect((adapter.last!.data as Map).containsKey('ref_text'), isFalse);
    });
  });
}

class ResampleCompare {
  static bool equal(Uint8List a, Uint8List b) {
    final wa = WavPcm16.parse(a);
    final wb = WavPcm16.parse(b);
    if (wa.pcm.length != wb.pcm.length) return false;
    for (var i = 0; i < wa.pcm.length; i++) {
      if (wa.pcm[i] != wb.pcm[i]) return false;
    }
    return true;
  }
}
