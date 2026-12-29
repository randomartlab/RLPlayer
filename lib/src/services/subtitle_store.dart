import 'dart:async';
import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/subtitle_entry.dart';
import 'work_identity.dart';
import 'subtitle_matcher.dart';

const subtitleMatchingVersion = 2;

/// Durable assets and rebuildable generations share the existing application DB.
/// No scan ever deletes the active generation. Publishing is one short CAS.
class SubtitleStore {
  SubtitleStore(this.db);
  final Database db;
  Future<void>? _ready;
  Future<void> _tail = Future.value();
  final Map<String, Future<void>> _matchingPreparation = {};
  Future<void>? _matchingUpgrade;

  Future<T> serialized<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<void> ensure() => _ready ??= _initialize().catchError((Object e) {
    _ready = null;
    throw e;
  });

  Future<void> _initialize() async {
    await db.transaction((tx) async {
      await tx.execute('''CREATE TABLE IF NOT EXISTS subtitle_index (
        generation INTEGER NOT NULL, path TEXT NOT NULL, name TEXT NOT NULL,
        directory TEXT NOT NULL, relative_path TEXT NOT NULL, size_bytes INTEGER NOT NULL,
        modified_at INTEGER NOT NULL, source TEXT NOT NULL, extension TEXT NOT NULL,
        work_key TEXT, match_key TEXT NOT NULL, original_name TEXT,
        content_hash TEXT, library_root TEXT,
        PRIMARY KEY(generation,path))''');
      await tx.execute(
        'CREATE INDEX IF NOT EXISTS idx_subtitle_generation_work '
        'ON subtitle_index(generation,work_key,match_key)',
      );
      await tx.execute(
        'CREATE INDEX IF NOT EXISTS idx_subtitle_generation_folder '
        'ON subtitle_index(generation,directory,relative_path)',
      );
      await tx.execute('''CREATE TABLE IF NOT EXISTS subtitle_index_state (
        id INTEGER PRIMARY KEY, active INTEGER NOT NULL DEFAULT 0,
        revision INTEGER NOT NULL DEFAULT 0, root TEXT,
        next_generation INTEGER NOT NULL DEFAULT 1)''');
      final stateColumns = await tx.rawQuery(
        'PRAGMA table_info(subtitle_index_state)',
      );
      for (final column in ['matching_version', 'matching_target']) {
        if (!stateColumns.any((c) => c['name'] == column)) {
          await tx.execute(
            'ALTER TABLE subtitle_index_state ADD COLUMN $column INTEGER NOT NULL DEFAULT 0',
          );
        }
      }
      if (!stateColumns.any((c) => c['name'] == 'matching_after')) {
        await tx.execute(
          "ALTER TABLE subtitle_index_state ADD COLUMN matching_after TEXT NOT NULL DEFAULT ''",
        );
      }
      await tx.execute(
        '''CREATE TABLE IF NOT EXISTS subtitle_bindings (
        path TEXT PRIMARY KEY, work_key TEXT, preferred INTEGER NOT NULL DEFAULT 0)''',
      );
      await tx.execute(
        'CREATE INDEX IF NOT EXISTS idx_subtitle_binding_work ON subtitle_bindings(work_key,path)',
      );
      await _ensureTrackTables(tx);
      await tx.execute(
        '''CREATE TABLE IF NOT EXISTS subtitle_jobs (
        id TEXT PRIMARY KEY, kind TEXT NOT NULL, root TEXT NOT NULL,
        sources TEXT NOT NULL, state TEXT NOT NULL, imported INTEGER NOT NULL DEFAULT 0,
        duplicates INTEGER NOT NULL DEFAULT 0, rejected INTEGER NOT NULL DEFAULT 0,
        errors INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL, detail TEXT)''',
      );
      await tx.execute('''CREATE TABLE IF NOT EXISTS subtitle_job_items (
        job_id TEXT NOT NULL, item_key TEXT NOT NULL, state TEXT NOT NULL,
        payload TEXT NOT NULL, PRIMARY KEY(job_id,item_key))''');
      await tx.execute('''CREATE TABLE IF NOT EXISTS subtitle_archive_receipts (
        source TEXT NOT NULL, position TEXT NOT NULL, path TEXT NOT NULL,
        size_bytes INTEGER NOT NULL, PRIMARY KEY(source,position))''');
      await tx.execute(
        'CREATE INDEX IF NOT EXISTS idx_subtitle_job_state ON subtitle_job_items(job_id,state)',
      );
      final columns = await tx.rawQuery('PRAGMA table_info(subtitle_jobs)');
      if (!columns.any((c) => c['name'] == 'checkpoint')) {
        await tx.execute(
          'ALTER TABLE subtitle_jobs ADD COLUMN checkpoint TEXT',
        );
      }
      if (!columns.any((c) => c['name'] == 'source_identity')) {
        await tx.execute(
          'ALTER TABLE subtitle_jobs ADD COLUMN source_identity TEXT',
        );
      }
      if (!columns.any((c) => c['name'] == 'import_version')) {
        await tx.execute(
          'ALTER TABLE subtitle_jobs ADD COLUMN import_version INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!columns.any((c) => c['name'] == 'alignment_recovery')) {
        await tx.execute(
          'ALTER TABLE subtitle_jobs ADD COLUMN alignment_recovery INTEGER NOT NULL DEFAULT 0',
        );
      }
      await tx.execute(
        'CREATE INDEX IF NOT EXISTS idx_subtitle_job_source ON subtitle_jobs(root,source_identity)',
      );
      final existing = await tx.query('subtitle_index_state', where: 'id=1');
      if (existing.isEmpty) {
        await tx.insert('subtitle_index_state', {
          'id': 1,
          'active': 0,
          'revision': 0,
        });
        await tx.execute('''INSERT OR IGNORE INTO subtitle_index
          (generation,path,name,directory,relative_path,size_bytes,modified_at,
           source,extension,work_key,match_key)
          SELECT 0,path,name,directory,relative_path,size_bytes,modified_at,
           source,extension,work_key,match_key FROM subtitle_entries''');
        // Bounded migration of legacy zero-padded keys, never clears user rows.
        var after = '';
        while (true) {
          final rows = await tx.query(
            'subtitle_index',
            columns: ['path', 'work_key'],
            where: 'generation=0 AND path>?',
            whereArgs: [after],
            orderBy: 'path',
            limit: 128,
          );
          if (rows.isEmpty) break;
          for (final row in rows) {
            await tx.update(
              'subtitle_index',
              {'work_key': canonicalWorkKey(row['work_key'] as String?)},
              where: 'generation=0 AND path=?',
              whereArgs: [row['path']],
            );
          }
          after = rows.last['path'] as String;
        }
      }
    });
  }

  /// Overlay installs repair derived metadata automatically, using durable
  /// keyset pages. No filesystem walk, lyric parsing, deletion or reimport is
  /// needed. A stopped process resumes at the last committed path next launch.
  Future<void> upgradeMatchingIndex({
    void Function(int processed)? onProgress,
  }) async {
    await ensure();
    final version = (await db.query(
      'subtitle_index_state',
      columns: ['matching_version'],
      where: 'id=1',
    )).single['matching_version'];
    // Once repaired, playback must not wait behind a long archive import.
    if (version == subtitleMatchingVersion) return;
    return _matchingUpgrade ??= serialized(() async {
      await ensure();
      var processed = 0;
      while (true) {
        final done = await db.transaction((tx) async {
          final state = (await tx.query(
            'subtitle_index_state',
            where: 'id=1',
          )).single;
          if (state['matching_version'] == subtitleMatchingVersion) return true;
          final generation = state['active'] as int;
          final after = state['matching_target'] == subtitleMatchingVersion
              ? state['matching_after'] as String
              : '';
          final rows = await tx.query(
            'subtitle_index',
            where: 'generation=? AND path>?',
            whereArgs: [generation, after],
            orderBy: 'path',
            limit: 128,
          );
          final batch = tx.batch();
          for (final row in rows) {
            final next = _repairedMetadata(row);
            if (next.entries.every((e) => row[e.key] == e.value)) continue;
            batch.update(
              'subtitle_index',
              next,
              where: 'generation=? AND path=?',
              whereArgs: [generation, row['path']],
            );
            batch.update(
              'subtitle_entries',
              {
                for (final e in next.entries)
                  if (e.key != 'original_name') e.key: e.value,
              },
              where: 'path=?',
              whereArgs: [row['path']],
            );
          }
          await batch.commit(noResult: true);
          final finished = rows.length < 128;
          await tx.update('subtitle_index_state', {
            'matching_target': subtitleMatchingVersion,
            'matching_after': rows.isEmpty ? after : rows.last['path'],
            if (finished) 'matching_version': subtitleMatchingVersion,
          }, where: 'id=1');
          if (finished) {
            await tx.rawUpdate(
              'UPDATE subtitle_index_state SET revision=revision+1 WHERE id=1',
            );
          }
          processed += rows.length;
          return finished;
        });
        onProgress?.call(processed);
        if (done) break;
        await Future<void>.delayed(Duration.zero);
      }
    }).whenComplete(() => _matchingUpgrade = null);
  }

  Map<String, Object?> _repairedMetadata(Map<String, Object?> row) {
    final path = row['path'] as String;
    final storedName = row['name'] as String;
    final original = row['original_name'] as String?;
    final encoded = RegExp(r'^[a-f0-9]{64}_(.+)$').firstMatch(storedName);
    final name = original ?? encoded?.group(1) ?? storedName;
    var relative = (row['relative_path'] as String? ?? '').replaceAll(
      r'\',
      '/',
    );
    final work =
        canonicalWorkKey(row['work_key'] as String?) ??
        workKeyInPath(relative) ??
        workKeyInPath(path);
    final parts = relative.split('/');
    final workIndex = parts.lastIndexWhere(
      (part) => canonicalWorkKey(part) == work && work != null,
    );
    if (workIndex >= 0) relative = parts.sublist(workIndex).join('/');
    if (relative.isEmpty || RegExp(r'/(?:版本)/').hasMatch(relative)) {
      relative = '${work ?? '待关联'}/$name';
    } else if (encoded != null && relative.endsWith(storedName)) {
      relative =
          '${relative.substring(0, relative.length - storedName.length)}$name';
    }
    return {
      'name': original == null && encoded != null ? name : storedName,
      'original_name': original ?? name,
      'relative_path': relative,
      'work_key': work,
      'match_key': subtitleMatchKey(name),
    };
  }

  Map<String, Object?> row(SubtitleEntry e) => {
    ...e.toRow(),
    'work_key': canonicalWorkKey(e.workKey),
    'original_name': e.originalName,
    'content_hash': e.contentHash,
    'library_root': e.libraryRoot,
  };

  Future<({int active, int revision, String? root})> state() async {
    await ensure();
    final s = (await db.query('subtitle_index_state', where: 'id=1')).single;
    return (
      active: s['active'] as int,
      revision: s['revision'] as int,
      root: s['root'] as String?,
    );
  }

  Future<void> upsert(
    List<SubtitleEntry> entries, {
    String? jobId,
    List<Map<String, Object?>>? completed,
  }) async {
    await ensure();
    for (var i = 0; i < entries.length; i += 64) {
      final part = entries.skip(i).take(64).toList();
      await db.transaction((tx) async {
        final active = (await tx.query(
          'subtitle_index_state',
          where: 'id=1',
        )).single['active'];
        final batch = tx.batch();
        for (final entry in part) {
          batch.insert(
            'subtitle_entries',
            entry.toRow(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          batch.insert('subtitle_index', {
            'generation': active,
            ...row(entry),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
        await tx.rawUpdate(
          'UPDATE subtitle_index_state SET revision=revision+1 WHERE id=1',
        );
      });
    }
    if (jobId != null && completed != null) {
      await db.transaction((tx) async {
        for (final item in completed) {
          await tx.insert('subtitle_job_items', {
            'job_id': jobId,
            ...item,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      });
    }
  }

  Future<({int generation, int revision})> beginGeneration(String root) async {
    await ensure();
    return db.transaction((tx) async {
      final state = (await tx.query(
        'subtitle_index_state',
        where: 'id=1',
      )).single;
      final generation = state['next_generation'] as int;
      await tx.update('subtitle_index_state', {
        'next_generation': generation + 1,
      }, where: 'id=1');
      return (generation: generation, revision: state['revision'] as int);
    });
  }

  Future<void> stage(int generation, List<SubtitleEntry> entries) async {
    await ensure();
    await db.transaction((tx) async {
      final batch = tx.batch();
      for (final e in entries) {
        final values = {'generation': generation, ...row(e)};
        final columns = values.keys.toList();
        final args = <Object?>[];
        final placeholders = <String>[];
        for (final column in columns) {
          if ((column == 'relative_path' ||
                  column == 'name' ||
                  column == 'original_name' ||
                  column == 'match_key') &&
              e.contentHash != null) {
            placeholders.add(
              'COALESCE((SELECT old.$column FROM subtitle_index old '
              'JOIN subtitle_index_state s ON old.generation=s.active WHERE old.path=? '
              'AND old.content_hash=? LIMIT 1),?)',
            );
            args.addAll([e.path, e.contentHash, values[column]]);
          } else {
            placeholders.add('?');
            args.add(values[column]);
          }
        }
        batch.rawInsert(
          'INSERT OR REPLACE INTO subtitle_index (${columns.join(',')}) '
          'VALUES (${placeholders.join(',')})',
          args,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> pruneOldGenerations() async {
    await ensure();
    final state = await this.state();
    final rows = await db.rawQuery(
      'SELECT DISTINCT generation FROM subtitle_index WHERE generation<>? ORDER BY generation DESC LIMIT 1',
      [state.active],
    );
    final keep = rows.isEmpty ? -1 : rows.single['generation'] as int;
    while (true) {
      final removed = await db.rawDelete(
        'DELETE FROM subtitle_index WHERE rowid IN (SELECT rowid FROM subtitle_index WHERE generation<>? AND generation<>? LIMIT 128)',
        [state.active, keep],
      );
      if (removed == 0) break;
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> publish(
    int generation,
    int revision,
    String root, {
    bool allowEmpty = false,
  }) async {
    await ensure();
    await db.transaction((tx) async {
      final count =
          Sqflite.firstIntValue(
            await tx.rawQuery(
              'SELECT COUNT(*) FROM subtitle_index WHERE generation=?',
              [generation],
            ),
          ) ??
          0;
      final s = (await tx.query('subtitle_index_state', where: 'id=1')).single;
      if (s['revision'] != revision) throw StateError('索引构建期间字幕库已变化，请重试；旧索引保留');
      final old =
          Sqflite.firstIntValue(
            await tx.rawQuery(
              'SELECT COUNT(*) FROM subtitle_index WHERE generation=?',
              [s['active']],
            ),
          ) ??
          0;
      if (count == 0 && old > 0 && !allowEmpty) {
        throw StateError('新扫描没有发现字幕，已保留原有索引；请检查目录或显式确认清空');
      }
      await tx.update('subtitle_index_state', {
        'active': generation,
        'revision': revision + 1,
        'root': root,
        'matching_version': 0,
        'matching_target': 0,
        'matching_after': '',
      }, where: 'id=1');
    });
  }

  Future<List<SubtitleEntry>> query({
    String? workKey,
    String? matchKey,
    String? folder,
    String? keyword,
    int? limit,
    int offset = 0,
  }) async {
    await ensure();
    final where = ['i.generation=s.active'];
    final args = <Object?>[];
    var source = 'subtitle_index';
    if (workKey != null) {
      // UNION permits the generation/work index on inferred ownership and the
      // binding/work index on explicit ownership. An OR here scanned the whole
      // 100k-row generation for every individual track.
      source = '''(SELECT * FROM subtitle_index
        WHERE generation=(SELECT active FROM subtitle_index_state WHERE id=1) AND work_key=?
        UNION SELECT owned.* FROM subtitle_index owned JOIN subtitle_bindings binding ON binding.path=owned.path
        WHERE owned.generation=(SELECT active FROM subtitle_index_state WHERE id=1) AND binding.work_key=?)''';
      where.add('COALESCE(b.work_key,i.work_key)=?');
      args.addAll(List.filled(3, canonicalWorkKey(workKey)));
    }
    if (matchKey != null) {
      where.add('i.match_key=?');
      args.add(matchKey);
    }
    if (folder != null) {
      where.add('i.directory=?');
      args.add(folder);
    }
    if (keyword != null && keyword.trim().isNotEmpty) {
      where.add(
        '(i.name LIKE ? OR i.relative_path LIKE ? OR COALESCE(b.work_key,i.work_key) LIKE ?)',
      );
      args.addAll(List.filled(3, '%${keyword.trim()}%'));
    }
    final rows = await db.rawQuery(
      '''SELECT i.*,COALESCE(b.work_key,i.work_key) AS resolved_work
      FROM $source i JOIN subtitle_index_state s ON s.id=1
      LEFT JOIN subtitle_bindings b ON b.path=i.path
      WHERE ${where.join(' AND ')} ORDER BY COALESCE(b.preferred,0) DESC,i.modified_at DESC,i.path
      ${limit == null ? '' : 'LIMIT ? OFFSET ?'}''',
      [
        ...args,
        if (limit != null) ...[limit, offset],
      ],
    );
    return rows
        .map(
          (r) => SubtitleEntry.fromRow({...r, 'work_key': r['resolved_work']}),
        )
        .toList();
  }

  Future<List<SubtitleEntry>> matchingCandidates(
    String work,
    String audio, {
    bool includeNumberedAlignment = false,
  }) async {
    if (includeNumberedAlignment) {
      // At most the current work, never the full library. The matcher needs
      // the complete sequence to distinguish translated names from guesses.
      return query(workKey: work);
    }
    final current = await state();
    final key =
        '${current.active}:${current.revision}:${canonicalWorkKey(work)}';
    if (_matchingPreparation.length > 128) _matchingPreparation.clear();
    // Upgrade only derived match keys, once per work/generation, in small
    // batches. Source paths, bindings and the active generation stay intact.
    final pending = _matchingPreparation.putIfAbsent(
      key,
      () => _prepareMatching(work, current.active),
    );
    try {
      await pending;
    } catch (_) {
      _matchingPreparation.remove(key);
      rethrow;
    }
    final out = <String, SubtitleEntry>{};
    for (final matchKey in audioMatchKeys(audio)) {
      for (final entry in await query(workKey: work, matchKey: matchKey)) {
        if (subtitleMatchRank(audio, entry.matchingName) > 0)
          out[entry.path] = entry;
      }
    }
    return out.values.toList();
  }

  Future<void> _prepareMatching(String work, int generation) async {
    var offset = 0;
    while (true) {
      final page = await query(workKey: work, limit: 128, offset: offset);
      final batch = db.batch();
      for (final e in page) {
        final next = subtitleMatchKey(e.matchingName);
        if (next == e.matchKey) continue;
        batch.update(
          'subtitle_index',
          {'match_key': next},
          where:
              'generation=? AND path=? AND generation=(SELECT active FROM subtitle_index_state WHERE id=1)',
          whereArgs: [generation, e.path],
        );
        batch.update(
          'subtitle_entries',
          {'match_key': next},
          where: 'path=?',
          whereArgs: [e.path],
        );
      }
      await batch.commit(noResult: true);
      if (page.length < 128) break;
      offset += page.length;
    }
  }

  Future<List<({String name, int count})>> folders(String folder) async {
    await ensure();
    final prefix = folder.isEmpty ? '' : '$folder/';
    final start = prefix.length + 1;
    final rows = await db.rawQuery(
      '''SELECT
      CASE WHEN instr(substr(i.relative_path,?),'/')>0
      THEN substr(substr(i.relative_path,?),1,instr(substr(i.relative_path,?),'/')-1) END AS child,
      COUNT(*) AS n FROM subtitle_index i JOIN subtitle_index_state s ON s.id=1
      WHERE i.generation=s.active AND substr(i.relative_path,1,?)=?
      GROUP BY child HAVING child IS NOT NULL ORDER BY child''',
      [start, start, start, prefix.length, prefix],
    );
    return rows
        .map((r) => (name: '$prefix${r['child']}', count: r['n'] as int))
        .toList();
  }

  Future<Map<String, ({int lyrics, int subtitles})>> availability() async {
    await ensure();
    final rows = await db.rawQuery(
      '''SELECT COALESCE(b.work_key,i.work_key) AS work,
      SUM(CASE WHEN i.extension='.lrc' THEN 1 ELSE 0 END) AS lyrics,
      SUM(CASE WHEN i.extension<>'.lrc' THEN 1 ELSE 0 END) AS subtitles
      FROM subtitle_index i JOIN subtitle_index_state s ON s.id=1
      LEFT JOIN subtitle_bindings b ON b.path=i.path
      WHERE i.generation=s.active AND COALESCE(b.work_key,i.work_key) IS NOT NULL GROUP BY work''',
    );
    return {
      for (final r in rows)
        r['work'] as String: (
          lyrics: r['lyrics'] as int,
          subtitles: r['subtitles'] as int,
        ),
    };
  }

  Future<({int count, int bytes})> stats() async {
    await ensure();
    final r = (await db.rawQuery(
      '''SELECT COUNT(*) AS n,COALESCE(SUM(i.size_bytes),0) AS bytes
      FROM subtitle_index i JOIN subtitle_index_state s ON s.id=1 WHERE i.generation=s.active''',
    )).single;
    return (count: r['n'] as int, bytes: r['bytes'] as int);
  }

  Future<void> remove(List<String> paths) async {
    await ensure();
    for (var i = 0; i < paths.length; i += 64) {
      final part = paths.skip(i).take(64).toList();
      await db.transaction((tx) async {
        final marks = List.filled(part.length, '?').join(',');
        await tx.rawDelete(
          'DELETE FROM subtitle_index WHERE generation=(SELECT active FROM subtitle_index_state WHERE id=1) AND path IN ($marks)',
          part,
        );
        await tx.rawDelete(
          'DELETE FROM subtitle_entries WHERE path IN ($marks)',
          part,
        );
        await tx.rawUpdate(
          'UPDATE subtitle_index_state SET revision=revision+1 WHERE id=1',
        );
      });
    }
  }

  Future<void> relocate(String oldPath, SubtitleEntry entry) async {
    await ensure();
    await db.transaction((tx) async {
      final active = (await tx.query(
        'subtitle_index_state',
        where: 'id=1',
      )).single['active'];
      final binding = await tx.query(
        'subtitle_bindings',
        where: 'path=?',
        whereArgs: [oldPath],
      );
      await tx.insert('subtitle_index', {
        'generation': active,
        ...row(entry),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await tx.insert(
        'subtitle_entries',
        entry.toRow(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      if (binding.isNotEmpty) {
        await tx.insert('subtitle_bindings', {
          ...binding.single,
          'path': entry.path,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await tx.delete(
          'subtitle_bindings',
          where: 'path=?',
          whereArgs: [oldPath],
        );
      }
      await tx.delete(
        'subtitle_index',
        where: 'generation=? AND path=?',
        whereArgs: [active, oldPath],
      );
      await tx.delete(
        'subtitle_entries',
        where: 'path=?',
        whereArgs: [oldPath],
      );
      await tx.rawUpdate(
        'UPDATE subtitle_index_state SET revision=revision+1 WHERE id=1',
      );
    });
  }

  Future<void> bind(String path, String work) async {
    await ensure();
    await db.transaction((tx) async {
      final key = canonicalWorkKey(work);
      await tx.rawUpdate(
        'UPDATE subtitle_bindings SET preferred=0 WHERE path IN '
        '(SELECT i.path FROM subtitle_index i LEFT JOIN subtitle_bindings b ON b.path=i.path '
        'WHERE i.generation=(SELECT active FROM subtitle_index_state WHERE id=1) '
        'AND COALESCE(b.work_key,i.work_key)=? AND i.match_key=(SELECT match_key FROM subtitle_index WHERE generation=(SELECT active FROM subtitle_index_state WHERE id=1) AND path=?))',
        [key, path],
      );
      await tx.insert('subtitle_bindings', {
        'path': path,
        'work_key': canonicalWorkKey(work),
        'preferred': 1,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await tx.rawUpdate(
        'UPDATE subtitle_index_state SET revision=revision+1 WHERE id=1',
      );
    });
  }

  /// 音轨级持久化：手动关联与调轴各一张表（v1.13.1）。
  ///
  /// 关联是「某条音轨 → 某份字幕文件」，不是作品级绑定：同一个作品里每首
  /// 音轨可能各自选不同的字幕，作品级绑定表达不了。调轴按「音轨 id + 字幕
  /// 路径/URL」分别保存，换字幕不会沿用上一份的轴。
  Future<void> _ensureTrackTables(DatabaseExecutor tx) async {
    await tx.execute(
      "CREATE TABLE IF NOT EXISTS subtitle_track_links ("
      "track_key TEXT PRIMARY KEY, work_key TEXT, audio_name TEXT, "
      "relative_path TEXT, subtitle_path TEXT NOT NULL, "
      "updated_at INTEGER NOT NULL)",
    );
    await tx.execute(
      "CREATE TABLE IF NOT EXISTS subtitle_offsets ("
      "track_key TEXT NOT NULL, subtitle_key TEXT NOT NULL, "
      "offset_ms INTEGER NOT NULL, updated_at INTEGER NOT NULL, "
      "PRIMARY KEY(track_key, subtitle_key))",
    );
  }

  Future<String?> trackLink(String trackKey) async {
    await ensure();
    final rows = await db.query(
      'subtitle_track_links',
      columns: ['subtitle_path'],
      where: 'track_key = ?',
      whereArgs: [trackKey],
      limit: 1,
    );
    final path = rows.firstOrNull?['subtitle_path'] as String?;
    return path != null && path.isNotEmpty ? path : null;
  }

  Future<void> saveTrackLink({
    required String trackKey,
    String? workKey,
    String? audioName,
    String? relativePath,
    required String subtitlePath,
  }) async {
    await ensure();
    await db.insert(
      'subtitle_track_links',
      {
        'track_key': trackKey,
        'work_key': workKey == null ? null : canonicalWorkKey(workKey),
        'audio_name': audioName,
        'relative_path': relativePath,
        'subtitle_path': subtitlePath,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> clearTrackLink(String trackKey) async {
    await ensure();
    await db.delete(
      'subtitle_track_links',
      where: 'track_key = ?',
      whereArgs: [trackKey],
    );
  }

  Future<int> offsetFor(String trackKey, String subtitleKey) async {
    await ensure();
    final rows = await db.query(
      'subtitle_offsets',
      columns: ['offset_ms'],
      where: 'track_key = ? AND subtitle_key = ?',
      whereArgs: [trackKey, subtitleKey],
      limit: 1,
    );
    return (rows.firstOrNull?['offset_ms'] as num?)?.toInt() ?? 0;
  }

  Future<void> saveOffset(
    String trackKey,
    String subtitleKey,
    int offsetMs,
  ) async {
    await ensure();
    if (offsetMs == 0) {
      await clearOffset(trackKey, subtitleKey);
      return;
    }
    await db.insert(
      'subtitle_offsets',
      {
        'track_key': trackKey,
        'subtitle_key': subtitleKey,
        'offset_ms': offsetMs,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> clearOffset(String trackKey, String subtitleKey) async {
    await ensure();
    await db.delete(
      'subtitle_offsets',
      where: 'track_key = ? AND subtitle_key = ?',
      whereArgs: [trackKey, subtitleKey],
    );
  }

  Future<void> putJob(Map<String, Object?> job) async {
    await ensure();
    await db.insert(
      'subtitle_jobs',
      job,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> updateJob(String id, Map<String, Object?> values) async {
    await ensure();
    await db.update(
      'subtitle_jobs',
      {...values, 'updated_at': DateTime.now().millisecondsSinceEpoch},
      where: 'id=?',
      whereArgs: [id],
    );
  }

  Future<List<Map<String, Object?>>> jobs() async {
    await ensure();
    return db.query('subtitle_jobs', orderBy: 'updated_at DESC', limit: 30);
  }

  Future<Map<String, Object?>?> matchingImport(
    String root,
    String identity,
  ) async {
    await ensure();
    return (await db.query(
      'subtitle_jobs',
      where: 'root=? AND source_identity=? AND kind=?',
      whereArgs: [root, identity, 'import'],
      orderBy: 'updated_at DESC',
      limit: 1,
    )).firstOrNull;
  }

  Future<Map<String, Object?>?> importForSources(
    String root,
    String sources,
  ) async {
    await ensure();
    return (await db.query(
      'subtitle_jobs',
      where: 'root=? AND sources=? AND kind=?',
      whereArgs: [root, sources, 'import'],
      orderBy: 'updated_at DESC',
      limit: 1,
    )).firstOrNull;
  }

  /// Verify a completed archive's existing assets in one paged background pass,
  /// without extracting/parsing every payload again. Return null if repaired
  /// import is required (e.g. a user removed a file or index mapping).
  Future<List<Map<String, Object?>>> committedAssets(
    String job, {
    required int afterRow,
  }) async {
    await ensure();
    final rows = await db.query(
      'subtitle_job_items',
      columns: ['rowid', 'payload'],
      where: 'job_id=? AND state=? AND rowid>?',
      whereArgs: [job, 'committed', afterRow],
      orderBy: 'rowid',
      limit: 512,
    );
    final paths = rows
        .map(
          (r) =>
              (jsonDecode(r['payload'] as String)['row'] as Map)['path']
                  as String,
        )
        .toList();
    if (paths.isEmpty) return const [];
    final indexed = (await db.rawQuery(
      'SELECT path FROM subtitle_index WHERE generation=(SELECT active FROM subtitle_index_state WHERE id=1) AND path IN (${List.filled(paths.length, '?').join(',')})',
      paths,
    )).map((r) => r['path']).toSet();
    return rows.indexed
        .map(
          (r) => {
            ...r.$2,
            'indexed_path': indexed.contains(paths[r.$1]) ? paths[r.$1] : null,
          },
        )
        .toList();
  }

  Future<void> prepareItem(
    String job,
    String key,
    Map<String, Object?> payload,
  ) async {
    await ensure();
    await db.insert('subtitle_job_items', {
      'job_id': job,
      'item_key': key,
      'state': 'prepared',
      'payload': jsonEncode(payload),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> prepareBatch(String job, List<Map> items) async {
    await ensure();
    await db.transaction((tx) async {
      final batch = tx.batch();
      _bulkInsert(batch, 'subtitle_job_items', [
        for (final item in items)
          {
            'job_id': job,
            'item_key': item['key'],
            'state': 'prepared',
            'payload': jsonEncode(item),
          },
      ], ignore: true);
      await batch.commit(noResult: true);
    });
  }

  Future<void> commitBatch(
    String job,
    List<Map> items,
    List<SubtitleEntry> entries, {
    Map<String, Object?>? checkpoint,
  }) async {
    await ensure();
    await db.transaction((tx) async {
      final active = (await tx.query(
        'subtitle_index_state',
        where: 'id=1',
      )).single['active'];
      var imported = 0, duplicates = 0;
      final keys = items.map((e) => e['key']).toList();
      final previous = await tx.rawQuery(
        'SELECT item_key,state FROM subtitle_job_items WHERE job_id=? AND item_key IN (${List.filled(keys.length, '?').join(',')})',
        [job, ...keys],
      );
      final pending = previous
          .where((r) => r['state'] != 'committed')
          .map((r) => r['item_key'])
          .toSet();
      for (final item in items) {
        if (pending.remove(item['key'])) {
          if (item['existing'] == true) {
            duplicates++;
          } else {
            imported++;
          }
        }
      }
      final batch = tx.batch();
      _bulkInsert(batch, 'subtitle_index', [
        for (final entry in entries) {'generation': active, ...row(entry)},
      ]);
      _bulkInsert(batch, 'subtitle_entries', [
        for (final entry in entries) entry.toRow(),
      ]);
      batch.rawUpdate(
        'UPDATE subtitle_job_items SET state=? WHERE job_id=? AND item_key IN (${List.filled(keys.length, '?').join(',')})',
        ['committed', job, ...keys],
      );
      final receipts = <Map<String, Object?>>[];
      for (final item in items) {
        if (item['recovered'] == true)
          batch.update(
            'subtitle_job_items',
            {'state': 'committed', 'payload': jsonEncode(item)},
            where: 'job_id=? AND item_key=?',
            whereArgs: [job, item['key']],
          );
        final source = item['receipt_source'];
        final cursor = item['cursor'] as Map?;
        if (source is String && cursor != null) {
          final row = item['row'] as Map;
          receipts.add({
            'source': source,
            'position': archivePosition(cursor),
            'path': row['path'],
            'size_bytes': row['size_bytes'],
          });
        }
      }
      _bulkInsert(batch, 'subtitle_archive_receipts', receipts);
      await batch.commit(noResult: true);
      await tx.rawUpdate(
        'UPDATE subtitle_jobs SET imported=imported+?,duplicates=duplicates+?,updated_at=?'
        '${checkpoint == null ? '' : ',checkpoint=?'} WHERE id=?',
        [
          imported,
          duplicates,
          DateTime.now().millisecondsSinceEpoch,
          if (checkpoint != null) jsonEncode(checkpoint),
          job,
        ],
      );
      await tx.rawUpdate(
        'UPDATE subtitle_index_state SET revision=revision+1 WHERE id=1',
      );
      // Job counters include no more than one acknowledgement per item.
    });
  }

  static String archivePosition(Map cursor) =>
      '${cursor['source']}:${(cursor['stack'] as List).join('.')}';

  Future<bool> hasArchiveReceipts(String source) async => (await db.query(
    'subtitle_archive_receipts',
    columns: ['source'],
    where: 'source=?',
    whereArgs: [source],
    limit: 1,
  )).isNotEmpty;

  Future<Map<String, Object?>> archiveReceipts(
    String source,
    List<String> positions,
  ) async {
    await ensure();
    if (positions.isEmpty) return {};
    final rows = await db.rawQuery(
      '''SELECT r.position,r.path,r.size_bytes FROM subtitle_archive_receipts r
      JOIN subtitle_index i ON i.path=r.path AND i.generation=(SELECT active FROM subtitle_index_state WHERE id=1)
      WHERE r.source=? AND r.position IN (${List.filled(positions.length, '?').join(',')})''',
      [source, ...positions],
    );
    return {
      for (final row in rows)
        row['position'] as String: {
          'path': row['path'],
          'size': row['size_bytes'],
        },
    };
  }

  Future<void> seedArchiveReceipts(
    String job,
    String source, {
    bool rootOnly = false,
  }) async {
    var after = 0;
    while (true) {
      final page = await committedAssets(job, afterRow: after);
      if (page.isEmpty) return;
      final batch = db.batch();
      for (final saved in page) {
        if (saved['indexed_path'] == null) continue;
        final item = jsonDecode(saved['payload'] as String) as Map;
        final cursor = item['cursor'] as Map?;
        if (cursor == null) continue;
        final row = item['row'] as Map;
        if (rootOnly &&
            row['relative_path'] !=
                '${row['work_key'] ?? '待关联'}/${row['name']}')
          continue;
        batch.insert('subtitle_archive_receipts', {
          'source': source,
          'position': archivePosition(cursor),
          'path': row['path'],
          'size_bytes': row['size_bytes'],
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await batch.commit(noResult: true);
      after = page.last['rowid'] as int;
    }
  }

  Future<void> recordSkipped(
    String job,
    int count,
    Map<String, Object?>? cursor,
  ) async {
    await db.rawUpdate(
      'UPDATE subtitle_jobs SET duplicates=duplicates+?,updated_at=?${cursor == null ? '' : ',checkpoint=?'} WHERE id=?',
      [
        count,
        DateTime.now().millisecondsSinceEpoch,
        if (cursor != null) jsonEncode(cursor),
        job,
      ],
    );
  }

  Future<Map<String, Object?>?> job(String id) async {
    await ensure();
    return (await db.query(
      'subtitle_jobs',
      where: 'id=?',
      whereArgs: [id],
    )).firstOrNull;
  }

  Future<List<Map<String, Object?>>> prepared(String job) async {
    await ensure();
    return db.query(
      'subtitle_job_items',
      where: 'job_id=? AND state=?',
      whereArgs: [job, 'prepared'],
      orderBy: 'rowid',
      limit: 64,
    );
  }

  Future<void> finishItem(String job, String key) async {
    await ensure();
    await db.update(
      'subtitle_job_items',
      {'state': 'committed'},
      where: 'job_id=? AND item_key=?',
      whereArgs: [job, key],
    );
  }
}

/// Fewer SQL statements and platform messages, with a conservative 900 bind
/// parameter budget compatible with older Android SQLite builds.
void _bulkInsert(
  Batch batch,
  String table,
  List<Map<String, Object?>> rows, {
  bool ignore = false,
}) {
  if (rows.isEmpty) return;
  final columns = rows.first.keys.toList();
  final size = (900 ~/ columns.length).clamp(1, 128);
  final placeholders = '(${List.filled(columns.length, '?').join(',')})';
  for (var start = 0; start < rows.length; start += size) {
    final part = rows.skip(start).take(size).toList();
    batch.rawInsert(
      'INSERT OR ${ignore ? 'IGNORE' : 'REPLACE'} INTO $table (${columns.join(',')}) VALUES ${List.filled(part.length, placeholders).join(',')}',
      [
        for (final row in part)
          for (final column in columns) row[column],
      ],
    );
  }
}
