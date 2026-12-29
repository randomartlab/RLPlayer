import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// 配音后端连通状态（对应竞品页「模型已就绪」一行在 HTTP 路线下的语义）。
enum TtsBackendStatus { unknown, probing, ready, unreachable }

/// 一次连通性探测的结果。
class TtsHealth {
  const TtsHealth(this.status, {this.detail});

  final TtsBackendStatus status;
  final String? detail;

  bool get isReady => status == TtsBackendStatus.ready;
}

/// 配音后端抛出的可读错误。
class TtsBackendException implements Exception {
  const TtsBackendException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 配音后端能力位（设置页按它条件渲染，F15）。
class TtsBackendCapabilities {
  const TtsBackendCapabilities({
    this.localModel = false,
    this.referenceAudio = false,
    this.languagePicker = false,
    this.streaming = false,
    this.referenceText = false,
  });

  /// 是否要求「参考音 + 逐字参考文本」（ZipVoice 路线）。为 true 时设置页
  /// 启用参考音选择/试听、降噪、首尾静音裁剪与语种选择（F06/F12/F13/F14）。
  final bool referenceText;

  /// 是否在工作进程内自带模型（端侧）。
  final bool localModel;

  /// 是否用参考音克隆音色。
  final bool referenceAudio;

  /// 是否暴露语种选择器。
  final bool languagePicker;

  /// 是否流式返回 PCM。
  final bool streaming;
}

/// 一次合成请求的可选参数（参考音路线使用）。
class TtsSynthesisOptions {
  const TtsSynthesisOptions({
    this.referenceText,
    this.referenceAudioWav,
    this.language = 'auto',
  });

  /// 与参考音逐字一致的参考文本。
  final String? referenceText;

  /// 已按 F12/F13 预处理过的参考音（WAV PCM16 字节）。
  final Uint8List? referenceAudioWav;

  /// 语种代码：auto / zh / en / ja。
  final String language;
}

/// 配音后端抽象（F02）：设置页只认接口，不认具体实现。
///
/// 已注册：[VoiceBagBackend]（本机 HTTP）、[ZipVoiceBackend]（自建 HTTP 兜底）。
/// Pokka Mini 端侧只保留枚举位与说明（缺端侧推理引擎与模型，见 plans/019）。
abstract class TtsBackend {
  String get id;
  String get displayName;
  String get description;
  TtsBackendCapabilities get capabilities;

  /// 连通 / 就绪探测。
  Future<TtsHealth> probe();

  /// 合成一段文本，返回音频字节（WAV/MP3 等由后端决定）。
  Future<Uint8List> synthesize(
    String text, {
    Duration? timeout,
    TtsSynthesisOptions? options,
  });
}

/// VoiceBag（本机 HTTP，Qwen3-TTS）后端。
///
/// 约定（可按后端实际版本调整）：`GET {baseUrl}/health` 返回 2xx 即就绪；
/// `POST {baseUrl}/tts` 请求体 `{"text": "...", "format": "wav"}`，
/// 响应体为音频字节。模型与音色由同机 VoiceBag App 管理，本应用不打包模型。
class VoiceBagBackend implements TtsBackend {
  VoiceBagBackend({String? baseUrl, Dio? dio})
    : baseUrl = normalizeBaseUrl(baseUrl ?? defaultBaseUrl),
      _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 3),
              receiveTimeout: const Duration(seconds: 30),
              validateStatus: (_) => true,
              responseType: ResponseType.bytes,
            ),
          );

  static const String defaultBaseUrl = 'http://127.0.0.1:8765';
  static const int maxAudioBytes = 32 * 1024 * 1024;

  final String baseUrl;
  final Dio _dio;

  @override
  String get id => 'voicebag';

  @override
  String get displayName => 'VoiceBag（本机 HTTP，Qwen3-TTS）';

  @override
  String get description =>
      '调用同机 VoiceBag App 的本机 HTTP 接口；模型与音色由 VoiceBag 管理，'
      '本应用不打包模型，需 VoiceBag 正在运行并开启本地 API。';

  @override
  TtsBackendCapabilities get capabilities => const TtsBackendCapabilities(
    localModel: false,
    referenceAudio: true,
    languagePicker: false,
    streaming: false,
  );

  /// 统一 base URL：去尾斜杠；空串回落默认地址。
  static String normalizeBaseUrl(String raw) {
    var value = raw.trim();
    if (value.isEmpty) return defaultBaseUrl;
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    if (!value.startsWith('http://') && !value.startsWith('https://')) {
      value = 'http://$value';
    }
    return value;
  }

  @override
  Future<TtsHealth> probe() async {
    try {
      final response = await _dio.get<dynamic>(
        '$baseUrl/health',
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 3),
          validateStatus: (_) => true,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return const TtsHealth(TtsBackendStatus.ready, detail: '已连接');
      }
      return TtsHealth(
        TtsBackendStatus.unreachable,
        detail: 'VoiceBag 返回 HTTP $code',
      );
    } on DioException catch (e) {
      return TtsHealth(
        TtsBackendStatus.unreachable,
        detail: _describe(e),
      );
    } catch (e) {
      return TtsHealth(TtsBackendStatus.unreachable, detail: '$e');
    }
  }

  @override
  Future<Uint8List> synthesize(
    String text, {
    Duration? timeout,
    TtsSynthesisOptions? options,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw const TtsBackendException('没有可朗读的文本');
    }
    try {
      final response = await _dio.post<dynamic>(
        '$baseUrl/tts',
        data: {'text': trimmed, 'format': 'wav'},
        options: Options(
          responseType: ResponseType.bytes,
          headers: {'Accept': 'audio/*'},
          receiveTimeout: timeout ?? const Duration(seconds: 20),
          sendTimeout: const Duration(seconds: 5),
          validateStatus: (_) => true,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code < 200 || code >= 300) {
        throw TtsBackendException('VoiceBag 合成失败（HTTP $code）');
      }
      final data = response.data;
      final bytes = data is Uint8List
          ? data
          : data is List<int>
          ? Uint8List.fromList(data)
          : null;
      if (bytes == null || bytes.isEmpty) {
        throw const TtsBackendException('VoiceBag 返回了空音频');
      }
      if (bytes.length > maxAudioBytes) {
        throw const TtsBackendException('VoiceBag 返回的音频过大');
      }
      // 后端犯错时可能回 200 + JSON 错误体：按首字节不是 RIFF/ID3/帧头就拒绝。
      if (_looksLikeText(bytes)) {
        throw const TtsBackendException('VoiceBag 返回的不是音频数据');
      }
      return bytes;
    } on TtsBackendException {
      rethrow;
    } on DioException catch (e) {
      throw TtsBackendException('VoiceBag 不可用：${_describe(e)}');
    } catch (e) {
      throw TtsBackendException('VoiceBag 合成异常：$e');
    }
  }

  static bool _looksLikeText(Uint8List b) {
    final first = b.first;
    // '{' 或 '[' 开头视为 JSON 错误体（WAV 以 RIFF 开头，MP3 为 ID3/帧同步）。
    return first == 0x7B || first == 0x5B;
  }

  static String _describe(DioException e) {
    return switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => '连接 VoiceBag 超时',
      DioExceptionType.connectionError => '连不上 VoiceBag（请确认它已运行并开启本地 API）',
      _ => e.message ?? '网络错误',
    };
  }
}

/// 后端注册表：v1.16 只挂 VoiceBag，其余是未启用的枚举占位（F02/F06/F15）。
class TtsBackendRegistry {
  static const String voicebag = 'voicebag';
  static const String pokka = 'pokka';
  static const String zipvoice = 'zipvoice';

  static const List<({String id, String name, String note, bool enabled})>
  kinds = [
    (
      id: voicebag,
      name: 'VoiceBag（本机 HTTP，Qwen3-TTS）',
      note: '调用同机 VoiceBag App 的本机 HTTP 接口；模型与音色由 VoiceBag 管理。',
      enabled: true,
    ),
    (
      id: pokka,
      name: 'Pokka Mini（端内本地）',
      note: '暂未提供：缺端侧推理引擎（NDK+Rust）与约 145MB 模型资产，不随包分发。',
      enabled: false,
    ),
    (
      id: zipvoice,
      name: '标准 ZipVoice（兜底预案，本机或 LAN HTTP）',
      note: '需要与参考音逐字匹配的参考文本；在下方填写 ZipVoice 服务地址、参考音 WAV 与参考文本后启用。',
      enabled: true,
    ),
  ];

  /// 可持久化/可选择的已启用后端 id。
  static List<String> get enabledIds =>
      kinds.where((k) => k.enabled).map((k) => k.id).toList(growable: false);

  static TtsBackend create(
    String id, {
    String? baseUrl,
    String? zipVoiceUrl,
    Dio? dio,
  }) {
    // 未启用或未知的选择一律回落到 VoiceBag，避免设置被改坏后没有后端。
    if (id == zipvoice) {
      return ZipVoiceBackend(baseUrl: zipVoiceUrl, dio: dio);
    }
    return VoiceBagBackend(baseUrl: baseUrl, dio: dio);
  }
}

/// ZipVoice（F06 兜底）HTTP 后端。
///
/// 约定（可按自建服务调整）：
/// - `GET {baseUrl}/health` 2xx 即就绪；
/// - `POST {baseUrl}/tts` JSON：
///   `{"text": "...", "format": "wav", "ref_text": "...", "language": "auto",
///     "ref_audio_wav_base64": "<参考音 WAV（已按 F12/F13 预处理）>"}`，
///   响应体为音频字节。
/// 参考文本是 ZipVoice 的硬前提：缺失时直接报错，不静默退回 VoiceBag。
class ZipVoiceBackend implements TtsBackend {
  ZipVoiceBackend({String? baseUrl, Dio? dio})
    : baseUrl = normalizeBaseUrl(baseUrl ?? defaultBaseUrl),
      _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 3),
              receiveTimeout: const Duration(seconds: 60),
              validateStatus: (_) => true,
              responseType: ResponseType.bytes,
            ),
          );

  static const String defaultBaseUrl = 'http://127.0.0.1:8766';

  final String baseUrl;
  final Dio _dio;

  @override
  String get id => TtsBackendRegistry.zipvoice;

  @override
  String get displayName => '标准 ZipVoice（本机 HTTP）';

  @override
  String get description =>
      '自建或本机运行的 ZipVoice HTTP 服务；需要参考音与逐字参考文本。'
      '参考音可先做降噪与首尾静音裁剪（默认关闭），模型不随本应用分发。';

  @override
  TtsBackendCapabilities get capabilities => const TtsBackendCapabilities(
    localModel: false,
    referenceAudio: true,
    languagePicker: true,
    streaming: false,
    referenceText: true,
  );

  static String normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return defaultBaseUrl;
    return VoiceBagBackend.normalizeBaseUrl(trimmed);
  }

  @override
  Future<TtsHealth> probe() async {
    try {
      final response = await _dio.get<dynamic>(
        '$baseUrl/health',
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 3),
          validateStatus: (_) => true,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return const TtsHealth(TtsBackendStatus.ready, detail: '已连接');
      }
      return TtsHealth(TtsBackendStatus.unreachable, detail: 'ZipVoice 服务返回 HTTP $code');
    } on DioException catch (e) {
      return TtsHealth(TtsBackendStatus.unreachable, detail: _describe(e));
    } catch (e) {
      return TtsHealth(TtsBackendStatus.unreachable, detail: '$e');
    }
  }

  @override
  Future<Uint8List> synthesize(
    String text, {
    Duration? timeout,
    TtsSynthesisOptions? options,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw const TtsBackendException('没有可朗读的文本');
    }
    final refText = options?.referenceText?.trim() ?? '';
    final refWav = options?.referenceAudioWav;
    if (refText.isEmpty) {
      throw const TtsBackendException('ZipVoice 需要与参考音逐字一致的参考文本');
    }
    if (refWav == null || refWav.isEmpty) {
      throw const TtsBackendException('ZipVoice 需要参考音（WAV）');
    }
    final language = (options?.language ?? 'auto').trim();
    try {
      final response = await _dio.post<dynamic>(
        '$baseUrl/tts',
        data: {
          'text': trimmed,
          'format': 'wav',
          'ref_text': refText,
          'language': language.isEmpty ? 'auto' : language,
          'ref_audio_wav_base64': base64Encode(refWav),
        },
        options: Options(
          responseType: ResponseType.bytes,
          headers: {'Accept': 'audio/*'},
          receiveTimeout: timeout ?? const Duration(seconds: 45),
          sendTimeout: const Duration(seconds: 10),
          validateStatus: (_) => true,
        ),
      );
      final code = response.statusCode ?? 0;
      if (code < 200 || code >= 300) {
        throw TtsBackendException('ZipVoice 合成失败（HTTP $code）');
      }
      final data = response.data;
      final bytes = data is Uint8List
          ? data
          : data is List<int>
          ? Uint8List.fromList(data)
          : null;
      if (bytes == null || bytes.isEmpty) {
        throw const TtsBackendException('ZipVoice 返回了空音频');
      }
      if (bytes.length > VoiceBagBackend.maxAudioBytes) {
        throw const TtsBackendException('ZipVoice 返回的音频过大');
      }
      if (bytes.first == 0x7B || bytes.first == 0x5B) {
        throw const TtsBackendException('ZipVoice 返回的不是音频数据');
      }
      return bytes;
    } on TtsBackendException {
      rethrow;
    } on DioException catch (e) {
      throw TtsBackendException('ZipVoice 不可用：${_describe(e)}');
    } catch (e) {
      throw TtsBackendException('ZipVoice 合成异常：$e');
    }
  }

  static String _describe(DioException e) {
    return switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => '连接 ZipVoice 超时',
      DioExceptionType.connectionError => '连不上 ZipVoice 服务（请确认地址可达且服务已启动）',
      _ => e.message ?? '网络错误',
    };
  }
}
