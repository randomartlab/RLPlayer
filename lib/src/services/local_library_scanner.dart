import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/library_file_state.dart';
import '../models/work.dart';
import 'file_change_guard.dart';
import 'scan_rules.dart';
import 'subtitle_matcher.dart';
import 'subtitle_formats.dart';

/// 一次 `scanRoots` 的计数与跳过记录。
class ScanSummary {
  int rootsScanned = 0;
  int directoriesVisited = 0;
  int entriesSeen = 0;
  int audioFilesSeen = 0;
  int audioFilesChanged = 0;
  int audioFilesUnchanged = 0;
  int tinyAudioSkipped = 0;
  int worksBuilt = 0;
  int duplicateWorksMerged = 0;
  int skippedDirectories = 0;
  final List<String> skippedPaths = [];
  String? failedPath;
}

/// 穿透扫描引擎（PRD §5.9）。
///
/// 识别完全离线、不依赖任何网络：
/// - 递归下钻全部层级子目录发现 RJ 作品文件夹（验收 #17）；
/// - RJ 号取值优先级：①表层文件夹名 > ②metadata.json > ③内部文件兜底（决策 5）；
/// - 单文件夹内识别音频/歌词/字幕/封面并做同名自动关联；
/// - 封面 5 级降级链（本地图片 → 内嵌 → 占位；网络兜底属 M11）。
class LocalLibraryScanner {
  LocalLibraryScanner({this.embeddedCoverDir});

  /// 内嵌封面提取落盘目录（app 支持目录下 covers/）。
  final Directory? embeddedCoverDir;

  ScanSummary _summary = ScanSummary();

  /// 最近一次 `scanRoots` 的计数（每次调用开头换新实例）。
  ScanSummary get summary => _summary;

  /// 扫描进度回调。
  void Function(String currentPath, int foundWorks)? onProgress;

  /// 最近一次成功进入的目录；致命错误时记到 [ScanSummary.failedPath]。
  String? _lastVisitedPath;

  /// 取消标记；外部置 true 后扫描尽快收尾。
  bool cancelled = false;

  final Set<String> _embeddedCoverWritten = {};

  /// 上次扫描持久化的文件指纹（path → 状态），由调用方从数据库注入。
  final Map<String, LibraryFileState> knownFileStates = {};

  /// 本次扫描得到的文件指纹（path → 状态），扫描成功后由调用方写库。
  final Map<String, LibraryFileState> fileStates = {};

  /// 首尾各取 64KB 做抽样哈希；不足 64KB 的文件整份参与哈希。
  Future<String> _sampleHash(File file, int size) =>
      FileChangeGuard.sampleHash(file, size);

  void _recordSkipped(String path) {
    _summary.skippedDirectories++;
    if (_summary.skippedPaths.length < 20) _summary.skippedPaths.add(path);
    debugPrint('[KikoScan] 跳过不可读目录 $path');
  }

  /// 穿透扫描多个根目录，返回全部识别结果。
  ///
  /// 同一 `rootPath` 被多个扫描根命中时只保留来源根更具体（路径更长）的那条，
  /// 避免整盘根与子目录根同时存在时第二次写入撞唯一索引。
  Future<List<ScannedWork>> scanRoots(List<String> rootPaths) async {
    _summary = ScanSummary();
    _lastVisitedPath = null;
    fileStates.clear();
    final works = <ScannedWork>[];
    final byRootPath = <String, int>{};
    for (final rootPath in rootPaths) {
      final root = Directory(rootPath);
      final exists = await root.exists();
      debugPrint('[KikoScan] root=$rootPath exists=$exists');
      if (!exists) throw FileSystemException('扫描目录暂不可用，保留原有作品库', rootPath);
      _summary.rootsScanned++;
      try {
        final rootWorks = <ScannedWork>[];
        await _scanDirectory(root, rootWorks, isRoot: true);
        for (final w in rootWorks) {
          w.sourceRoot = rootPath;
          final existing = byRootPath[w.rootPath];
          if (existing == null) {
            byRootPath[w.rootPath] = works.length;
            works.add(w);
          } else {
            final kept = works[existing].sourceRoot?.length ?? 0;
            if ((w.sourceRoot?.length ?? 0) > kept) works[existing] = w;
            _summary.duplicateWorksMerged++;
          }
        }
      } catch (e, stack) {
        // 根目录本身不可用时整次失败、不写库，避免部分结果误删旧作品。
        debugPrint('[KikoScan] 根目录扫描失败 root=$rootPath: $e');
        debugPrintStack(stackTrace: stack, maxFrames: 6);
        _summary.failedPath = _lastVisitedPath;
        rethrow;
      }
      if (cancelled) break;
    }
    debugPrint('[KikoScan] 扫描完成，共 ${works.length} 个作品');
    return works;
  }

  Future<void> _scanDirectory(
    Directory directory,
    List<ScannedWork> works, {
    bool isRoot = false,
  }) async {
    if (cancelled) return;

    if (await File(p.join(directory.path, '.rlplayer-incomplete')).exists())
      return;
    final List<FileSystemEntity> entries;
    try {
      entries = await _listEntries(directory);
    } on FileSystemException {
      if (isRoot) {
        _lastVisitedPath = directory.path;
        rethrow;
      }
      _recordSkipped(directory.path);
      return;
    }
    _lastVisitedPath = directory.path;
    _summary.directoriesVisited++;
    _summary.entriesSeen += entries.length;
    final dirs = entries.whereType<Directory>().toList();
    final files = entries.whereType<File>().toList();
    final folderName = p.basename(directory.path);

    debugPrint(
      '[KikoScan] dir=$folderName entries=${entries.length} '
      'audio=${files.where((f) => classifyFile(p.basename(f.path)) == FileClass.audio).length}',
    );

    onProgress?.call(directory.path, works.length);

    // ① 表层文件夹名含 RJ 号 → 作品层，不再向下找 RJ（PRD 决策 5）。
    if (parseRjInfo(folderName) != null) {
      final work = await _buildWork(
        directory,
        files: files,
        dirs: dirs,
        rjFromFolder: parseRjInfo(folderName),
      );
      if (work != null) {
        _summary.worksBuilt++;
        debugPrint(
          '[KikoScan] 作品=${work.rjCode ?? work.title} '
          'tracks=${work.trackCount} cover=${work.coverSource.name}',
        );
        works.add(work);
      }
      return;
    }

    // ② metadata.json（Kikoeru 导出格式）存在 → 作品。
    final hasMetadata = files.any(
      (f) => classifyFile(p.basename(f.path)) == FileClass.metadata,
    );
    if (hasMetadata) {
      final work = await _buildWork(directory, files: files, dirs: dirs);
      if (work != null) {
        _summary.worksBuilt++;
        works.add(work);
      }
      return;
    }

    // ③ 含音频或视频文件 → 以文件夹名为标题的待整理作品（不再下钻）。
    //（2026-09-05：视频音声（视频+图片、无音频）也应纳入。）
    final hasMedia = files.any((f) {
      final k = classifyFile(p.basename(f.path));
      return k == FileClass.audio || k == FileClass.video;
    });
    if (hasMedia) {
      final work = await _buildWork(directory, files: files, dirs: dirs);
      if (work != null) {
        _summary.worksBuilt++;
        works.add(work);
      }
      return;
    }

    // 无音频、无 metadata → 继续下钻子目录（穿透扫描）。
    for (final dir in dirs) {
      await _scanDirectory(dir, works);
      if (cancelled) return;
    }
  }

  Future<List<FileSystemEntity>> _listEntries(Directory directory) async {
    final entries = <FileSystemEntity>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (isHiddenEntry(p.basename(entity.path))) continue;
      entries.add(entity);
    }
    return entries;
  }

  /// 在作品文件夹内完成识别与组装（递归全部子目录，PRD §5.9.2）。
  Future<ScannedWork?> _buildWork(
    Directory workDir, {
    required List<File> files,
    required List<Directory> dirs,
    RjInfo? rjFromFolder,
  }) async {
    // ---- 1. 递归收集文件 ----
    final audioFiles = <File>[];
    final videoFiles = <File>[];
    final sidecarFiles = <File>[]; // lrc / vtt / srt
    final textCandidates = <File>[];
    final imageFiles = <File>[];
    File? metadataFile;

    void classify(File file) {
      switch (classifyFile(p.basename(file.path))) {
        case FileClass.audio:
          audioFiles.add(file);
        case FileClass.video:
          videoFiles.add(file);
        case FileClass.lyric || FileClass.subtitle:
          sidecarFiles.add(file);
        case FileClass.image:
          imageFiles.add(file);
        case FileClass.metadata:
          metadataFile ??= file;
        case FileClass.other:
          if (file.path.toLowerCase().endsWith('.txt'))
            textCandidates.add(file);
          break;
      }
    }

    for (final file in files) {
      classify(file);
    }
    await _collectRecursive(dirs, classify);

    // Plain translated scripts are common beside VTT. TXT enters the subtitle
    // list only after bounded content validation; readme files stay excluded.
    for (final file in textCandidates) {
      try {
        if (!audioFiles.any(
          (audio) =>
              subtitleMatchRank(p.basename(audio.path), p.basename(file.path)) >
              0,
        ))
          continue;
        if (await file.length() > 8 * 1024 * 1024) continue;
        final text = decodeTextWithFallback(await file.readAsBytes());
        final lyrics = text == null
            ? null
            : parseSubtitle(text, filePath: file.path);
        if (lyrics != null && !lyrics.isEmpty) sidecarFiles.add(file);
      } catch (_) {
        /* One unreadable script cannot block the work. */
      }
    }

    if (audioFiles.isEmpty && videoFiles.isEmpty) return null;

    // ---- 2. metadata.json 解析（Kikoeru 格式，PRD §5.9.2 字段映射） ----
    Map<String, dynamic>? metadata;
    if (metadataFile != null) {
      try {
        metadata = _tryParseJson(await _readText(metadataFile!));
      } on FileSystemException {
        debugPrint('[KikoScan] 跳过不可读元数据 ${metadataFile!.path}');
      }
    }

    // ---- 3. RJ 号仲裁：表层文件夹名 > metadata.json > 内部文件兜底 ----
    String? rjCode = rjFromFolder?.code;
    rjCode ??= _rjFromMetadata(metadata);

    // ---- 4. 音轨时长提取（元数据读取；失败标记未知） ----
    // 逐文件指纹判定：大小 + 首尾抽样哈希都一致才复用旧时长，否则重读元数据。
    // 同路径替换混音（大小、修改时间都可能不变）靠抽样哈希识别。
    final durations = <File, int?>{};
    final keepAudio = <File>[];
    for (final audio in audioFiles) {
      _lastVisitedPath = audio.path;
      _summary.audioFilesSeen++;
      final int size;
      final int mtimeMs;
      try {
        final stat = await audio.stat();
        size = stat.size;
        mtimeMs = stat.modified.millisecondsSinceEpoch;
      } on FileSystemException {
        // 单个音频不可读（权限/被删除/IO 错误）只跳过该文件，不阻断整个作品。
        debugPrint('[KikoScan] 跳过不可读音频 ${audio.path}');
        continue;
      }
      String sampleHash;
      try {
        sampleHash = await _sampleHash(audio, size);
      } on FileSystemException {
        debugPrint('[KikoScan] 跳过不可读音频 ${audio.path}');
        continue;
      }
      final known = knownFileStates[audio.path];
      final unchanged =
          known != null &&
          known.sizeBytes == size &&
          known.sampleHash.isNotEmpty &&
          known.sampleHash == sampleHash &&
          known.mtimeMs == mtimeMs;
      int? durationSeconds;
      if (unchanged) {
        durationSeconds = known.durationSeconds;
        _summary.audioFilesUnchanged++;
      } else {
        _summary.audioFilesChanged++;
        try {
          final meta = readMetadata(audio);
          durationSeconds = meta.duration?.inSeconds;
        } catch (_) {
          // 时长提取失败 → 未知；首次播放后回写。
        }
      }
      if (isTinyAudio(size, durationSeconds)) {
        _summary.tinyAudioSkipped++;
        continue; // 小文件过滤
      }
      durations[audio] = durationSeconds;
      keepAudio.add(audio);
      fileStates[audio.path] = LibraryFileState(
        path: audio.path,
        workRoot: workDir.path,
        sizeBytes: size,
        mtimeMs: mtimeMs,
        sampleHash: sampleHash,
        durationSeconds: durationSeconds,
      );
    }
    audioFiles
      ..clear()
      ..addAll(keepAudio);
    if (audioFiles.isEmpty && videoFiles.isEmpty) return null;

    if (rjCode == null) {
      // ③ 兜底：内部音频文件名含 RJ 号。
      for (final audio in audioFiles) {
        final info = parseRjInfo(p.basename(audio.path));
        if (info != null) {
          rjCode = info.code;
          break;
        }
      }
    }

    // ---- 5. 标题：metadata.title > 文件夹名（去 RJ 前缀） ----
    final folderName = p.basename(workDir.path);
    var title = _stringOf(metadata?['title']);
    if (title == null || title.trim().isEmpty) {
      title = rjFromFolder != null && rjFromFolder.title.isNotEmpty
          ? rjFromFolder.title
          : folderName;
    }

    // ---- 6. 歌词/字幕同名自动关联（按目录分组） ----
    final lyricMap = <File, File>{};
    final subtitleMap = <File, File>{};
    final byDirAudio = <String, List<File>>{};
    final byDirLyrics = <String, List<File>>{};
    final byDirSubtitles = <String, List<File>>{};
    for (final audio in audioFiles) {
      byDirAudio.putIfAbsent(audio.parent.path, () => []).add(audio);
    }
    for (final sidecar in sidecarFiles) {
      final kind = classifyFile(p.basename(sidecar.path));
      if (kind == FileClass.lyric) {
        byDirLyrics.putIfAbsent(sidecar.parent.path, () => []).add(sidecar);
      } else if (kind == FileClass.subtitle ||
          sidecar.path.toLowerCase().endsWith('.txt')) {
        byDirSubtitles.putIfAbsent(sidecar.parent.path, () => []).add(sidecar);
      }
    }
    for (final entry in byDirAudio.entries) {
      final dirPath = entry.key;
      final audioNames = entry.value.map((f) => p.basename(f.path)).toList();

      final lyricNames = (byDirLyrics[dirPath] ?? const [])
          .map((f) => p.basename(f.path))
          .toList();
      final lyricAssoc = associateSameName(audioNames, lyricNames);
      for (final audio in entry.value) {
        final lyricName = lyricAssoc[p.basename(audio.path)];
        if (lyricName != null) {
          lyricMap[audio] = File(p.join(dirPath, lyricName));
        }
      }

      final subtitleNames = (byDirSubtitles[dirPath] ?? const [])
          .map((f) => p.basename(f.path))
          .toList();
      final subtitleAssoc = associateSameName(audioNames, subtitleNames);
      for (final audio in entry.value) {
        final subtitleName = subtitleAssoc[p.basename(audio.path)];
        if (subtitleName != null) {
          subtitleMap[audio] = File(p.join(dirPath, subtitleName));
        }
      }
    }

    // Dedicated caption folders are common. Only cross directories if the
    // audio name is unique in this work; duplicate disc names stay isolated.
    final audioPaths = audioFiles
        .map((f) => p.relative(f.path, from: workDir.path))
        .toList();
    for (final audio in audioFiles) {
      final relative = p.relative(audio.path, from: workDir.path);
      for (final kind in [FileClass.lyric, FileClass.subtitle]) {
        final target = kind == FileClass.lyric ? lyricMap : subtitleMap;
        if (target.containsKey(audio)) continue;
        final options = sidecarFiles
            .where(
              (f) =>
                  classifyFile(p.basename(f.path)) == kind ||
                  (kind == FileClass.subtitle &&
                      f.path.toLowerCase().endsWith('.txt')),
            )
            .toList();
        final matched = matchSubtitlePath(
          relative,
          options,
          pathOf: (f) => p.relative(f.path, from: workDir.path),
          audioPaths: audioPaths,
        );
        if (matched != null) target[audio] = matched;
      }
    }

    // ---- 7. 封面 5 级降级链（本地图片 → 内嵌 → 占位） ----
    final audioBases = audioFiles
        .map((f) => p.basenameWithoutExtension(f.path).toLowerCase())
        .toSet();
    final coverCandidates = <CoverCandidate>[];
    final readableImages = <File>[];
    for (final image in imageFiles) {
      _lastVisitedPath = image.path;
      final int imageBytes;
      try {
        imageBytes = await image.length();
      } on FileSystemException {
        // 单个封面/图片不可读只跳过该候选，继续走后续封面降级链。
        debugPrint('[KikoScan] 跳过不可读封面 ${image.path}');
        continue;
      }
      readableImages.add(image);
      coverCandidates.add(
        CoverCandidate(
          relativePath: p.relative(image.path, from: workDir.path),
          absolutePath: image.path,
          baseName: p.basenameWithoutExtension(image.path).toLowerCase(),
          sizeBytes: imageBytes,
          depth: p
              .relative(image.parent.path, from: workDir.path)
              .split(p.separator)
              .length,
          sameNameAsAudio: audioBases.contains(
            p.basenameWithoutExtension(image.path).toLowerCase(),
          ),
        ),
      );
    }
    imageFiles
      ..clear()
      ..addAll(readableImages);
    // metadata 指明的封面路径优先（PRD：本地无图片文件时）。
    String? coverPath = pickLocalCover(coverCandidates);
    if (coverPath == null && metadata != null) {
      final mainCover = _stringOf(metadata['mainCover']);
      if (mainCover != null) {
        final candidate = File(p.join(workDir.path, mainCover));
        try {
          if (await candidate.exists()) coverPath = candidate.path;
        } on FileSystemException {
          debugPrint('[KikoScan] 跳过不可读封面 ${candidate.path}');
        }
      }
    }
    var coverSource = CoverSource.localFile;
    if (coverPath == null) {
      // 优先级 4：音频内嵌封面提取落盘（纯视频作品跳过）。
      if (audioFiles.isNotEmpty) {
        coverPath = await _extractEmbeddedCover(audioFiles, workDir.path);
      }
      coverSource = coverPath != null
          ? CoverSource.embedded
          : CoverSource.placeholder;
    }

    // ---- 8. 构建文件树（目录 + 音轨，自然排序） ----
    final nodes = _buildNodes(
      workDir,
      audioFiles,
      durations,
      videoFiles: videoFiles,
      extraFiles: [...sidecarFiles, ...imageFiles],
      lyricMap: lyricMap,
      subtitleMap: subtitleMap,
    );

    // ---- 9. 汇总（全部时长未知时总时长为 null，不崩溃）----
    final knownDurations = durations.values.whereType<int>().toList();
    final totalDuration = knownDurations.isEmpty
        ? null
        : knownDurations.reduce((a, b) => a + b);

    return ScannedWork(
      rjCode: rjCode,
      onlineWorkId: metadata?['rlplayer'] is Map
          ? int.tryParse('${metadata!['rlplayer']['work_id']}')
          : null,
      title: title,
      circleName: _stringOf(
        (metadata?['circle'] as Map<String, dynamic>?)?['name'],
      ),
      vasNames: _stringsOf(metadata?['vas']),
      tags: _stringsOf(metadata?['tags']),
      rootPath: workDir.path,
      coverPath: coverPath,
      coverSource: coverSource,
      durationSeconds: totalDuration,
      trackCount: audioFiles.length + videoFiles.length,
      hasLyric: lyricMap.isNotEmpty,
      hasSubtitle: subtitleMap.isNotEmpty,
      nsfw: _boolOf(metadata?['nsfw']),
      nodes: nodes,
    );
  }

  Future<void> _collectRecursive(
    List<Directory> dirs,
    void Function(File) onFile,
  ) async {
    for (final dir in dirs) {
      if (cancelled) return;
      final List<FileSystemEntity> entries;
      try {
        entries = await _listEntries(dir);
      } on FileSystemException {
        _recordSkipped(dir.path);
        continue;
      }
      for (final entry in entries) {
        if (entry is File) {
          onFile(entry);
        } else if (entry is Directory) {
          await _collectRecursive([entry], onFile);
        }
      }
    }
  }

  /// 构建文件树：仅保留包含音轨的目录链，目录与音轨同级自然排序。
  List<ScannedNode> _buildNodes(
    Directory workDir,
    List<File> audioFiles,
    Map<File, int?> durations, {
    List<File> videoFiles = const [],
    List<File> extraFiles = const [],
    required Map<File, File> lyricMap,
    required Map<File, File> subtitleMap,
  }) {
    final nodes = <ScannedNode>[];

    // 包含媒体（音频/视频）的目录集合（含其祖先链）。
    final dirsWithMedia = <String>{};
    final allMedia = <File>[...audioFiles, ...videoFiles, ...extraFiles];
    for (final media in allMedia) {
      var dir = media.parent.path;
      while (dir.length > workDir.path.length && dir.startsWith(workDir.path)) {
        dirsWithMedia.add(dir);
        dir = p.dirname(dir);
      }
    }

    for (final dir in dirsWithMedia) {
      nodes.add(
        ScannedNode(
          isDirectory: true,
          name: p.basename(dir),
          relativePath: p.relative(dir, from: workDir.path),
          // p.relative(工作目录自身) 返回 '.'，归一为 ''（根）。
          parentPath: _normalizeRelative(p.dirname(dir), workDir.path),
        ),
      );
    }
    for (final audio in audioFiles) {
      nodes.add(
        ScannedNode(
          isDirectory: false,
          name: p.basename(audio.path),
          relativePath: p.relative(audio.path, from: workDir.path),
          parentPath: _normalizeRelative(audio.parent.path, workDir.path),
          filePath: audio.path,
          durationSeconds: durations[audio],
          lyricPath: lyricMap[audio]?.path,
          subtitlePath: subtitleMap[audio]?.path,
        ),
      );
    }
    for (final video in videoFiles) {
      nodes.add(
        ScannedNode(
          isDirectory: false,
          name: p.basename(video.path),
          relativePath: p.relative(video.path, from: workDir.path),
          parentPath: _normalizeRelative(video.parent.path, workDir.path),
          filePath: video.path,
          isVideoFile: true,
        ),
      );
    }

    for (final file in extraFiles) {
      nodes.add(
        ScannedNode(
          isDirectory: false,
          name: p.basename(file.path),
          relativePath: p.relative(file.path, from: workDir.path),
          parentPath: _normalizeRelative(file.parent.path, workDir.path),
          filePath: file.path,
        ),
      );
    }
    nodes.sort(compareNode);
    return nodes;
  }

  /// 相对路径归一：工作目录自身（'.'）返回 ''（根）。
  /// POSIX p.relative(x, from: x) 返回 '.'，历史数据中 parent_path 存过 '.'。
  static String _normalizeRelative(String path, String from) {
    final result = p.relative(path, from: from);
    return result == '.' ? '' : result;
  }

  /// 目录在前、同级自然排序。
  static int compareNode(ScannedNode a, ScannedNode b) {
    final dirCompare = (a.isDirectory ? 0 : 1).compareTo(b.isDirectory ? 0 : 1);
    if (dirCompare != 0) return dirCompare;
    final natural = compareNatural(a.name, b.name);
    if (natural != 0) return natural;
    return a.relativePath.compareTo(b.relativePath);
  }

  Future<String?> _extractEmbeddedCover(
    List<File> audioFiles,
    String workDirPath,
  ) async {
    final coverDir = embeddedCoverDir;
    if (coverDir == null) return null;

    for (final audio in audioFiles) {
      try {
        final metadata = readMetadata(audio, getImage: true);
        final pictures = metadata.pictures;
        if (pictures.isEmpty) continue;

        final picture = pictures.first;
        final bytes = picture.bytes;
        if (bytes.isEmpty) continue;

        final ext = switch (picture.mimetype) {
          'image/png' => '.png',
          'image/webp' => '.webp',
          _ => '.jpg',
        };
        final key = _coverKey(workDirPath);
        if (_embeddedCoverWritten.contains(key)) return _lastEmbeddedPath;
        final file = File(p.join(coverDir.path, '$key$ext'));
        await file.writeAsBytes(bytes, flush: true);
        _embeddedCoverWritten.add(key);
        _lastEmbeddedPath = file.path;
        return file.path;
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  String? _lastEmbeddedPath;

  /// 清理本次扫描之外的内嵌封面文件（扫描开始时调用）。
  Future<void> cleanOrphanEmbeddedCovers() async {
    final coverDir = embeddedCoverDir;
    if (coverDir == null) return;
    if (!await coverDir.exists()) return;
    await for (final entity in coverDir.list()) {
      if (entity is File) {
        final base = p.basenameWithoutExtension(entity.path);
        if (!_embeddedCoverWritten.contains(base)) {
          await entity.delete().catchError((_) => entity);
        }
      }
    }
  }

  String _coverKey(String workDirPath) {
    // 目录路径哈希做封面文件名，避免特殊字符问题。
    return workDirPath.hashCode.toRadixString(36).replaceAll('-', 'm');
  }

  String? _rjFromMetadata(Map<String, dynamic>? metadata) {
    if (metadata == null) return null;
    final sourceKey = _stringOf(metadata['source_id']);
    if (sourceKey != null) {
      final source = parseRjInfo(sourceKey);
      if (source != null) return source.code;
    }
    final id = metadata['id'];
    if (id is num && id > 0) {
      return 'RJ${id.toString().padLeft(6, '0')}';
    }
    final sourceId = _stringOf(metadata['source_id']);
    if (sourceId != null) {
      final info = parseRjInfo(sourceId);
      if (info != null) return info.code;
    }
    return null;
  }

  Map<String, dynamic>? _tryParseJson(String? content) {
    if (content == null) return null;
    try {
      final decoded = jsonDecode(content);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // 本地 metadata 解析 best-effort，非法文件不阻塞导入。
    }
    return null;
  }

  /// 读文本文件：编码嗅探 UTF-8 → Shift-JIS → GBK（PRD §5.9.2）。
  Future<String?> _readText(File file) async {
    final bytes = await file.readAsBytes();
    return decodeTextWithFallback(bytes);
  }

  static String? _stringOf(dynamic value) {
    if (value is String && value.trim().isNotEmpty) return value.trim();
    return null;
  }

  /// vas: [{name: ...}] → 名字列表。
  static List<String> _stringsOf(dynamic value) {
    if (value is! List) return const [];
    return value
        .map((e) => e is Map ? ((e['name'] ?? '') as String).trim() : '')
        .where((name) => name.isNotEmpty)
        .toList();
  }

  static bool? _boolOf(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    return null;
  }
}
