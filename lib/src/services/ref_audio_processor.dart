import 'package:meta/meta.dart' show visibleForTesting;

import 'dart:math' as math;
import 'dart:typed_data';

/// 参考音处理结果（F12/F13）。
///
/// 只处理「克隆音色所用的参考音」，不碰合成朗读音频；默认关闭降噪与首尾裁剪，
/// 中间的自然停顿永远保留。
class RefAudioResult {
  const RefAudioResult({
    required this.wav,
    required this.durationMsBefore,
    required this.durationMsAfter,
    required this.trimmed,
    required this.denoised,
  });

  final Uint8List wav;
  final int durationMsBefore;
  final int durationMsAfter;
  final bool trimmed;
  final bool denoised;

  int get removedMs => durationMsBefore - durationMsAfter;
}

/// 纯 Dart 的 WAV(PCM16) 参考音处理器：首尾静音裁剪 + 谱减降噪。
///
/// 支持 16-bit PCM 单声道/多声道（多声道逐声道处理）。其他格式抛出
/// [FormatException]，由设置页提示用户改用 WAV。
class RefAudioProcessor {
  RefAudioProcessor._();

  /// 首尾裁剪的判定阈值：相对峰值的比例与绝对下限（约 −54 dBFS）。
  static const double _relativeThreshold = 0.02;
  static const double _absoluteThreshold = 200; // 16-bit 幅值
  static const int _frameMs = 20;
  static const int _padFrames = 1;

  /// 降噪参数：谱减过减因子与谱底（避免音乐噪声）。
  static const double _overSubtract = 1.8;
  static const double _spectralFloor = 0.10;
  static const int _fftSize = 512;

  static RefAudioResult process(
    Uint8List wavBytes, {
    bool denoise = false,
    bool trimSilence = false,
  }) {
    final wav = WavPcm16.parse(wavBytes);
    final beforeMs = wav.durationMs;
    var pcm = wav.pcm;

    if (trimSilence) {
      pcm = _trimEdges(pcm, wav.sampleRate, wav.channels);
    }
    if (denoise) {
      pcm = _spectralDenoise(pcm, wav.channels);
    }
    final out = WavPcm16.encode(
      pcm: pcm,
      sampleRate: wav.sampleRate,
      channels: wav.channels,
      bitsPerSample: 16,
    );
    final after = WavPcm16.parse(out);
    return RefAudioResult(
      wav: out,
      durationMsBefore: beforeMs,
      durationMsAfter: after.durationMs,
      trimmed: trimSilence,
      denoised: denoise,
    );
  }

  /// 首尾静音裁剪：只去掉开头/结尾低于阈值的片段，中间停顿原样保留。
  static Uint8List _trimEdges(Uint8List pcm, int sampleRate, int channels) {
    final view = ByteData.sublistView(pcm);
    final totalFrames = pcm.lengthInBytes ~/ (2 * channels);
    if (totalFrames == 0) return pcm;

    var peak = 0;
    for (var i = 0; i < pcm.lengthInBytes ~/ 2; i++) {
      final v = view.getInt16(i * 2, Endian.little).abs();
      if (v > peak) peak = v;
    }
    if (peak == 0) return pcm; // 全静音：原样返回，交给调用方提示。
    final threshold = math.max(peak * _relativeThreshold, _absoluteThreshold);

    final frameSamples = math.max(
      1,
      (sampleRate * _frameMs / 1000 * channels).round(),
    );
    final frameCount = (totalFrames + frameSamples - 1) ~/ frameSamples;
    bool frameLoud(int f) {
      final start = f * frameSamples;
      final end = math.min(start + frameSamples, totalFrames);
      for (var i = start; i < end; i++) {
        for (var c = 0; c < channels; c++) {
          final v = view.getInt16((i * channels + c) * 2, Endian.little).abs();
          if (v > threshold) return true;
        }
      }
      return false;
    }

    var first = 0;
    while (first < frameCount && !frameLoud(first)) {
      first++;
    }
    if (first == frameCount) return pcm; // 全低于阈值：视为静音，不裁。
    var last = frameCount - 1;
    while (last > first && !frameLoud(last)) {
      last--;
    }
    final startFrame = math.max(0, first - _padFrames);
    final endFrame = math.min(frameCount - 1, last + _padFrames);
    final startSample = startFrame * frameSamples;
    final endSample = math.min((endFrame + 1) * frameSamples, totalFrames);
    if (startSample == 0 && endSample == totalFrames) return pcm;
    return pcm.sublist(startSample * channels * 2, endSample * channels * 2);
  }

  /// 谱减降噪：逐声道做 STFT，用各频点跨帧最小幅值估计噪声底，
  /// 增益 = max(谱底, 1 − 过减因子 × 噪声幅值 / 当前幅值)，再逆变换重叠相加。
  static Uint8List _spectralDenoise(Uint8List pcm, int channels) {
    final view = ByteData.sublistView(pcm);
    final totalFrames = pcm.lengthInBytes ~/ (2 * channels);
    final out = Uint8List.fromList(pcm);
    if (totalFrames == 0) return out;
    final n = _fftSize;
    final hop = n ~/ 2;
    final window = Float64List(n);
    for (var i = 0; i < n; i++) {
      window[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / n);
    }
    final half = n ~/ 2 + 1;

    for (var ch = 0; ch < channels; ch++) {
      final samples = Float64List(totalFrames);
      for (var i = 0; i < totalFrames; i++) {
        samples[i] = view.getInt16((i * channels + ch) * 2, Endian.little).toDouble();
      }
      final frameCount = totalFrames <= n ? 1 : ((totalFrames - n) ~/ hop + 2);
      // 第一遍：逐帧幅值谱 + 帧能量，取能量最低的 1/4 帧估计噪声底
      // （单调最小值对噪声是有偏下估计，会让增益接近 1 而几乎不降噪）。
      final mags = List.generate(frameCount, (_) => Float64List(half));
      final energy = Float64List(frameCount);
      for (var f = 0; f < frameCount; f++) {
        final re = Float64List(n);
        final im = Float64List(n);
        final offset = f * hop;
        for (var i = 0; i < n; i++) {
          final idx = offset + i;
          if (idx < totalFrames) re[i] = samples[idx] * window[i];
        }
        fft(re, im, inverse: false);
        var e = 0.0;
        for (var b = 0; b < half; b++) {
          final m = math.sqrt(re[b] * re[b] + im[b] * im[b]);
          mags[f][b] = m;
          e += m * m;
        }
        energy[f] = e;
      }
      final order = List<int>.generate(frameCount, (i) => i)
        ..sort((a, b) => energy[a].compareTo(energy[b]));
      final noiseFrames = math.max(1, frameCount ~/ 4);
      final noise = Float64List(half);
      for (var k = 0; k < noiseFrames; k++) {
        final row = mags[order[k]];
        for (var b = 0; b < half; b++) {
          noise[b] += row[b];
        }
      }
      for (var b = 0; b < half; b++) {
        noise[b] /= noiseFrames;
      }
      // 第二遍：逐帧应用谱减增益，逆变换后按窗口重叠相加。
      final acc = Float64List(totalFrames);
      for (var f = 0; f < frameCount; f++) {
        final re = Float64List(n);
        final im = Float64List(n);
        final offset = f * hop;
        for (var i = 0; i < n; i++) {
          final idx = offset + i;
          if (idx < totalFrames) re[i] = samples[idx] * window[i];
        }
        fft(re, im, inverse: false);
        for (var b = 0; b < half; b++) {
          final m = mags[f][b];
          var gain = 1.0;
          if (m > 1e-9) {
            gain = 1.0 - _overSubtract * noise[b] / m;
            if (gain < _spectralFloor) gain = _spectralFloor;
            if (gain > 1.0) gain = 1.0;
          }
          re[b] *= gain;
          im[b] *= gain;
          if (b != 0 && b != n ~/ 2) {
            re[n - b] *= gain;
            im[n - b] *= gain;
          } else if (b == n ~/ 2) {
            // 只有一半归属奈奎斯特频点，增益照常作用。
          }
        }
        fft(re, im, inverse: true);
        for (var i = 0; i < n; i++) {
          final idx = offset + i;
          if (idx < totalFrames) acc[idx] += re[i] * window[i];
        }
      }
      // 分析窗 + 合成窗各乘一次 Hann、50% 重叠时，窗平方和均值 0.75。
      const norm = 0.75;
      for (var i = 0; i < totalFrames; i++) {
        final v = (acc[i] / norm).round().clamp(-32768, 32767);
        out[(i * channels + ch) * 2] = v & 0xFF;
        out[(i * channels + ch) * 2 + 1] = (v >> 8) & 0xFF;
      }
    }
    return out;
  }

  /// 原地 radix-2 FFT（长度须为 2 的幂）。
  @visibleForTesting
  static void fft(Float64List re, Float64List im, {required bool inverse}) {
    final n = re.length;
    var j = 0;
    for (var i = 1; i < n; i++) {
      var bit = n >> 1;
      while ((j & bit) != 0) {
        j ^= bit;
        bit >>= 1;
      }
      j ^= bit;
      if (i < j) {
        final tr = re[i];
        re[i] = re[j];
        re[j] = tr;
        final ti = im[i];
        im[i] = im[j];
        im[j] = ti;
      }
    }
    for (var len = 2; len <= n; len <<= 1) {
      final ang = 2 * math.pi / len * (inverse ? 1 : -1);
      final wRe = math.cos(ang);
      final wIm = math.sin(ang);
      for (var i = 0; i < n; i += len) {
        var curRe = 1.0;
        var curIm = 0.0;
        for (var k = 0; k < len ~/ 2; k++) {
          final uRe = re[i + k];
          final uIm = im[i + k];
          final vRe = re[i + k + len ~/ 2] * curRe - im[i + k + len ~/ 2] * curIm;
          final vIm = re[i + k + len ~/ 2] * curIm + im[i + k + len ~/ 2] * curRe;
          re[i + k] = uRe + vRe;
          im[i + k] = uIm + vIm;
          re[i + k + len ~/ 2] = uRe - vRe;
          im[i + k + len ~/ 2] = uIm - vIm;
          final nRe = curRe * wRe - curIm * wIm;
          curIm = curRe * wIm + curIm * wRe;
          curRe = nRe;
        }
      }
    }
    if (inverse) {
      for (var i = 0; i < n; i++) {
        re[i] /= n;
        im[i] /= n;
      }
    }
  }
}

/// 最小 WAV(PCM16) 读写器。
class WavPcm16 {
  WavPcm16._({
    required this.pcm,
    required this.sampleRate,
    required this.channels,
  });

  final Uint8List pcm;
  final int sampleRate;
  final int channels;

  int get durationMs =>
      pcm.lengthInBytes ~/ (2 * channels) * 1000 ~/ sampleRate;

  /// 解析 RIFF/WAVE：只接受 PCM 16-bit（formatTag=1）。
  static WavPcm16 parse(Uint8List bytes) {
    if (bytes.length < 44) {
      throw const FormatException('参考音不是有效的 WAV（文件过短）');
    }
    final view = ByteData.sublistView(bytes);
    String fourcc(int off) => String.fromCharCodes(bytes.sublist(off, off + 4));
    if (fourcc(0) != 'RIFF' || fourcc(8) != 'WAVE') {
      throw const FormatException('参考音不是 RIFF/WAVE 文件');
    }
    int? sampleRate;
    int? channels;
    int? bits;
    int? formatTag;
    int? dataOffset;
    int? dataLength;
    var off = 12;
    while (off + 8 <= bytes.length) {
      final id = fourcc(off);
      var size = view.getUint32(off + 4, Endian.little);
      final body = off + 8;
      if (id == 'fmt ' && body + 16 <= bytes.length) {
        formatTag = view.getUint16(body, Endian.little);
        channels = view.getUint16(body + 2, Endian.little);
        sampleRate = view.getUint32(body + 4, Endian.little);
        bits = view.getUint16(body + 14, Endian.little);
      } else if (id == 'data') {
        dataOffset = body;
        // 有些工具写的 size 偏大：按实际文件长度夹住。
        final remaining = bytes.length - body;
        dataLength = size > remaining ? remaining : size;
        break;
      }
      // RIFF 块按偶数字节对齐。
      if (size.isOdd) size += 1;
      off = body + size;
    }
    if (sampleRate == null || channels == null || bits == null || formatTag == null) {
      throw const FormatException('参考音 WAV 缺少 fmt 块');
    }
    if (formatTag != 1 || bits != 16) {
      throw FormatException('参考音只支持 PCM 16-bit WAV（当前：format=$formatTag, bits=$bits）');
    }
    if (channels < 1 || channels > 2 || sampleRate <= 0) {
      throw const FormatException('参考音 WAV 声道或采样率不受支持');
    }
    if (dataOffset == null || dataLength == null || dataLength <= 0) {
      throw const FormatException('参考音 WAV 缺少音频数据');
    }
    // 数据长度对齐到完整采样帧。
    final aligned = dataLength - (dataLength % (2 * channels));
    return WavPcm16._(
      pcm: Uint8List.fromList(bytes.sublist(dataOffset, dataOffset + aligned)),
      sampleRate: sampleRate,
      channels: channels,
    );
  }

  /// 写出 44 字节标准头的 PCM16 WAV。
  static Uint8List encode({
    required Uint8List pcm,
    required int sampleRate,
    required int channels,
    required int bitsPerSample,
  }) {
    final out = Uint8List(44 + pcm.length);
    final view = ByteData.sublistView(out);
    void ascii(int off, String s) {
      for (var i = 0; i < 4; i++) {
        out[off + i] = s.codeUnitAt(i);
      }
    }

    ascii(0, 'RIFF');
    view.setUint32(4, 36 + pcm.length, Endian.little);
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    view.setUint32(16, 16, Endian.little);
    view.setUint16(20, 1, Endian.little);
    view.setUint16(22, channels, Endian.little);
    view.setUint32(24, sampleRate, Endian.little);
    final byteRate = sampleRate * channels * bitsPerSample ~/ 8;
    view.setUint32(28, byteRate, Endian.little);
    view.setUint16(32, channels * bitsPerSample ~/ 8, Endian.little);
    view.setUint16(34, bitsPerSample, Endian.little);
    ascii(36, 'data');
    view.setUint32(40, pcm.length, Endian.little);
    out.setRange(44, 44 + pcm.length, pcm);
    return out;
  }
}
