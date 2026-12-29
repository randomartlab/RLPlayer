import 'package:path/path.dart' as p;

/// 字幕库条目来源。
enum SubtitleSource {
  /// 中央库目录里的文件（本项目管理的，可改名/移动/删除）。
  library,

  /// 音轨同目录的字幕（本地库扫描时关联上的，只索引）。
  sidecar,
}

/// 一条字幕/歌词文件。
///
/// 既是服务层扫盘的结果，也是 `subtitle_entries` 表（v13）的一行。
/// 类型放 models 层的原因：DAO（`local_library_database.dart`）要读写它，
/// 留在服务层会让 DAO 反向依赖服务层。
///
/// [workKey] / [matchKey] 在构造时算好并入表（而不是每次查询现算）：
/// 这两列就是这张表的索引价值所在——按作品浏览与按音轨找字幕
/// 都走列查询，不再依赖全库扫描。
class SubtitleEntry {
  const SubtitleEntry({
    required this.path,
    required this.name,
    required this.directory,
    required this.sizeBytes,
    required this.modifiedAt,
    required this.source,
    required this.workKey,
    required this.matchKey,
    this.relativePath = '',
    this.originalName,
    this.contentHash,
    this.libraryRoot,
  });

  /// 绝对路径（读取与"加载为字幕"都用它；表主键）。
  final String path;

  /// 文件名（含扩展名）。
  final String name;

  /// 所在目录（中央库内 = 相对库根的展示路径；同目录字幕 = 绝对目录）。
  final String directory;

  /// 相对库根的路径；[SubtitleSource.sidecar] 为空。
  final String relativePath;

  final int sizeBytes;
  final DateTime modifiedAt;
  final SubtitleSource source;

  /// 所属作品键（RJ/BJ/VJ 号），无法识别为 null。
  final String? workKey;

  /// 匹配基础名（`subtitle_matcher.subtitleMatchKey` 规则，已归一）。
  final String matchKey;
  final String? originalName;
  final String? contentHash;
  final String? libraryRoot;

  String get matchingName => originalName ?? name;

  String get extension => p.extension(name).toLowerCase();

  SubtitleEntry copyWith({
    String? path,
    String? name,
    String? directory,
    String? relativePath,
    String? workKey,
    String? contentHash,
    String? libraryRoot,
  }) => SubtitleEntry(
    path: path ?? this.path,
    name: name ?? this.name,
    directory: directory ?? this.directory,
    relativePath: relativePath ?? this.relativePath,
    sizeBytes: sizeBytes,
    modifiedAt: modifiedAt,
    source: source,
    workKey: workKey ?? this.workKey,
    matchKey: matchKey,
    originalName: originalName,
    contentHash: contentHash ?? this.contentHash,
    libraryRoot: libraryRoot ?? this.libraryRoot,
  );

  /// 表行（列名对齐 `subtitle_entries`）。
  Map<String, Object?> toRow() => {
    'path': path,
    'name': name,
    'directory': directory,
    'relative_path': relativePath,
    'size_bytes': sizeBytes,
    'modified_at': modifiedAt.millisecondsSinceEpoch,
    'source': source.name,
    'extension': extension,
    'work_key': workKey,
    'match_key': matchKey,
  };

  static SubtitleEntry fromRow(Map<String, Object?> row) {
    final sourceName = row['source'] as String? ?? SubtitleSource.library.name;
    return SubtitleEntry(
      path: row['path'] as String,
      name: row['name'] as String,
      directory: (row['directory'] as String?) ?? '',
      relativePath: (row['relative_path'] as String?) ?? '',
      sizeBytes: (row['size_bytes'] as int?) ?? 0,
      modifiedAt: DateTime.fromMillisecondsSinceEpoch(
        (row['modified_at'] as int?) ?? 0,
      ),
      source: SubtitleSource.values.firstWhere(
        (e) => e.name == sourceName,
        orElse: () => SubtitleSource.library,
      ),
      workKey: row['work_key'] as String?,
      matchKey: (row['match_key'] as String?) ?? '',
      originalName: row['original_name'] as String?,
      contentHash: row['content_hash'] as String?,
      libraryRoot: row['library_root'] as String?,
    );
  }
}
