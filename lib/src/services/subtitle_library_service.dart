/// 字幕库（T-H10）：中央库目录 + 库外同目录字幕的**合并视图**。
///
/// 存储模型（2026-10-07 用户定稿：混合，索引同目录 + 中央库并存）：
/// - [SubtitleSource.library]：真落在中央库目录里的文件（四种导入方式写进来的）。
///   与音频解耦，重扫/改名不丢，压缩包散字幕能集中管。
/// - [SubtitleSource.sidecar]：本地库扫描结果里已关联到音轨的字幕
///   （`FileNode.lyricPath` / `subtitlePath`）。只索引不复制，不占第二份磁盘。
/// 两者进同一份列表，靠 [SubtitleEntry.source] 区分（T-B08 优先级开关）。
///
/// 目录位置默认公共目录（用户定稿）：`/storage/emulated/0/RLPlayer/Subtitles`，
/// 在系统文件管理器里直接可见、可直接往里丢文件。模拟器（MuMu Mac）环境自动
/// 回退到共享挂载点——与 `folder_picker_screen` 用同一类判据（实测能否列出目录），
/// 不看权限标志位。
library;

import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/subtitle_entry.dart';
import '../models/work.dart';
import 'local_library_database.dart';
import 'scan_rules.dart' show isHiddenEntry, compareNatural;
import 'storage_permission.dart';
import 'work_identity.dart';
import 'subtitle_archive.dart';
import 'subtitle_matcher.dart';
import 'app_directories.dart';

/// 条目类型与来源定义在 `models/subtitle_entry.dart`（DB 层也要读写它，
/// 留在服务层会让 DAO 反向依赖服务层）。这里转出，调用方一处 import 即可。
export '../models/subtitle_entry.dart';

/// 库根覆盖项的存储键（导出供单测注入临时目录，避免测试碰真机公共存储）。
const String subtitleLibraryRootOverrideKey = 'subtitle_library_root_override';

/// MuMu 等模拟器的共享挂载点（不走 Android FUSE 仲裁，App 可读写）。
const String mumuSharedRoot = '/mnt/shared/MuMu12Shared';

/// 从路径里抽作品号（目录名或文件名含 RJ/BJ/VJ 数字即可）。
String? workKeyOfPath(String path) {
  return workKeyInPath(path);
}

/// 构造条目并**当场**算出 workKey / matchKey（这两列进 `subtitle_entries`
/// 表，按作品浏览与按音轨找字幕都走列查询）。
///
/// 不留给调用方手填：填漏一条，那一行在"按作品过滤"里就永久隐身。
SubtitleEntry makeEntry({
  required String path,
  required String name,
  required String directory,
  required int sizeBytes,
  required DateTime modifiedAt,
  required SubtitleSource source,
  String relativePath = '',
}) => SubtitleEntry(
  path: path,
  name: name,
  directory: directory,
  relativePath: relativePath,
  sizeBytes: sizeBytes,
  modifiedAt: modifiedAt,
  source: source,
  workKey: workKeyOfPath(path) ?? workKeyOfPath(name),
  matchKey: subtitleMatchKey(name),
);

/// 中央库目录（解析顺序：用户覆盖 → 标准公共目录 → 模拟器共享挂载）。
class SubtitleLibraryDirectory {
  /// 默认公共目录（用户可在设置里改，见 [override]）。
  static String get defaultPublicRoot => Platform.isMacOS
      ? AppDirectories.subtitleRoot
      : '$defaultStorageRoot/RLPlayer/Subtitles';

  static const String mumuRootPath = '$mumuSharedRoot/RLPlayer/Subtitles';

  /// 用户显式指定的库根（空 = 未设置）。
  static Future<String?> savedOverride() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(subtitleLibraryRootOverrideKey);
    return (value == null || value.isEmpty) ? null : value;
  }

  /// 记住/清除用户指定的库根。
  static Future<void> saveOverride(String? path) async {
    final prefs = await SharedPreferences.getInstance();
    if (path == null || path.isEmpty) {
      await prefs.remove(subtitleLibraryRootOverrideKey);
    } else {
      await prefs.setString(subtitleLibraryRootOverrideKey, path);
    }
  }

  /// 当前生效的库根。**不**保证存在（调用方按需 create）。
  ///
  /// 覆盖项只在"目录可读"时才生效：选了后来被卸载/移走的外置卡目录时
  /// 自动回落默认根，而不是让字幕库整页打不开。
  static Future<String> resolve() async {
    final override = await savedOverride();
    if (override != null) {
      if (!await canListDirectory(override)) {
        throw const SubtitleLibraryException('选定字幕库目录暂不可用，已保留原索引；请恢复目录或重新选择');
      }
      return override;
    }
    if (Platform.isMacOS) return defaultPublicRoot;
    // 模拟器：标准共享存储对 App 不可见（FUSE），用 9p 挂载点。
    if (!await canListDirectory(defaultStorageRoot) &&
        Directory(mumuSharedRoot).existsSync()) {
      return mumuRootPath;
    }
    return defaultPublicRoot;
  }

  /// 取库根目录并确保存在（首次使用时建目录）。
  static Future<Directory> ensure() async {
    final dir = Directory(await resolve());
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }
}

/// 扫中央库目录，得到条目列表；给了 [db] 就顺手把结果整表写进
/// `subtitle_entries`（v13 索引表）。
///
/// **文件系统是真相，表是索引**：你在文件管理器里手工丢进库目录的字幕，
/// 靠这一次扫盘收进列表并同步进行，所以不存在"列表有但打不开"或
/// "文件删了列表还在"的窗口。表的作用是让层级/搜索/统计走 SQL 而不是
/// 每次全表重排，见 [libraryEntriesFromIndex]。
Future<List<SubtitleEntry>> listLibraryEntries({
  LocalLibraryDatabase? db,
}) async {
  final root = await SubtitleLibraryDirectory.resolve();
  final dir = Directory(root);
  if (!await dir.exists()) return const [];
  final out = <SubtitleEntry>[];
  try {
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (isHiddenEntry(name)) continue;
      if (!isSubtitleFileName(name)) continue;
      final stat = await entity.stat();
      out.add(
        makeEntry(
          path: entity.path,
          name: name,
          directory: _relativeDir(root, entity.path),
          relativePath: _relative(root, entity.path),
          sizeBytes: stat.size,
          modifiedAt: stat.modified,
          source: SubtitleSource.library,
        ),
      );
    }
  } catch (e) {
    // 目录不可读（换机后覆盖项指向没插上的卡）：交回空列表，
    // 由 UI 显示"库目录不可读"并给改目录入口，不白屏。
    throw SubtitleLibraryException('无法读取字幕库目录：$e');
  }
  out.sort((a, b) {
    final byDir = a.relativePath.compareTo(b.relativePath);
    return byDir != 0 ? byDir : compareNatural(a.name, b.name);
  });
  // 全量校正索引：一次扫盘得到的是"当前真实集合"，整表替换即可
  // 同时完成两件事——收下你手工丢进库目录的字幕，清掉手工删掉的残行。
  if (db != null) await db.replaceSubtitleEntries(out);
  return out;
}

/// 索引表条目（不做扫盘，纯 SQL 查）。层级/搜索/统计走这里。
///
/// 只在 `subtitle_entries` 上有意义的过滤才暴露：[folder] 一层目录、
/// [keyword] 名字或相对路径、[workKey] 作品号。
Future<List<SubtitleEntry>> libraryEntriesFromIndex(
  LocalLibraryDatabase db, {
  String? workKey,
  String? folder,
  String? keyword,
}) =>
    db.querySubtitleEntries(workKey: workKey, folder: folder, keyword: keyword);

/// 索引表统计（条目数与占用字节），走 SQL 聚合，不必把条目全读进内存。
///
/// 「库内有哪些目录」**不走索引**，用磁盘扫描那份 [listLibraryFolders]：
/// 索引表只有"条目所在目录"，你手工建好的空目录（准备往里丢字幕）
/// 在表里根本不存在，"移动到"选择器会看不到它。
Future<({int count, int bytes})> libraryIndexStats(LocalLibraryDatabase db) =>
    db.subtitleLibraryStats();

/// 写操作后的增量同步：只落 [SubtitleSource.library] 条目。
///
/// sidecar 不进表（它是 `file_nodes` 的派生数据，写进去等于造第二个
/// 会漂移的真相来源，重扫后两处不一致）。
Future<void> _syncUpsert(
  LocalLibraryDatabase? db,
  List<SubtitleEntry> entries,
) async {
  if (db == null) return;
  final libraryOnly = entries
      .where((e) => e.source == SubtitleSource.library)
      .toList();
  if (libraryOnly.isEmpty) return;
  await db.upsertSubtitleEntries(libraryOnly);
}

/// 删除/改名/移动后的增量同步（[oldPaths] = 要从表里消失的旧路径）。
Future<void> _syncRemove(
  LocalLibraryDatabase? db,
  List<String> oldPaths,
) async {
  if (db == null || oldPaths.isEmpty) return;
  await db.deleteSubtitleEntriesAt(oldPaths);
}

String _relative(String root, String path) =>
    p.relative(path, from: root).replaceAll(r'\', '/');

String _relativeDir(String root, String path) {
  final rel = _relative(root, path);
  final slash = rel.lastIndexOf('/');
  return slash < 0 ? '' : rel.substring(0, slash);
}

/// 本地库里已关联到音轨的字幕（sidecar 源）。
///
/// 由调用方（Provider/UI）把 `LibraryProvider.works` + `nodesOf` 的结果喂进来，
/// 服务层不反向依赖 Provider，便于单测。
List<SubtitleEntry> sidecarEntries(Iterable<FileNode> nodes) {
  final out = <SubtitleEntry>[];
  final seen = <String>{};
  for (final node in nodes) {
    if (node.isDirectory) continue;
    for (final path in [node.lyricPath, node.subtitlePath]) {
      if (path == null || path.isEmpty || !seen.add(path)) continue;
      final file = File(path);
      // 同步 stat：这里拿的是扫描时记下的路径，文件可能已被移走。
      FileStat stat;
      try {
        stat = file.statSync();
      } catch (_) {
        continue;
      }
      if (stat.type == FileSystemEntityType.notFound) continue;
      final name = p.basename(path);
      out.add(
        makeEntry(
          path: path,
          name: name,
          directory: p.dirname(path),
          sizeBytes: stat.size,
          modifiedAt: stat.modified,
          source: SubtitleSource.sidecar,
        ),
      );
    }
  }
  out.sort((a, b) => compareNatural(a.path, b.path));
  return out;
}

/// 合并两源：按路径去重，并把优先的那一源排在前面。
///
/// 只按路径去重，**不按基础名去重**。原先还额外去掉了"同作品同基础名"的
/// 第二条，那是个错误：字幕调轴（T-B01）另存的文件必须保持与音轨同基础名
/// 才匹配得上，于是"原字幕 + 调过轴的那份"天然同基础名，去重会把其中一份
/// 悄悄丢掉——用户调完轴保存后字幕毫无变化，且不报任何错。
/// 两条同名字幕都留着，靠下面的顺序决定用哪条才是对的解法。
List<SubtitleEntry> mergeEntries(
  List<SubtitleEntry> library,
  List<SubtitleEntry> sidecar, {
  bool libraryFirst = true,
}) {
  final ordered = libraryFirst ? [library, sidecar] : [sidecar, library];
  final byPath = <String, SubtitleEntry>{};
  for (final group in ordered) {
    for (final entry in group) {
      byPath.putIfAbsent(p.normalize(entry.path), () => entry);
    }
  }
  final out = byPath.values.toList();
  // 排序第一键是来源优先级：`matchLibraryEntryFor` 取的是**第一个命中项**，
  // 所以 T-B08 的"谁优先"必须由列表顺序表达，光靠分组显示不算。
  int rankOf(SubtitleEntry e) {
    final preferred = libraryFirst
        ? SubtitleSource.library
        : SubtitleSource.sidecar;
    return e.source == preferred ? 0 : 1;
  }

  out.sort((a, b) {
    final byRank = rankOf(a).compareTo(rankOf(b));
    if (byRank != 0) return byRank;
    final byWork = (a.workKey ?? '').compareTo(b.workKey ?? '');
    if (byWork != 0) return byWork;
    final byDir = a.relativePath.compareTo(b.relativePath);
    return byDir != 0 ? byDir : compareNatural(a.name, b.name);
  });
  return out;
}

/// 关键词过滤（大小写不敏感，同时命中文件名与相对路径）。
List<SubtitleEntry> filterEntries(List<SubtitleEntry> entries, String keyword) {
  final q = keyword.trim().toLowerCase();
  if (q.isEmpty) return entries;
  return entries
      .where(
        (e) =>
            e.name.toLowerCase().contains(q) ||
            e.relativePath.toLowerCase().contains(q) ||
            (e.workKey?.toLowerCase().contains(q) ?? false),
      )
      .toList();
}

class SubtitleLibraryException implements Exception {
  const SubtitleLibraryException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 一次导入的结果（逐条可回报，不静默丢文件）。
class SubtitleImportResult {
  const SubtitleImportResult({
    required this.imported,
    this.failed = const [],
    this.rejectedCount = 0,
    this.firstRejectReason,
    this.importedCount,
    this.duplicateCount = 0,
    this.state = 'completed',
  });

  final List<SubtitleEntry> imported;

  /// 未能导入的条目（原因已可读）。
  final List<String> failed;
  final int rejectedCount;
  final String? firstRejectReason;

  final int? importedCount;
  final int duplicateCount;
  final String state;
  int get count => importedCount ?? imported.length;
  bool get isEmpty => count == 0;

  String get summary {
    if (state == 'paused' || state == 'interrupted')
      return '任务已暂停，已保存 $count 条，可继续';
    if (failed.isEmpty && rejectedCount == 0)
      return '已导入 $count 条字幕${duplicateCount > 0 ? '，已存在 $duplicateCount 条' : ''}';
    final reject = rejectedCount > 0 ? '，跳过 $rejectedCount 条' : '';
    final err = failed.isNotEmpty ? '，${failed.length} 条失败' : '';
    return '已导入 $count 条$reject$err';
  }
}

/// 四种导入方式共用：把磁盘上一个已有文件收进中央库。
///
/// 落盘位置：能推断作品号 → `<RJ 号>/<文件名>`；否则进库根。
/// 同名已存在 → 加序号，绝不静默覆盖用户已有的字幕。
///
/// 索引同步放在函数内部而不是交回调用方：漏一处就会让 `subtitle_entries`
/// 与磁盘长期不一致，而这类不一致表现为"导入的字幕在列表里看不见"。
Future<SubtitleEntry> adoptIntoLibrary(
  String sourcePath, {
  String? preferredName,
  LocalLibraryDatabase? db,
}) async {
  final root = await SubtitleLibraryDirectory.ensure();
  final src = File(sourcePath);
  if (!await src.exists()) {
    throw SubtitleLibraryException('文件不存在：${p.basename(sourcePath)}');
  }
  final name = preferredName ?? p.basename(sourcePath);
  if (!isSubtitleFileName(name)) {
    throw SubtitleLibraryException('不是可识别的字幕文件：$name');
  }
  final work = workKeyOfPath(sourcePath) ?? workKeyOfPath(name);
  final dirPath = work == null ? root.path : p.join(root.path, work);
  final dest = await _uniquePath(File(p.join(dirPath, name)));
  await Directory(dirPath).create(recursive: true);
  await src.copy(dest.path);
  final stat = await dest.stat();
  final entry = makeEntry(
    path: dest.path,
    name: p.basename(dest.path),
    directory: _relativeDir(root.path, dest.path),
    relativePath: _relative(root.path, dest.path),
    sizeBytes: stat.size,
    modifiedAt: stat.modified,
    source: SubtitleSource.library,
  );
  await _syncUpsert(db, [entry]);
  return entry;
}

/// 单文件导入（多选）。
Future<SubtitleImportResult> importFiles(
  List<String> paths, {
  LocalLibraryDatabase? db,
}) async {
  final imported = <SubtitleEntry>[];
  final failed = <String>[];
  for (final path in paths) {
    try {
      imported.add(await adoptIntoLibrary(path, db: db));
    } catch (e) {
      failed.add('${p.basename(path)}：$e');
    }
  }
  return SubtitleImportResult(imported: imported, failed: failed);
}

/// 整文件夹导入：保留库内子目录结构（散在 `AudioWorks/` 里的字幕
/// 拷进来后仍按原层级放，便于按作品浏览）。
Future<SubtitleImportResult> importFolder(
  String folderPath, {
  LocalLibraryDatabase? db,
}) async {
  final dir = Directory(folderPath);
  if (!await dir.exists()) {
    throw SubtitleLibraryException('目录不存在：${p.basename(folderPath)}');
  }
  final root = await SubtitleLibraryDirectory.ensure();
  final imported = <SubtitleEntry>[];
  final failed = <String>[];
  await for (final entity in dir.list(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final name = p.basename(entity.path);
    if (isHiddenEntry(name) || !isSubtitleFileName(name)) continue;
    // 相对所选目录的子路径，映射到库内「作品号或所选目录名」之下。
    final rel = _relative(dir.path, entity.path);
    final work = workKeyOfPath(entity.path);
    final container = work ?? p.basename(dir.path);
    final destPath = p.join(root.path, container, rel);
    try {
      await Directory(p.dirname(destPath)).create(recursive: true);
      final unique = await _uniquePath(File(destPath));
      await entity.copy(unique.path);
      final stat = await unique.stat();
      imported.add(
        makeEntry(
          path: unique.path,
          name: p.basename(unique.path),
          directory: _relativeDir(root.path, unique.path),
          relativePath: _relative(root.path, unique.path),
          sizeBytes: stat.size,
          modifiedAt: stat.modified,
          source: SubtitleSource.library,
        ),
      );
    } catch (e) {
      failed.add('$rel：$e');
    }
  }
  await _syncUpsert(db, imported);
  return SubtitleImportResult(imported: imported, failed: failed);
}

/// 粘贴文本存为字幕（[name] 不带扩展时补 `.lrc`）。
Future<SubtitleImportResult> importText({
  required String content,
  required String name,
  String? workHint,
  LocalLibraryDatabase? db,
}) async {
  if (content.trim().isEmpty) {
    throw const SubtitleLibraryException('内容为空');
  }
  final root = await SubtitleLibraryDirectory.ensure();
  var fileName = name.trim().isEmpty ? '字幕' : name.trim();
  if (fileName.contains(RegExp(r'[\x00-\x1F/]'))) {
    throw const SubtitleLibraryException('文件名不能含斜杠或控制字符');
  }
  if (!isSubtitleFileName(fileName)) fileName = '$fileName.lrc';
  final work = workKeyOfPath(fileName) ?? workKeyOfPath(workHint ?? '');
  final dirPath = work == null ? root.path : p.join(root.path, work);
  await Directory(dirPath).create(recursive: true);
  final dest = await _uniquePath(File(p.join(dirPath, fileName)));
  await dest.writeAsString(content, flush: true);
  final stat = await dest.stat();
  final entry = makeEntry(
    path: dest.path,
    name: p.basename(dest.path),
    directory: _relativeDir(root.path, dest.path),
    relativePath: _relative(root.path, dest.path),
    sizeBytes: stat.size,
    modifiedAt: stat.modified,
    source: SubtitleSource.library,
  );
  await _syncUpsert(db, [entry]);
  return SubtitleImportResult(imported: [entry]);
}

/// 压缩包导入：安全层见 `subtitle_archive.dart`，这里只做落盘与结果汇总。
Future<SubtitleImportResult> importArchiveFile(
  String zipPath, {
  LocalLibraryDatabase? db,
}) async {
  final file = File(zipPath);
  if (!await file.exists()) {
    throw SubtitleLibraryException('压缩包不存在：${p.basename(zipPath)}');
  }
  final bytes = await file.readAsBytes();
  final archive = decodeArchiveBytes(bytes);
  final stats = ArchivePlanStats();
  final plan = planArchive(
    archive: archive,
    sourceArchive: p.basename(zipPath),
    stats: stats,
  );
  if (plan.entries.isEmpty) {
    return SubtitleImportResult(
      imported: const [],
      rejectedCount:
          stats.skippedExtension +
          stats.skippedUnsafe +
          stats.skippedTooBig +
          stats.skippedEmpty,
      firstRejectReason: stats.firstRejectReason,
    );
  }
  final root = await SubtitleLibraryDirectory.ensure();
  final stem = p.basenameWithoutExtension(zipPath);
  final createFolder = shouldCreateFolderForArchive(plan.roots, stem);
  final work = workKeyOfPath(zipPath) ?? workKeyOfPath(stem);
  // 归属目录：作品号优先；包内散着多个根项时再套一层与包同名的目录，
  // 否则散文件会直接倒进库根。两者都无 → 空前缀（落库根）。
  final prefix = <String>[
    ?work,
    if (createFolder && work != stem) stem,
  ].join('/');
  final written = await writeArchivePlan(
    plan: plan,
    destRoot: root,
    folderPrefix: prefix,
    stats: stats,
  );
  final imported = <SubtitleEntry>[];
  for (final path in written) {
    final stat = await File(path).stat();
    imported.add(
      makeEntry(
        path: path,
        name: p.basename(path),
        directory: _relativeDir(root.path, path),
        relativePath: _relative(root.path, path),
        sizeBytes: stat.size,
        modifiedAt: stat.modified,
        source: SubtitleSource.library,
      ),
    );
  }
  await _syncUpsert(db, imported);
  final failed = <String>[];
  if (stats.firstRejectedPath != null && stats.firstRejectReason != null) {
    failed.add('${stats.firstRejectedPath}：${stats.firstRejectReason}');
  }
  return SubtitleImportResult(
    imported: imported,
    failed: failed,
    rejectedCount:
        stats.skippedExtension +
        stats.skippedUnsafe +
        stats.skippedTooBig +
        stats.skippedEmpty,
    firstRejectReason: stats.firstRejectReason,
  );
}

/// 中央库内的子目录列表（层级浏览与"移动到"选择器用）。
Future<List<String>> listLibraryFolders() async {
  final root = await SubtitleLibraryDirectory.resolve();
  final dir = Directory(root);
  if (!await dir.exists()) return const [];
  final out = <String>{};
  await for (final entity in dir.list(recursive: true, followLinks: false)) {
    if (entity is! Directory) continue;
    final rel = _relative(root, entity.path);
    if (rel.isEmpty || isHiddenEntry(p.basename(entity.path))) continue;
    out.add(rel);
  }
  final list = out.toList()..sort();
  return list;
}

/// 当前库根统计（条目数与占用字节）。
Future<({int count, int bytes, int folders})> libraryStats() async {
  final entries = await listLibraryEntries();
  final folders = await listLibraryFolders();
  var bytes = 0;
  for (final e in entries) {
    bytes += e.sizeBytes;
  }
  return (count: entries.length, bytes: bytes, folders: folders.length);
}

/// 删除一条（中央库条目真删文件；sidecar 条目不动——那是用户自己的音频目录）。
Future<bool> deleteEntry(
  SubtitleEntry entry, {
  LocalLibraryDatabase? db,
}) async {
  if (entry.source != SubtitleSource.library) return false;
  final file = File(entry.path);
  if (!await file.exists()) {
    // 文件已经不在（你在文件管理器里手工删了）：行也必须清掉，
    // 否则列表里永久挂一条打不开的死条目。
    await _syncRemove(db, [entry.path]);
    return false;
  }
  await file.delete();
  await _removeMetadata(entry);
  await _syncRemove(db, [entry.path]);
  return true;
}

/// 批量删除（多选）：返回真正删掉的路径。
///
/// 逐条走 [deleteEntry]，索引清理由它负责（包含"文件本就不存在"那一类
/// 残行），这里不再补一遍，避免出现两处各自决定何时离表。
Future<List<String>> deleteEntries(
  List<SubtitleEntry> entries, {
  LocalLibraryDatabase? db,
}) async {
  final removed = <String>[];
  for (final entry in entries) {
    if (await deleteEntry(entry, db: db)) removed.add(entry.path);
  }
  return removed;
}

/// 重命名（保持扩展名不变：用户输入的裸名自动补回原扩展）。
Future<SubtitleEntry> renameEntry(
  SubtitleEntry entry,
  String newName, {
  LocalLibraryDatabase? db,
}) async {
  if (entry.source != SubtitleSource.library) {
    throw const SubtitleLibraryException('同目录字幕不支持改名（改的是音频同目录的真实文件名）');
  }
  var target = newName.trim();
  if (target.isEmpty) return entry;
  if (target.contains(RegExp(r'[\x00-\x1F/]'))) {
    throw const SubtitleLibraryException('文件名不能含斜杠或控制字符');
  }
  final ext = entry.extension;
  if (!target.toLowerCase().endsWith(ext)) target = '$target$ext';
  final src = File(entry.path);
  if (!await src.exists()) {
    throw SubtitleLibraryException('文件已不存在：${entry.name}');
  }
  final dest = await _uniquePath(File(p.join(p.dirname(src.path), target)));
  await src.rename(dest.path);
  final root = await SubtitleLibraryDirectory.resolve();
  final stat = await dest.stat();
  var renamed = makeEntry(
    path: dest.path,
    name: p.basename(dest.path),
    directory: _relativeDir(root, dest.path),
    relativePath: _relative(root, dest.path),
    sizeBytes: stat.size,
    modifiedAt: stat.modified,
    source: SubtitleSource.library,
  );
  // 改名会改 match_key（基础名变了），所以是删旧行 + 插新行，
  // 不能只 UPDATE path：旧的基础名还挂在表里会让字幕匹配到已消失的名字。
  renamed = renamed.copyWith(workKey: entry.workKey, libraryRoot: root);
  await _writeMetadata(renamed);
  if (db != null) {
    await db.subtitles.relocate(entry.path, renamed);
  }
  await _removeMetadata(entry);

  return renamed;
}

/// 移动到库内某子目录（[targetRelativeDir] '' = 库根）。
Future<SubtitleEntry> moveEntry(
  SubtitleEntry entry,
  String targetRelativeDir, {
  LocalLibraryDatabase? db,
}) async {
  if (entry.source != SubtitleSource.library) {
    throw const SubtitleLibraryException('同目录字幕不能移动（移动会破坏它与音轨的同目录关系）');
  }
  final root = await SubtitleLibraryDirectory.ensure();
  final safeDir = _sanitizeRelDir(targetRelativeDir);
  final src = File(entry.path);
  if (!await src.exists()) {
    throw SubtitleLibraryException('文件已不存在：${entry.name}');
  }
  final destDir = safeDir.isEmpty
      ? root.path
      : p.join(root.path, safeDir.replaceAll('/', p.separator));
  await Directory(destDir).create(recursive: true);
  final dest = await _uniquePath(File(p.join(destDir, entry.name)));
  await src.rename(dest.path);
  final stat = await dest.stat();
  var moved = makeEntry(
    path: dest.path,
    name: p.basename(dest.path),
    directory: _relativeDir(root.path, dest.path),
    relativePath: _relative(root.path, dest.path),
    sizeBytes: stat.size,
    modifiedAt: stat.modified,
    source: SubtitleSource.library,
  );
  // 移动不改文件名（match_key 不变），但 path/directory/relative_path 都变了，
  // 一样按删旧插新处理——path 是主键，没有"只更新一列"的必要。
  moved = moved.copyWith(workKey: entry.workKey, libraryRoot: root.path);
  await _writeMetadata(moved);
  if (db != null) {
    await db.subtitles.relocate(entry.path, moved);
  }
  await _removeMetadata(entry);

  return moved;
}

Future<void> _writeMetadata(SubtitleEntry entry) async {
  final root = entry.libraryRoot ?? await SubtitleLibraryDirectory.resolve();
  final manifest = File(
    p.join(
      root,
      '.rlplayer',
      'metadata',
      '${sha256.convert(utf8.encode(entry.path))}.json',
    ),
  );
  await manifest.parent.create(recursive: true);
  final tmp = File('${manifest.path}.part');
  await tmp.writeAsString(
    jsonEncode({
      ...entry.toRow(),
      'library_root': root,
      'original_name': entry.matchingName,
    }),
    flush: true,
  );
  await tmp.rename(manifest.path);
}

Future<void> _removeMetadata(SubtitleEntry entry) async {
  final root = entry.libraryRoot ?? await SubtitleLibraryDirectory.resolve();
  final key = sha256.convert(utf8.encode(entry.path));
  for (final folder in ['metadata', 'manifests']) {
    final file = File(p.join(root, '.rlplayer', folder, '$key.json'));
    if (await file.exists()) await file.delete();
  }
}

/// 清洗库内相对目录（层级浏览点到的目录名直接来自 listLibraryFolders，
/// 但输入仍可能来自旧缓存/其它路径，一律按压缩包那套规则过一遍）。
String _sanitizeRelDir(String relDir) {
  final rel = relDir.replaceAll(r'\', '/');
  final segments = <String>[];
  for (final part in rel.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (segments.isEmpty) return '';
      segments.removeLast();
      continue;
    }
    segments.add(part);
  }
  return segments.join('/');
}

/// 同名不覆盖：`a.lrc` → `a (2).lrc` → `a (3).lrc`。
Future<File> _uniquePath(File file) async {
  if (!await file.exists()) return file;
  final dir = p.dirname(file.path);
  final base = p.basenameWithoutExtension(file.path);
  final ext = p.extension(file.path);
  for (var i = 2; i < 1000; i++) {
    final candidate = File(p.join(dir, '$base ($i)$ext'));
    if (!await candidate.exists()) return candidate;
  }
  throw SubtitleLibraryException('同名文件过多：${p.basename(file.path)}');
}

/// 另存调过轴的字幕（T-B01 的落盘侧）。
///
/// **文件名必须与源字幕同基础名**：三层匹配靠名字命中音轨，加 `_调轴`、
/// ` (2)` 这类后缀都会让 match_key 与音轨判不上——用户辛苦调完轴、保存，
/// 结果字幕不再显示。所以落点由「作品号 + 原基础名」唯一确定，
/// 已存在就地覆盖（同一份字幕的新版本），不产生副本。
///
/// 源是 sidecar（用户音频目录里的文件）时**只写进字幕库、绝不改用户目录**，
/// 与改名/移动那几条的边界一致；此时库里这份与原文件同基础名并存，
/// 靠 [mergeEntries] 的来源顺序决定播放时用哪一条。
///
/// 入参用路径/文件名而不是 SubtitleEntry：调用点是播放器（手里只有
/// 解析出来的路径），为构造一个条目再去 stat 一次不值得。
Future<SubtitleEntry> saveAdjustedLyrics({
  required String lrcContent,
  required String sourcePath,
  String? sourceName,
  LocalLibraryDatabase? db,
}) async {
  Future<SubtitleEntry> save() => _saveAdjustedLyrics(
    lrcContent: lrcContent,
    sourcePath: sourcePath,
    sourceName: sourceName,
    db: db,
  );
  return db == null ? save() : db.subtitles.serialized(save);
}

Future<SubtitleEntry> _saveAdjustedLyrics({
  required String lrcContent,
  required String sourcePath,
  String? sourceName,
  LocalLibraryDatabase? db,
}) async {
  if (lrcContent.trim().isEmpty) {
    throw const SubtitleLibraryException('没有可保存的字幕内容');
  }
  final root = await SubtitleLibraryDirectory.ensure();
  final name = sourceName ?? p.basename(sourcePath);
  final stored = db == null
      ? <SubtitleEntry>[]
      : await db.subtitles.query(keyword: p.basename(sourcePath), limit: 100);
  final effective = stored.where((e) => e.path == sourcePath).firstOrNull;
  final work =
      effective?.workKey ?? workKeyOfPath(sourcePath) ?? workKeyOfPath(name);
  // 扩展名一律换成 .lrc：调轴结果是平移后的时间轴，只有 LRC 这种
  // "每行一个时间戳"的文本格式能无损表达（ASS/VTT 的样式与净字符已在
  // 解析阶段丢掉，写回原格式会得到一份样式残缺的文件）。
  var base = stripSubtitleExtension(name);
  // 基础名为空（源文件就叫 `.lrc` 这类）时给个兜底名：否则文件名是
  // `.lrc`，以点开头会被当成隐藏文件跳过，保存完列表里根本看不见。
  if (base.isEmpty) base = '字幕';
  final fileName = '$base.lrc';
  // 注意：p.join 的参数列表里不能用 `if (...)`（Dart 的参数列表不支持
  // control-flow 集合），所以作品号这一层单独拼。
  final dirPath = work == null ? root.path : p.join(root.path, work);
  await Directory(dirPath).create(recursive: true);
  final dest = File(p.join(dirPath, fileName));
  final temporary = File('${dest.path}.part');
  await temporary.writeAsString(lrcContent, flush: true);
  await temporary.rename(dest.path);
  final stat = await dest.stat();
  final entry = makeEntry(
    path: dest.path,
    name: fileName,
    directory: _relativeDir(root.path, dest.path),
    relativePath: _relative(root.path, dest.path),
    sizeBytes: stat.size,
    modifiedAt: stat.modified,
    source: SubtitleSource.library,
  );
  await _syncUpsert(db, [entry]);
  return entry;
}

/// 为某音轨在候选条目里找字幕（T-B06/T-B08 的判定入口）。
///
/// 候选顺序即优先级：调用方按设置把中央库或同目录放前面。
SubtitleEntry? matchLibraryEntryFor(
  String audioName,
  List<SubtitleEntry> candidates,
) {
  if (audioName.isEmpty || candidates.isEmpty) return null;
  return matchSubtitleFor(audioName, candidates, nameOf: (e) => e.matchingName);
}
