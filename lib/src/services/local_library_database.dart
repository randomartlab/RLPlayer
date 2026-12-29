import 'dart:io';

import 'package:path/path.dart' as p;
import 'app_directories.dart';
import 'package:sqflite/sqflite.dart';

import '../models/net_meta.dart';
import 'work_identity.dart';
import '../models/library_file_state.dart';
import '../models/subtitle_entry.dart';
import '../models/work.dart';
import '../services/history_service.dart';
import 'subtitle_store.dart';
import 'scan_rules.dart';

/// 本地作品库数据库（PRD §6.2：SQLite 作品库索引 + 音轨表含关联列）。
///
/// M2 版：扫描重建式（重扫全量替换 works/file_nodes）；
/// 增量扫描（mtime/size 检测）与播放进度/手动关联保留随 M4 引入。
class LocalLibraryDatabase {
  LocalLibraryDatabase._(this._db);

  static const String _dbName = 'kiko_local.db';
  static const int _dbVersion = 17;

  /// v17(2026-12-26) 文件内容指纹表：逐文件判断是否被替换，供增量扫描复用。
  static const String libraryFileStateDdl = '''
    CREATE TABLE IF NOT EXISTS library_file_state (
      path TEXT PRIMARY KEY,
      work_root TEXT NOT NULL,
      size_bytes INTEGER NOT NULL,
      mtime_ms INTEGER NOT NULL,
      sample_hash TEXT NOT NULL,
      duration_seconds INTEGER
    )
  ''';

  /// v13(2026-10-07) 字幕库索引表（T-H10）。
  ///
  /// `path` 作主键：条目身份就是它的绝对路径（改名/移动 = 旧行删 + 新行插）。
  /// `work_key` / `match_key` 入表，按作品浏览与按音轨找字幕走列查询，
  /// 不再依赖每次全库扫盘。三层匹配规则仍回 Dart 精判（SQL 表达不了
  /// "字幕名去扩展 == 音轨完整名"这类判定），索引的价值在于先把候选集
  /// 缩到同作品，不是取代规则。
  static const String subtitleEntriesDdl = '''
    CREATE TABLE IF NOT EXISTS subtitle_entries (
      path TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      directory TEXT NOT NULL DEFAULT '',
      relative_path TEXT NOT NULL DEFAULT '',
      size_bytes INTEGER NOT NULL DEFAULT 0,
      modified_at INTEGER NOT NULL DEFAULT 0,
      source TEXT NOT NULL DEFAULT 'library',
      extension TEXT NOT NULL DEFAULT '',
      work_key TEXT,
      match_key TEXT NOT NULL DEFAULT ''
    )
  ''';

  static const List<String> subtitleEntriesIndexDdl = [
    'CREATE INDEX IF NOT EXISTS idx_subtitle_work ON subtitle_entries(work_key)',
    'CREATE INDEX IF NOT EXISTS idx_subtitle_match ON subtitle_entries(match_key)',
    'CREATE INDEX IF NOT EXISTS idx_subtitle_source ON subtitle_entries(source)',
  ];

  /// 全部迁移逻辑的单一来源（v1 之后每版增量；onCreate 与 onUpgrade 共用，
  /// 杜绝 schema 漂移——修复“全新安装缺列”致命 bug 2026-09-02）。
  static Future<void> _migrate(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 15 && newVersion >= 15) {
      await db.execute('ALTER TABLE works ADD COLUMN online_work_id INTEGER');
    }
    if (oldVersion < 2) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS net_meta (
          rj_code TEXT PRIMARY KEY,
          work_id INTEGER,
          net_title TEXT,
          net_title_trans TEXT,
          net_circle TEXT,
          net_vas TEXT,
          net_tags TEXT,
          net_cover_url TEXT,
          net_description TEXT,
          net_release TEXT,
          net_rate_average REAL,
          net_rate_count INTEGER,
          net_dl_count INTEGER,
          net_review_count INTEGER,
          source TEXT NOT NULL,
          fetched_at INTEGER NOT NULL,
          no_result INTEGER NOT NULL DEFAULT 0
        )
      ''');
    }
    await db.execute('''CREATE TABLE IF NOT EXISTS work_online_info (
      rj_code TEXT PRIMARY KEY, has_subtitle INTEGER NOT NULL DEFAULT 0,
      caption_language TEXT)''');
    if (oldVersion < 3) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS play_history (
          track_key TEXT PRIMARY KEY,
          node_id INTEGER,
          work_id INTEGER,
          track_title TEXT NOT NULL,
          work_title TEXT NOT NULL,
          cover_path TEXT,
          artwork_url TEXT,
          position_ms INTEGER NOT NULL,
          duration_ms INTEGER NOT NULL,
          updated_at INTEGER NOT NULL
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_history_updated '
        'ON play_history(updated_at DESC)',
      );
    }
    if (oldVersion < 4) {
      await db.execute('ALTER TABLE works ADD COLUMN vas_names TEXT');
    }
    if (oldVersion < 5) {
      await db.execute('ALTER TABLE works ADD COLUMN tags TEXT');
    }
    if (oldVersion < 6) {
      await db.execute(
        'CREATE TABLE IF NOT EXISTS playlists (id INTEGER PRIMARY KEY '
        'AUTOINCREMENT, name TEXT NOT NULL, description TEXT, '
        'created_at INTEGER NOT NULL)',
      );
      await db.execute(
        'CREATE TABLE IF NOT EXISTS playlist_items (id INTEGER PRIMARY KEY '
        'AUTOINCREMENT, playlist_id INTEGER NOT NULL, work_id INTEGER, '
        'node_id INTEGER, track_key TEXT NOT NULL, track_title TEXT NOT NULL, '
        'work_title TEXT, cover_path TEXT, sort_index INTEGER NOT NULL, '
        'FOREIGN KEY(playlist_id) REFERENCES playlists(id) '
        'ON DELETE CASCADE)',
      );
    }
    if (oldVersion < 13) {
      // v13(2026-10-07): 字幕库索引表（T-H10）。DDL 用常量，
      // 与单测共用同一来源，避免"测试建表与生产建表长得不一样"。
      await db.execute(subtitleEntriesDdl);
      for (final index in subtitleEntriesIndexDdl) {
        await db.execute(index);
      }
    }
    if (oldVersion < 12) {
      // v12(2026-09-05): 视频文件作为可播放节点入库。
      try {
        await db.execute(
          'ALTER TABLE file_nodes ADD COLUMN is_video INTEGER NOT NULL DEFAULT 0',
        );
      } catch (_) {}
    }
    if (oldVersion < 11) {
      // v11(2026-09-04): 来源扫描根目录（文件夹标签）。
      try {
        await db.execute('ALTER TABLE works ADD COLUMN source_root TEXT');
      } catch (_) {}
    }
    if (oldVersion < 10) {
      // v10(2026-09-03): ① 旧状态名 wantListen → marked（对齐 kikoeru 协议五态）；
      // ② 本机独立喜欢（不与 one 站收藏混）。
      try {
        await db.execute(
          "UPDATE work_status SET status = 'marked' WHERE status = 'wantListen'",
        );
      } catch (_) {}
      await db.execute(
        'CREATE TABLE IF NOT EXISTS local_likes (rj_code TEXT PRIMARY KEY, title TEXT, added_at INTEGER NOT NULL)',
      );
    }
    if (oldVersion < 9) {
      // v9: 作品状态（想听/在听/听过 + 我的评分，2026-09-02）。
      await db.execute(
        'CREATE TABLE IF NOT EXISTS work_status (rj_code TEXT PRIMARY KEY, status TEXT NOT NULL DEFAULT \'none\', rating INTEGER, updated_at INTEGER NOT NULL)',
      );
    }
    if (oldVersion < 8) {
      // v8: net_meta 销量/评论数（本地排序，2026-09-02）。
      try {
        await db.execute(
          'ALTER TABLE net_meta ADD COLUMN net_dl_count INTEGER',
        );
      } catch (_) {}
      try {
        await db.execute(
          'ALTER TABLE net_meta ADD COLUMN net_review_count INTEGER',
        );
      } catch (_) {}
    }
    if (oldVersion < 7) {
      // v7 自愈：修复历史上 onCreate 与 onUpgrade 漂移产生的坏库
      //（版本号已标 6 但缺列/缺表）。PRAGMA 检查后补齐。
      await _selfHealV7(db);
    }
    // v17 放在最后：它依赖 v6 建的 playlist_items 表（全新安装从 v1 起跳）。
    if (oldVersion < 17) {
      await _migrateV17(db);
    }
  }

  /// v17：播放列表去重 + 唯一约束；新增文件指纹表。
  static Future<void> _migrateV17(Database db) async {
    // 局部迁移（测试或旧库只跑到 v13/v16 子集）可能还没有 playlists 表，
    // 没有这张表就只建指纹表，不能对着不存在的表执行 DELETE。
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' "
      "AND name IN ('playlist_items','playlists')",
    );
    if (tables.length == 2) {
      // 同一列表同一首只保留最早加入的一条（MIN(id)），其余重复项删除。
      await db.execute('''
        DELETE FROM playlist_items WHERE id NOT IN (
          SELECT MIN(id) FROM playlist_items GROUP BY playlist_id, track_key
        )
      ''');
      await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_playlist_items_unique '
        'ON playlist_items(playlist_id, track_key)',
      );
    }
    await db.execute(libraryFileStateDdl);
  }

  /// v7 自愈：按需补齐缺失列/表（幂等，可重复执行）。
  static Future<void> _selfHealV7(Database db) async {
    // works 缺列检查。
    final columns = await db.rawQuery('PRAGMA table_info(works)');
    final columnNames = columns.map((c) => c['name'] as String).toSet();
    if (!columnNames.contains('vas_names')) {
      await db.execute('ALTER TABLE works ADD COLUMN vas_names TEXT');
    }
    if (!columnNames.contains('tags')) {
      await db.execute('ALTER TABLE works ADD COLUMN tags TEXT');
    }
    // 辅助表存在性（IF NOT EXISTS 幂等）。
    await db.execute(
      'CREATE TABLE IF NOT EXISTS playlists (id INTEGER PRIMARY KEY '
      'AUTOINCREMENT, name TEXT NOT NULL, description TEXT, '
      'created_at INTEGER NOT NULL)',
    );
    await db.execute(
      'CREATE TABLE IF NOT EXISTS playlist_items (id INTEGER PRIMARY KEY '
      'AUTOINCREMENT, playlist_id INTEGER NOT NULL, work_id INTEGER, '
      'node_id INTEGER, track_key TEXT NOT NULL, track_title TEXT NOT NULL, '
      'work_title TEXT, cover_path TEXT, sort_index INTEGER NOT NULL, '
      'FOREIGN KEY(playlist_id) REFERENCES playlists(id) '
      'ON DELETE CASCADE)',
    );
  }

  /// 基础表（v1）——仅 onCreate 使用；其余版本全部走 [_migrate]。
  static Future<void> _createBaseTables(Database db) async {
    await db.execute('''
      CREATE TABLE works (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        rj_code TEXT,
        title TEXT NOT NULL,
        circle_name TEXT,
        root_path TEXT NOT NULL,
        source_root TEXT,
        cover_path TEXT,
        cover_source TEXT NOT NULL DEFAULT 'placeholder',
        duration_seconds INTEGER,
        track_count INTEGER NOT NULL,
        has_lyric INTEGER NOT NULL DEFAULT 0,
        has_subtitle INTEGER NOT NULL DEFAULT 0,
        nsfw INTEGER,
        added_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX idx_works_root_path ON works(root_path)',
    );
    await db.execute('CREATE INDEX idx_works_rj_code ON works(rj_code)');
    await db.execute('''
      CREATE TABLE file_nodes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        work_id INTEGER NOT NULL,
        is_directory INTEGER NOT NULL,
        is_video INTEGER NOT NULL DEFAULT 0,
        name TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        parent_path TEXT NOT NULL,
        file_path TEXT,
        duration_seconds INTEGER,
        lyric_path TEXT,
        subtitle_path TEXT,
        FOREIGN KEY(work_id) REFERENCES works(id) ON DELETE CASCADE
      )
    ''');
    await db.execute('CREATE INDEX idx_nodes_work ON file_nodes(work_id)');
    // v9: 作品状态。
    await db.execute(
      'CREATE TABLE IF NOT EXISTS work_status (rj_code TEXT PRIMARY KEY, status TEXT NOT NULL DEFAULT \'none\', rating INTEGER, updated_at INTEGER NOT NULL)',
    );
    // v10: 本机喜欢（独立于 one 站收藏）。
    await db.execute(
      'CREATE TABLE IF NOT EXISTS local_likes (rj_code TEXT PRIMARY KEY, title TEXT, added_at INTEGER NOT NULL)',
    );
  }

  final Database _db;

  late final SubtitleStore subtitles = SubtitleStore(_db);

  static Future<LocalLibraryDatabase> open() async {
    final root = Platform.isMacOS
        ? p.join((await AppDirectories.dataDirectory()).path, 'databases')
        : await getDatabasesPath();
    if (Platform.isMacOS) await Directory(root).create(recursive: true);
    final db = await openDatabase(
      p.join(root, _dbName),
      version: _dbVersion,
      onConfigure: (db) async {
        await db.rawQuery('PRAGMA journal_mode=WAL');
        await db.execute('PRAGMA synchronous=FULL');
        await db.rawQuery('PRAGMA journal_size_limit=16777216');
      },
      onUpgrade: _migrate,
      onCreate: (db, version) async {
        // 全新安装：基础表 + 与升级同一套迁移（单一来源，杜绝漂移）。
        await _createBaseTables(db);
        await _migrate(db, 1, version);
      },
    );
    final result = LocalLibraryDatabase._(db);
    await result.subtitles.ensure();
    return result;
  }

  /// 直接包一个已打开的库（单测用内存库，绕开 path_provider）。
  static LocalLibraryDatabase fromDatabase(Database db) =>
      LocalLibraryDatabase._(db);

  /// 跑生产那份迁移（单测按 `from` 版本起跳，验证真实的
  /// `subtitleEntriesDdl` 与索引语句，而不是测试里另抄一遍 SQL）。
  ///
  /// [withBaseTables] = true 模拟**全新安装**的 onCreate 路径（先建 v1 基础表
  /// 再全量迁移）。v1 起点的迁移含 `ALTER TABLE works`，没有基础表会直接
  /// 报 no such table——历史上 onCreate 与 onUpgrade 漂移过，产出过缺列的
  /// 坏库（v7 自愈就是为它写的），所以这条路径要能被测试覆盖。
  static Future<void> runMigrations(
    Database db, {
    required int from,
    required int to,
    bool withBaseTables = false,
  }) async {
    if (withBaseTables) await _createBaseTables(db);
    await _migrate(db, from, to);
  }

  /// Reconcile a completed scan without changing IDs used by history/queues.
  Future<void> replaceAll(
    List<ScannedWork> works, {
    bool removeMissing = true,
    Iterable<String> preservePaths = const [],
  }) async {
    await _db.transaction((txn) async {
      final previous = {
        for (final row in await txn.query('works'))
          row['root_path'] as String: row,
      };
      final retained = <int>{};
      for (final work in works) {
        final old = previous[work.rootPath];
        final insertRj = work.rjCode?.isNotEmpty == true
            ? work.rjCode
            : old?['rj_code'];
        final values = <String, Object?>{
          'rj_code': insertRj,
          if (work.onlineWorkId != null) 'online_work_id': work.onlineWorkId,
          'title': work.title,
          'circle_name': work.circleName,
          'vas_names': work.vasNames.isEmpty
              ? null
              : work.vasNames.join('\u0001'),
          'tags': work.tags.isEmpty ? null : work.tags.join('\u0001'),
          'root_path': work.rootPath,
          'source_root': work.sourceRoot,
          'cover_path': work.coverPath,
          'cover_source': work.coverSource.name,
          'duration_seconds': work.durationSeconds,
          'track_count': work.trackCount,
          'has_lyric': work.hasLyric ? 1 : 0,
          'has_subtitle': work.hasSubtitle ? 1 : 0,
          'nsfw': work.nsfw == null ? null : (work.nsfw! ? 1 : 0),
          'added_at': old?['added_at'] ?? DateTime.now().millisecondsSinceEpoch,
        };
        final int workId;
        if (old == null) {
          workId = await txn.insert('works', values);
        } else {
          workId = old['id'] as int;
          await txn.update('works', values, where: 'id=?', whereArgs: [workId]);
        }
        retained.add(workId);
        final oldNodes = {
          for (final n in await txn.query(
            'file_nodes',
            where: 'work_id=?',
            whereArgs: [workId],
          ))
            n['relative_path'] as String: n['id'] as int,
        };
        final seen = <int>{};
        for (final node in work.nodes) {
          final row = <String, Object?>{
            'work_id': workId,
            'is_directory': node.isDirectory ? 1 : 0,
            'is_video': node.isVideoFile ? 1 : 0,
            'name': node.name,
            'relative_path': node.relativePath,
            'parent_path': node.parentPath,
            'file_path': node.filePath,
            'duration_seconds': node.durationSeconds,
            'lyric_path': node.lyricPath,
            'subtitle_path': node.subtitlePath,
          };
          final id = oldNodes[node.relativePath];
          if (id == null) {
            seen.add(await txn.insert('file_nodes', row));
          } else {
            seen.add(id);
            await txn.update('file_nodes', row, where: 'id=?', whereArgs: [id]);
          }
        }
        for (final id in oldNodes.values) {
          if (!seen.contains(id))
            await txn.delete('file_nodes', where: 'id=?', whereArgs: [id]);
        }
      }
      if (removeMissing)
        for (final row in previous.values) {
          final id = row['id'] as int;
          final rootPath = row['root_path'] as String;
          if (!retained.contains(id) &&
              !preservePaths.any(
                (sp) =>
                    rootPath == sp ||
                    rootPath.startsWith('$sp/') ||
                    sp.startsWith('$rootPath/'),
              )) {
            await txn.delete('file_nodes', where: 'work_id=?', whereArgs: [id]);
            await txn.delete('works', where: 'id=?', whereArgs: [id]);
          }
        }
    });
  }

  Future<List<Work>> queryWorks({String? circleName}) async {
    var where = '';
    final args = <dynamic>[];
    if (circleName != null) {
      where = 'WHERE circle_name = ?';
      args.add(circleName);
    }
    final rows = await _db.rawQuery('''
      SELECT * FROM works $where
      ORDER BY (title COLLATE NOCASE), added_at DESC
    ''', args);
    return rows.map(_workFromRow).toList();
  }

  Future<Work?> queryWork(int id) async {
    final rows = await _db.query(
      'works',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : _workFromRow(rows.first);
  }

  Future<List<FileNode>> queryNodes(int workId) async {
    final rows = await _db.query(
      'file_nodes',
      where: 'work_id = ?',
      whereArgs: [workId],
      orderBy: 'is_directory DESC, id ASC',
    );
    return rows.map(_nodeFromRow).toList();
  }

  /// 全部**已关联歌词/字幕**的音轨节点（字幕库的 sidecar 源，T-H10）。
  ///
  /// 一次查而不是逐作品 nodesOf：字幕库要的是全库视图，逐作品会把
  /// N 次查询串成一次进页面的等待。
  Future<List<FileNode>> queryNodesWithLyricOrSubtitle() async {
    final rows = await _db.query(
      'file_nodes',
      where:
          'is_directory = 0 AND (lyric_path IS NOT NULL OR subtitle_path IS NOT NULL)',
      orderBy: 'id ASC',
    );
    return rows.map(_nodeFromRow).toList();
  }

  /// Paged sidecar view, derived from local audio nodes without copying assets.
  Future<List<SubtitleEntry>> sidecarSubtitlePage({
    int limit = 100,
    int offset = 0,
    String keyword = '',
  }) async {
    final paths = await _db.rawQuery(
      "SELECT path,MAX(rj_code) AS work FROM (SELECT lyric_path AS path,w.rj_code FROM file_nodes n JOIN works w ON w.id=n.work_id WHERE lyric_path IS NOT NULL UNION ALL SELECT subtitle_path AS path,w.rj_code FROM file_nodes n JOIN works w ON w.id=n.work_id WHERE subtitle_path IS NOT NULL) WHERE path LIKE ? GROUP BY path ORDER BY path LIMIT ? OFFSET ?",
      ['%$keyword%', limit, offset],
    );
    final entries = <SubtitleEntry>[];
    for (final row in paths) {
      final path = row['path'] as String;
      final name = p.basename(path);
      entries.add(
        SubtitleEntry(
          path: path,
          name: name,
          directory: p.dirname(path),
          sizeBytes: 0,
          modifiedAt: DateTime.fromMillisecondsSinceEpoch(0),
          source: SubtitleSource.sidecar,
          workKey: row['work'] as String?,
          matchKey: '',
        ),
      );
    }
    return entries;
  }

  /// 移出库（不删源文件；内嵌封面缓存随源清理）。
  Future<void> deleteWork(int id, {String? coverPath}) async {
    await _db.delete('file_nodes', where: 'work_id = ?', whereArgs: [id]);
    await _db.delete('works', where: 'id = ?', whereArgs: [id]);
    // 仅清理提取到应用目录的内嵌封面（PRD §5.9.3）。
    if (coverPath != null) {
      final appDoc = await AppDirectories.dataDirectory();
      final coversDir = p.join(appDoc.path, 'covers');
      if (p.isWithin(coversDir, coverPath)) {
        await File(coverPath).delete().catchError((_) => File(coverPath));
      }
    }
  }

  /// 存储统计（PRD §5.9.3）。
  Future<LibraryStats> stats() async {
    final row = await _db.rawQuery('''
      SELECT
        (SELECT COUNT(*) FROM works) AS work_count,
        (SELECT COUNT(*) FROM file_nodes WHERE is_directory = 0) AS track_count,
        (SELECT COUNT(*) FROM file_nodes
          WHERE is_directory = 0 AND lyric_path IS NOT NULL) AS lyric_count,
        (SELECT COUNT(*) FROM works
          WHERE cover_path IS NULL OR cover_source = 'placeholder') AS no_cover_count
    ''');
    // 音频总字节数需 IO stat；此处单独统计。
    final tracks = await _db.rawQuery(
      "SELECT file_path FROM file_nodes WHERE is_directory = 0",
    );
    var totalBytes = 0;
    for (final track in tracks) {
      final path = track['file_path'] as String?;
      if (path == null) continue;
      try {
        totalBytes += await File(path).length();
      } catch (_) {
        // 文件可能已被外部删除。
      }
    }
    final r = row.first;
    return LibraryStats(
      workCount: r['work_count'] as int,
      trackCount: r['track_count'] as int,
      lyricCount: r['lyric_count'] as int,
      noCoverCount: r['no_cover_count'] as int,
      totalBytes: totalBytes,
    );
  }

  /// 首次播放后回写音轨时长（PRD §5.9.2）。
  Future<void> updateTrackDuration(int nodeId, int seconds) async {
    await _db.update(
      'file_nodes',
      {'duration_seconds': seconds},
      where: 'id = ?',
      whereArgs: [nodeId],
    );
  }

  Work _workFromRow(Map<String, Object?> row) {
    return Work(
      id: row['id'] as int,
      rjCode: row['rj_code'] as String?,
      onlineWorkId: row['online_work_id'] as int?,
      title: row['title'] as String,
      circleName: row['circle_name'] as String?,
      vasNames: ((row['vas_names'] as String?) ?? '')
          .split('\u0001')
          .where((v) => v.isNotEmpty)
          .toList(),
      tags: ((row['tags'] as String?) ?? '')
          .split('\u0001')
          .where((v) => v.isNotEmpty)
          .toList(),
      rootPath: row['root_path'] as String,
      sourceRoot: row['source_root'] as String?,
      coverPath: row['cover_path'] as String?,
      coverSource: CoverSource.values.firstWhere(
        (s) => s.name == row['cover_source'],
        orElse: () => CoverSource.placeholder,
      ),
      durationSeconds: row['duration_seconds'] as int?,
      trackCount: row['track_count'] as int,
      hasLyric: (row['has_lyric'] as int) == 1,
      hasSubtitle: (row['has_subtitle'] as int) == 1,
      nsfw: row['nsfw'] == null ? null : (row['nsfw'] as int) == 1,
      addedAt: DateTime.fromMillisecondsSinceEpoch(row['added_at'] as int),
    );
  }

  FileNode _nodeFromRow(Map<String, Object?> row) {
    return FileNode(
      id: row['id'] as int,
      workId: row['work_id'] as int,
      isDirectory: (row['is_directory'] as int) == 1,
      isVideoFile: ((row['is_video'] as int?) ?? 0) == 1,
      isSubtitleFile:
          [
            FileClass.subtitle,
            FileClass.lyric,
          ].contains(classifyFile(row['name'] as String)) ||
          (row['name'] as String).toLowerCase().endsWith('.txt'),
      isImageFile: classifyFile(row['name'] as String) == FileClass.image,
      name: row['name'] as String,
      relativePath: row['relative_path'] as String,
      parentPath: row['parent_path'] as String,
      filePath: row['file_path'] as String?,
      durationSeconds: row['duration_seconds'] as int?,
      lyricPath: row['lyric_path'] as String?,
      subtitlePath: row['subtitle_path'] as String?,
    );
  }

  /// 网络封面兜底落盘后更新作品封面（PRD §5.11 封面降级链第 3 级）。
  /// 手动补录 RJ 号（未识别 RJ 作品，2026-09-02）。
  Future<void> updateWorkRjCode(int workId, String rjCode) async {
    await _db.update(
      'works',
      {'rj_code': rjCode},
      where: 'id = ?',
      whereArgs: [workId],
    );
  }

  Future<void> updateWorkCover(int workId, String coverPath) async {
    await _db.update(
      'works',
      {'cover_path': coverPath, 'cover_source': 'network'},
      where: 'id = ?',
      whereArgs: [workId],
    );
  }

  /// 显示字段回填（CV/标题，NetMeta 命中后调用；用户决策 2026-09-01）。
  Future<void> updateWorkDisplayFields(
    int workId, {
    List<String>? vasNames,
    String? title,
  }) async {
    final updates = <String, Object?>{};
    if (vasNames != null && vasNames.isNotEmpty) {
      updates['vas_names'] = vasNames.join('\u0001');
    }
    // 标题仅在本地标题无信息量（纯 RJ 号）时由网络标题补全——本地优先。
    if (title != null && title.isNotEmpty) {
      updates['title'] = title;
    }
    if (updates.isEmpty) return;
    await _db.update('works', updates, where: 'id = ?', whereArgs: [workId]);
  }

  /// 按 RJ 号查作品 id（封面兜底定位）。
  Future<int?> queryWorkIdByRj(String rjCode) async {
    final rows = await _db.query(
      'works',
      columns: ['id'],
      where:
          'UPPER(SUBSTR(rj_code,1,2)) = ? AND CAST(SUBSTR(rj_code,3) AS INTEGER) = ?',
      whereArgs: [
        canonicalWorkKey(rjCode)?.substring(0, 2),
        int.tryParse(canonicalWorkKey(rjCode)?.substring(2) ?? ''),
      ],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['id'] as int;
  }

  // ---- NetMeta 缓存（M11） ----

  // ---- 作品状态（v9）----

  Future<Map<String, dynamic>?> getWorkStatus(String rjCode) async {
    final rows = await _db.query(
      'work_status',
      where: 'rj_code = ?',
      whereArgs: [rjCode],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> setWorkStatus(
    String rjCode,
    String status, {
    int? rating,
  }) async {
    await _db.insert('work_status', {
      'rj_code': rjCode,
      'status': status,
      'rating': rating,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> clearWorkStatus(String rjCode) async {
    await _db.delete('work_status', where: 'rj_code = ?', whereArgs: [rjCode]);
  }

  /// 全部状态（我的页列表用）。
  Future<List<Map<String, dynamic>>> allWorkStatus() async {
    return _db.query('work_status', orderBy: 'updated_at DESC');
  }

  Future<void> updateSourceRoot(int workId, String sourceRoot) async {
    await _db.update(
      'works',
      {'source_root': sourceRoot},
      where: 'id = ?',
      whereArgs: [workId],
    );
  }

  // ---- 本机喜欢（local_likes，v10）----

  Future<bool> isLiked(String rjCode) async {
    final rows = await _db.query(
      'local_likes',
      where: 'rj_code = ?',
      whereArgs: [rjCode],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> setLiked(
    String rjCode,
    String title, {
    required bool liked,
  }) async {
    if (liked) {
      await _db.insert('local_likes', {
        'rj_code': rjCode,
        'title': title,
        'added_at': DateTime.now().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    } else {
      await _db.delete(
        'local_likes',
        where: 'rj_code = ?',
        whereArgs: [rjCode],
      );
    }
  }

  Future<List<Map<String, dynamic>>> allLikes() async {
    return _db.query('local_likes', orderBy: 'added_at DESC');
  }

  /// 全部 NetMeta（本地排序/筛选批量加载，2026-09-02）。
  Future<List<NetMeta>> queryAllNetMeta() async {
    final rows = await _db.rawQuery(
      '''SELECT n.*,i.rj_code AS info_key,i.has_subtitle AS site_has_subtitle,i.caption_language
      FROM net_meta n LEFT JOIN work_online_info i ON i.rj_code=n.rj_code''',
    );
    return rows.map(_netMetaFromRow).toList();
  }

  Future<NetMeta?> queryNetMeta(String rjCode) async {
    final rows = await _db.rawQuery(
      '''SELECT n.*,i.rj_code AS info_key,i.has_subtitle AS site_has_subtitle,i.caption_language
      FROM net_meta n LEFT JOIN work_online_info i ON i.rj_code=n.rj_code WHERE n.rj_code=? LIMIT 1''',
      [rjCode],
    );
    if (rows.isEmpty) return null;
    return _netMetaFromRow(rows.first);
  }

  Future<void> upsertNetMeta(NetMeta meta) async {
    await _db.insert('net_meta', {
      'rj_code': meta.rjCode,
      'work_id': meta.workId,
      'net_title': meta.netTitle,
      'net_title_trans': meta.netTitleTrans,
      'net_circle': meta.netCircle,
      'net_vas': meta.netVas.join('\u0001'),
      'net_tags': meta.netTags.join('\u0001'),
      'net_cover_url': meta.netCoverUrl,
      'net_description': meta.netDescription,
      'net_release': meta.netRelease?.toIso8601String(),
      'net_rate_average': meta.netRateAverage,
      'net_rate_count': meta.netRateCount,
      'net_dl_count': meta.netDlCount,
      'net_review_count': meta.netReviewCount,
      'source': meta.source,
      'fetched_at': meta.fetchedAt.millisecondsSinceEpoch,
      'no_result': meta.noResult ? 1 : 0,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await _db.insert('work_online_info', {
      'rj_code': meta.rjCode,
      'has_subtitle': meta.siteHasSubtitle ? 1 : 0,
      'caption_language': meta.captionLanguage,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> clearNetMeta() async {
    await _db.delete('net_meta');
    await _db.delete('work_online_info');
  }

  NetMeta _netMetaFromRow(Map<String, Object?> row) {
    return NetMeta(
      rjCode: row['rj_code'] as String,
      workId: row['work_id'] as int?,
      siteHasSubtitle: row['site_has_subtitle'] == 1,
      syncFieldsCurrent: row['info_key'] != null,
      captionLanguage: row['caption_language'] as String?,
      netTitle: row['net_title'] as String?,
      netTitleTrans: row['net_title_trans'] as String?,
      netCircle: row['net_circle'] as String?,
      netVas: ((row['net_vas'] as String?) ?? '')
          .split('\u0001')
          .where((s) => s.isNotEmpty)
          .toList(),
      netTags: ((row['net_tags'] as String?) ?? '')
          .split('\u0001')
          .where((s) => s.isNotEmpty)
          .toList(),
      netCoverUrl: row['net_cover_url'] as String?,
      netDescription: row['net_description'] as String?,
      netRelease: DateTime.tryParse((row['net_release'] as String?) ?? ''),
      netRateAverage: row['net_rate_average'] as double?,
      netRateCount: row['net_rate_count'] as int?,
      netDlCount: row['net_dl_count'] as int?,
      netReviewCount: row['net_review_count'] as int?,
      source: row['source'] as String? ?? 'asmr_one',
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(row['fetched_at'] as int),
      noResult: (row['no_result'] as int) == 1,
    );
  }

  // ---- 播放历史（M7，断点续播） ----

  Future<void> upsertHistory(HistoryEntry entry) async {
    // node → work 联查补全 workId。
    int? workId = entry.workId;
    if (workId == null && entry.nodeId != null) {
      final rows = await _db.query(
        'file_nodes',
        columns: ['work_id'],
        where: 'id = ?',
        whereArgs: [entry.nodeId],
        limit: 1,
      );
      workId = rows.isEmpty ? null : rows.first['work_id'] as int;
    }
    await _db.insert('play_history', {
      'track_key': entry.trackKey,
      'node_id': entry.nodeId,
      'work_id': workId,
      'track_title': entry.trackTitle,
      'work_title': entry.workTitle,
      'cover_path': entry.coverPath,
      'artwork_url': entry.artworkUrl,
      'position_ms': entry.positionMs,
      'duration_ms': entry.durationMs,
      'updated_at': entry.updatedAt.millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<HistoryEntry>> queryHistory({int limit = 100}) async {
    final rows = await _db.query(
      'play_history',
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows
        .map(
          (row) => HistoryEntry(
            trackKey: row['track_key'] as String,
            nodeId: row['node_id'] as int?,
            workId: row['work_id'] as int?,
            trackTitle: row['track_title'] as String,
            workTitle: row['work_title'] as String,
            coverPath: row['cover_path'] as String?,
            artworkUrl: row['artwork_url'] as String?,
            positionMs: row['position_ms'] as int,
            durationMs: row['duration_ms'] as int,
            updatedAt: DateTime.fromMillisecondsSinceEpoch(
              row['updated_at'] as int,
            ),
          ),
        )
        .toList();
  }

  Future<void> deleteHistory(String trackKey) =>
      _db.delete('play_history', where: 'track_key = ?', whereArgs: [trackKey]);

  Future<void> clearHistory() => _db.delete('play_history');

  // ---- 播放列表（M7，PRD §5.8） ----

  Future<int> insertPlaylist(String name, {String? description}) async {
    return _db.insert('playlists', {
      'name': name,
      'description': description,
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  /// 重命名：去首尾空白、非空、截到 50 字；改名成功返回 true。
  Future<bool> renamePlaylist(
    int id,
    String name, {
    String? description,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    final limited = trimmed.length > 50 ? trimmed.substring(0, 50) : trimmed;
    final updated = await _db.update(
      'playlists',
      {'name': limited, 'description': ?description},
      where: 'id = ?',
      whereArgs: [id],
    );
    return updated > 0;
  }

  Future<void> deletePlaylist(int id) async {
    await _db.delete(
      'playlist_items',
      where: 'playlist_id = ?',
      whereArgs: [id],
    );
    await _db.delete('playlists', where: 'id = ?', whereArgs: [id]);
  }

  Future<List<Map<String, Object?>>> queryPlaylists() async {
    return _db.rawQuery('''
      SELECT p.*, COUNT(i.id) AS item_count
      FROM playlists p LEFT JOIN playlist_items i ON i.playlist_id = p.id
      GROUP BY p.id ORDER BY p.created_at DESC
    ''');
  }

  /// 列表条目 + 关联作品/节点当前是否还在（file_path 是否存在于磁盘由调用方查）。
  Future<List<Map<String, Object?>>> queryPlaylistItems(int playlistId) async {
    return _db.rawQuery('''
      SELECT i.id, i.playlist_id, i.work_id, i.node_id, i.track_key,
             i.track_title, i.sort_index,
             COALESCE(w.title, i.work_title) AS work_title,
             COALESCE(w.cover_path, i.cover_path) AS cover_path,
             CASE WHEN w.id IS NOT NULL AND n.id IS NOT NULL
                       AND n.is_directory = 0 AND n.is_video = 0
                       AND n.file_path IS NOT NULL
                  THEN 1 ELSE 0 END AS linked,
             n.file_path AS file_path, n.duration_seconds AS duration_seconds
      FROM playlist_items i
      LEFT JOIN works w ON w.id = i.work_id
      LEFT JOIN file_nodes n ON n.id = i.node_id AND n.work_id = i.work_id
      WHERE i.playlist_id = ?
      ORDER BY i.sort_index ASC
    ''', [playlistId]);
  }

  /// 按原 sort_index 插回被移除的条目（撤销用）。
  Future<void> restorePlaylistItem(Map<String, Object?> row) async {
    await _db.insert(
      'playlist_items',
      row,
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  /// 加入播放列表；已在列表中则一动不动。返回 true 表示这次是新加进去的。
  Future<bool> addPlaylistItem(
    int playlistId,
    Map<String, Object?> item,
  ) async {
    final trackKey = item['track_key'] as String?;
    if (trackKey == null || trackKey.isEmpty) {
      throw ArgumentError('playlist item requires track_key');
    }
    final existing = await _db.query(
      'playlist_items',
      columns: ['id'],
      where: 'playlist_id = ? AND track_key = ?',
      whereArgs: [playlistId, trackKey],
      limit: 1,
    );
    if (existing.isNotEmpty) return false;
    final maxRow = await _db.rawQuery(
      'SELECT MAX(sort_index) AS m FROM playlist_items '
      'WHERE playlist_id = ?',
      [playlistId],
    );
    final next = ((maxRow.first['m'] as int?) ?? -1) + 1;
    final rowId = await _db.insert('playlist_items', {
      ...item,
      'playlist_id': playlistId,
      'sort_index': next,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    return rowId != 0;
  }

  /// 包含指定曲目的播放列表 id 集合（添加面板显示“已加入”用）。
  Future<Set<int>> playlistIdsContaining(String trackKey) async {
    if (trackKey.isEmpty) return {};
    final rows = await _db.query(
      'playlist_items',
      columns: ['playlist_id'],
      where: 'track_key = ?',
      whereArgs: [trackKey],
    );
    return {for (final row in rows) row['playlist_id'] as int};
  }

  Future<void> removePlaylistItemByTrack(
    int playlistId,
    String trackKey,
  ) async {
    await _db.delete(
      'playlist_items',
      where: 'playlist_id = ? AND track_key = ?',
      whereArgs: [playlistId, trackKey],
    );
  }

  Future<void> removePlaylistItem(int itemId) async {
    await _db.delete('playlist_items', where: 'id = ?', whereArgs: [itemId]);
  }

  Future<void> reorderPlaylistItems(
    int playlistId,
    List<int> orderedItemIds,
  ) async {
    await _db.transaction((txn) async {
      for (var i = 0; i < orderedItemIds.length; i++) {
        await txn.update(
          'playlist_items',
          {'sort_index': i},
          where: 'id = ?',
          whereArgs: [orderedItemIds[i]],
        );
      }
    });
  }

  // ---- 文件内容指纹（v17，增量扫描）----

  Future<Map<String, LibraryFileState>> loadLibraryFileStates() async {
    final rows = await _db.query('library_file_state');
    return {
      for (final row in rows)
        row['path'] as String: LibraryFileState(
          path: row['path'] as String,
          workRoot: row['work_root'] as String,
          sizeBytes: row['size_bytes'] as int,
          mtimeMs: row['mtime_ms'] as int,
          sampleHash: row['sample_hash'] as String,
          durationSeconds: row['duration_seconds'] as int?,
        ),
    };
  }

  /// 写入本次扫描的指纹，并清掉已不在作品树里的残留行。
  Future<void> saveLibraryFileStates(Iterable<LibraryFileState> states) async {
    await _db.transaction((txn) async {
      final batch = txn.batch();
      for (final s in states) {
        batch.insert('library_file_state', {
          'path': s.path,
          'work_root': s.workRoot,
          'size_bytes': s.sizeBytes,
          'mtime_ms': s.mtimeMs,
          'sample_hash': s.sampleHash,
          'duration_seconds': s.durationSeconds,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
      await txn.rawDelete(
        'DELETE FROM library_file_state WHERE path NOT IN '
        '(SELECT file_path FROM file_nodes WHERE file_path IS NOT NULL)',
      );
    });
  }

  /// 已入库的图片路径：轻量校验时对比目录树，发现新落下或已删掉的封面/插画。
  Future<Set<String>> loadKnownImagePaths() async {
    final rows = await _db.rawQuery(
      'SELECT file_path FROM file_nodes '
      'WHERE is_directory = 0 AND file_path IS NOT NULL',
    );
    final out = <String>{};
    for (final row in rows) {
      final path = row['file_path'] as String?;
      if (path == null) continue;
      if (imageExtensions.contains(p.extension(path).toLowerCase())) {
        out.add(path);
      }
    }
    return out;
  }

  // ---- 字幕库索引（T-H10 / v13）----
  //
  // 表里只存 `library` 源（中央库目录里的文件）。`sidecar`（音轨同目录字幕）
  // 不写这张表：它本来就是 `file_nodes.lyric_path/subtitle_path` 的派生数据，
  // 再存一份等于多一个会漂移的真相来源（重扫后两处不一致）。
  // 合并发生在 Dart 层：查这张表 + 现算 sidecar，见 subtitle_library_service。

  /// 整表替换为 [entries]（一次同步一个事务：清空后批量插）。
  ///
  /// 不做按前缀增量：字幕库条目是"一次扫盘得到的一整个集合"，
  /// 全表替换在一个事务里没有中间态可见，比增量 diff 更不容易留下残行。
  Future<void> replaceSubtitleEntries(List<SubtitleEntry> entries) async {
    await subtitles.serialized(() async {
      final root = entries.firstOrNull?.libraryRoot ?? '';
      final candidate = await subtitles.beginGeneration(root);
      for (var i = 0; i < entries.length; i += 64) {
        await subtitles.stage(
          candidate.generation,
          entries.skip(i).take(64).toList(),
        );
      }
      await subtitles.publish(
        candidate.generation,
        candidate.revision,
        root,
        allowEmpty: true,
      );
    });
  }

  /// 增量落库：只插入/替换给定条目（导入后立刻可见，不必整表重扫）。
  Future<void> upsertSubtitleEntries(List<SubtitleEntry> entries) =>
      subtitles.upsert(entries);

  /// 按路径删行（改名/移动 = 删旧行 + 插新行）。
  Future<void> deleteSubtitleEntriesAt(List<String> paths) =>
      subtitles.remove(paths);

  /// 查中央库条目：可按作品号、子目录（层级浏览一层）、关键词过滤。
  ///
  /// [folder] 传相对库根的一层目录名（'' = 库根直属，null = 不限）。
  /// 层级浏览按 `directory` 精确匹配，不做前缀 LIKE——前缀会把孙子目录
  /// 的内容混进当前层。
  Future<List<SubtitleEntry>> querySubtitleEntries({
    String? workKey,
    String? folder,
    String? keyword,
  }) => subtitles.query(workKey: workKey, folder: folder, keyword: keyword);

  Future<List<SubtitleEntry>> querySubtitleEntriesByMatchKey(
    String matchKey,
  ) async => matchKey.isEmpty ? const [] : subtitles.query(matchKey: matchKey);

  Future<({int count, int bytes})> subtitleLibraryStats() => subtitles.stats();

  Future<void> close() => _db.close();
}
