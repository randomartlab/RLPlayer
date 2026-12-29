/// 一帧由 ExoPlayer 解码后的 PCM 算出的音频特征（约 50 帧/秒）。
///
/// [rmsDb] 是相对的满刻度分贝（满幅正弦约 -3.01 dBFS），[bands] 是 24 个
/// 对数频带（30 Hz–16 kHz）的绝对分贝，[balance] 为 -1（全左）..1（全右）。
class AudioFeatures {
  const AudioFeatures({
    required this.rmsDb,
    required this.bands,
    required this.balance,
    required this.tUs,
    required this.seq,
    this.isReset = false,
  });

  static const int bandCount = 24;

  final double rmsDb;
  final List<double> bands;
  final double balance;
  final int tUs;
  final int seq;
  final bool isReset;

  static AudioFeatures? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final rms = raw['rmsDb'];
    final balance = raw['balance'];
    final tUs = raw['tUs'];
    final seq = raw['seq'];
    final bandsRaw = raw['bands'];
    if (rms is! num || balance is! num || tUs is! num || seq is! num) {
      return null;
    }
    if (bandsRaw is! List || bandsRaw.length != bandCount) return null;
    final bands = <double>[];
    for (final b in bandsRaw) {
      if (b is! num) return null;
      bands.add(b.toDouble());
    }
    return AudioFeatures(
      rmsDb: rms.toDouble(),
      bands: List<double>.unmodifiable(bands),
      balance: balance.toDouble(),
      tUs: tUs.toInt(),
      seq: seq.toInt(),
      isReset: raw['isReset'] == true,
    );
  }
}
