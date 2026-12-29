/// A server caption keeps its own request headers: audio may be on a CDN while
/// the caption requires authentication on the API host.
class RemoteSubtitleCandidate {
  const RemoteSubtitleCandidate({
    required this.url,
    required this.name,
    this.headers = const {},
  });
  final String url, name;
  final Map<String, String> headers;
  Map<String, dynamic> toJson() => {
    'url': url,
    'name': name,
    'headers': headers,
  };
  factory RemoteSubtitleCandidate.fromJson(Map<String, dynamic> json) =>
      RemoteSubtitleCandidate(
        url: json['url'] as String,
        name: json['name'] as String? ?? '',
        headers: Map<String, String>.from(json['headers'] as Map? ?? {}),
      );
}

/// M1 音轨模型（简化版；完整 Work/文件树模型随 M2 本地识别引擎引入）。
class AudioTrack {
  final String id;
  final String title;
  final String? artist;

  /// 音源：`asset:` 前缀 / 本地绝对路径 / http(s) URL。
  final String source;

  /// 封面：本地绝对路径或 asset 路径；null 时用占位封面。
  final String? artworkPath;

  /// 网络封面 URL（在线流播时使用，PRD §5.6.0 封面降级链的网络层）。
  final String? artworkUrl;

  /// 关联歌词（lrc 解析结果）；M1 由资产/手动加载，M2 由本地识别引擎自动关联。
  final String? lyricPath;

  /// 在线字幕 URL（vtt/srt，在线播放自动匹配）。
  final String? subtitleUrl;
  final List<RemoteSubtitleCandidate> subtitleCandidates;

  /// 本地字幕文件路径（vtt/srt，在线播放按 RJ 号从本地库回填；本地优先）。
  final String? subtitlePath;

  /// 所属作品号（RJ/BJ/VJ）。播放中一键标记五态与评分要用它写 work_status
  /// 与站端 review（T-A11）；null = 未识别作品，此时不提供标记入口。
  final String? rjCode;
  final String? originalFileName;
  final String? relativePath;

  /// 本地作品 id；播放页据此取作品目录树里的插画。在线音轨与旧会话为 null。
  final int? workId;
  final int? onlineWorkId;
  final Map<String, String> headers;
  String get matchingName =>
      originalFileName ??
      (!source.startsWith('http') && !source.startsWith('asset:')
          ? source.replaceAll(r'\', '/').split('/').last
          : title);

  const AudioTrack({
    required this.id,
    required this.title,
    this.artist,
    required this.source,
    this.artworkPath,
    this.artworkUrl,
    this.lyricPath,
    this.subtitleUrl,
    this.subtitleCandidates = const [],
    this.subtitlePath,
    this.rjCode,
    this.originalFileName,
    this.relativePath,
    this.workId,
    this.onlineWorkId,
    this.headers = const {},
  });

  /// 播放会话落盘用（进程被杀后恢复队列；见 PlaybackSessionStore）。
  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'source': source,
    'artworkPath': artworkPath,
    'artworkUrl': artworkUrl,
    'lyricPath': lyricPath,
    'subtitleUrl': subtitleUrl,
    'subtitleCandidates': subtitleCandidates.map((e) => e.toJson()).toList(),
    'subtitlePath': subtitlePath,
    'rjCode': rjCode,
    'originalFileName': originalFileName,
    'relativePath': relativePath,
    'workId': workId,
    'onlineWorkId': onlineWorkId,
    'headers': headers,
  };

  static AudioTrack fromJson(Map<String, dynamic> json) => AudioTrack(
    id: json['id'] as String,
    title: json['title'] as String? ?? '',
    artist: json['artist'] as String?,
    source: json['source'] as String,
    artworkPath: json['artworkPath'] as String?,
    artworkUrl: json['artworkUrl'] as String?,
    lyricPath: json['lyricPath'] as String?,
    subtitleUrl: json['subtitleUrl'] as String?,
    subtitleCandidates: (json['subtitleCandidates'] as List? ?? const [])
        .map(
          (e) => RemoteSubtitleCandidate.fromJson(
            Map<String, dynamic>.from(e as Map),
          ),
        )
        .toList(),
    subtitlePath: json['subtitlePath'] as String?,
    rjCode: json['rjCode'] as String?,
    originalFileName: json['originalFileName'] as String?,
    relativePath: json['relativePath'] as String?,
    workId: json['workId'] as int?,
    onlineWorkId: json['onlineWorkId'] as int?,
    headers: Map<String, String>.from(json['headers'] as Map? ?? {}),
  );
}
