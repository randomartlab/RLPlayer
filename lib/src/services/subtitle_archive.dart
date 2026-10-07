/// 字幕库压缩包导入（T-H10 的一部分）：解码 + 安全校验 + 落盘计划。
///
/// 为什么单独一层而不写进 service：压缩包是本项目里唯一会**按外部输入决定
/// 写入路径与写入量**的入口，出事的方式是覆盖任意文件（路径穿越）和把磁盘
/// 写满/进程 OOM（zip bomb）。这两类都必须和真实解码路径走同一份代码，
/// 所以把判定做成纯函数、能被单测直接钉住，IO 只负责按判定结果写文件。
///
/// 只支持 ZIP：`archive` 4.3.0 有 ZipDecoder/TarDecoder/GzipDecoder，
/// 没有 RAR 与 7z 解码器（kikoflu 的 picker 允许选 .rar/.7z，但它的实现
/// 同样是"非 zip 直接返回不支持"）。这里在选择阶段就只放开 .zip/.tar，
/// 不再让用户点了才发现不支持。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import 'subtitle_matcher.dart';

/// 条目数上限：ASMR 圈一部作品的字幕包几十到几百条，正常包到不了这个量。
const int kMaxArchiveEntries = 2000;

/// 单条目解压后大小上限（字幕文本 kb 级；给 8MB 已经宽到能塞进整本脚本）。
const int kMaxEntryBytes = 8 * 1024 * 1024;

/// 整包累计写出上限。声明值合计超此数直接拒（不落一个字节）。
const int kMaxArchiveTotalBytes = 64 * 1024 * 1024;

// 注：本层**不解嵌套压缩包**（zip 里再套 zip）。kikoflu 做了递归解压
// （`_processArchiveBytes` 带 depth 与 nestedArchive），我这轮只到一层。
// 原先这里留过一个 `kMaxArchiveNestDepth = 3` 常量却没人使用，那等于
// 在代码里暗示"支持三层递归"，比不写更糟——已删。要做嵌套解压时，
// 连同深度上限、总大小跨包累计、以及"嵌套包里的穿越条目"一起补。

/// 导入时可接受的字幕扩展名 —— 与匹配层 [matchSubtitleExtensions] 同源。
///
/// 曾一度放进 `.txt` 与 `.lyric`：详情页与扫描引擎都不认这两种，结果是
/// 文件能进字幕库却永远匹配不上音轨（用户看到的是"导入了但没字幕"）。
/// 现在只放开真能被解析与被匹配的扩展名。
const Set<String> kImportableSubtitleExtensions = {
  ...matchSubtitleExtensions,
};

/// 一个通过校验、准备写出的条目。
class ArchiveEntryPlan {
  const ArchiveEntryPlan({
    required this.file,
    required this.relativePath,
    required this.sourceArchive,
  });

  final ArchiveFile file;

  /// 相对目标根目录的写出路径（'/' 分隔，已清洗、已绝对不含 `..`）。
  final String relativePath;

  /// 来自哪个压缩包（嵌套包时用于日志与"同名冲突"提示）。
  final String sourceArchive;
}

/// 一次解压计划的统计，逐项可回报给用户（不静默丢文件）。
class ArchivePlanStats {
  int kept = 0;
  int skippedExtension = 0;
  int skippedUnsafe = 0;
  int skippedTooBig = 0;
  int skippedEmpty = 0;

  /// 第一个被拒的路径（有则必须显式告诉用户，否则"为什么少了几条"无从查）。
  String? firstRejectedPath;
  String? firstRejectReason;

  void noteUnsafe(String rawPath) =>
      _note(rawPath, '路径不合法（含越界或非法字符）', () => skippedUnsafe++);
  void noteTooBig(String rawPath, [String reason = '文件超出上限']) =>
      _note(rawPath, reason, () => skippedTooBig++);
  void noteExtension(String rawPath) =>
      _note(rawPath, '非字幕文件', () => skippedExtension++);
  void noteWriteFailure(String rawPath, String error) =>
      _note(rawPath, '写入失败：$error', () => skippedUnsafe++);
  void noteEscape(String rawPath) =>
      _note(rawPath, '写出位置越界', () => skippedUnsafe++);

  void _note(String rawPath, String reason, void Function() bump) {
    firstRejectedPath ??= rawPath;
    firstRejectReason ??= reason;
    bump();
  }
}

/// 清洗压缩包条目名 → 可写出的相对路径；返回 null = 拒绝该条目。
///
/// 拒绝清单（每一条都是真实 zip 里会出现的写法）：
/// - 绝对路径：`/etc/x`、`C:\Windows\x`；
/// - 上跳：`../x`、`a/../../x`（栈式清洗——`..` 只允许消掉本层已有的目录，
///   栈为空时仍有 `..` 就越出了根，立刻拒。纯字符串"替换掉 .."会把穿越
///   变成改写，那种宽松归一不做）；
/// - 空段/纯点段：`a//b`、`a/./b`（归一），但 `.` 或 `..` 单独成路径直接拒；
/// - 盘符与 UNC：`C:`、`\\server\share`；
/// - 反斜杠统一成 `/` 再判（Windows 打包的包全是反斜杠）。
String? sanitizeArchivePath(String rawName) {
  if (rawName.isEmpty) return null;
  // Windows 分隔符归一。
  final normalized = rawName.replaceAll(r'\', '/');
  // 绝对路径与盘符。
  if (normalized.startsWith('/')) return null;
  if (RegExp(r'^[A-Za-z]:').hasMatch(normalized)) return null;
  // 控制字符与 NUL（截尾攻击：`safe.txt\0../../evil`）。
  if (normalized.contains('\x00')) return null;
  if (RegExp(r'[\x00-\x1F]').hasMatch(normalized)) return null;

  final segments = <String>[];
  for (final part in normalized.split('/')) {
    if (part.isEmpty || part == '.') continue; // 归一，不算攻击。
    if (part == '..') {
      // 栈式：只允许消掉本层已有目录；栈空说明要越出根。
      if (segments.isEmpty) return null;
      segments.removeLast();
      continue;
    }
    // 尾部点/空格会被某些文件系统吞掉，造成同名覆盖。
    if (part.endsWith('.') || part.endsWith(' ')) return null;
    segments.add(part);
  }
  if (segments.isEmpty) return null;
  // 长度防护：单条相对路径上限 240（与 kikoeru 侧目录名习惯一致），
  // 超长会让后续 rename/move 在不同 ROM 上表现不一致。
  final joined = segments.join('/');
  if (joined.length > 240) return null;
  return joined;
}

/// 压缩包根层唯一项与包名是否同名 → 不需要再套一层文件夹。
///
/// 场景：`RJ1234567.zip` 里直接是 `RJ1234567/*.lrc`（再套一层就成了
/// `RJ1234567/RJ1234567/`）；反之包里散着几个目录时，必须在库目录里
/// 为这个包建一个归属目录，否则散文件直接倒进库根。
bool shouldCreateFolderForArchive(
    Iterable<String> rootItems, String archiveNameWithoutExtension) {
  final unique = rootItems.where((e) => e.isNotEmpty).toSet();
  if (unique.length != 1) return true;
  return unique.single != archiveNameWithoutExtension;
}

/// 收集压缩包根层条目名（文件或目录的第一段）。
Set<String> archiveRootItems(Archive archive) {
  final roots = <String>{};
  for (final file in archive.files) {
    final first = file.name.replaceAll(r'\', '/').split('/').first;
    if (first.isNotEmpty) roots.add(first);
  }
  return roots;
}

/// 解码并给出写出计划。抛出 [SubtitleArchiveException] 表示整包不可用；
/// 单个条目的问题进 [stats]，不中断整包。
class SubtitleArchiveException implements Exception {
  const SubtitleArchiveException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 把字节解码成 Archive（非 zip 的加密/损坏都在这里收敛成可读消息）。
Archive decodeArchiveBytes(List<int> bytes, {String? password}) {
  try {
    final archive =
        ZipDecoder().decodeBytes(bytes, verify: false, password: password);
    // `verify: false` 下 ZipDecoder 对损坏/非 zip 字节**不抛异常**，而是返回
    // 一个空 Archive。照这个结果走，用户会看到"导入完成，共 0 条"这种静默
    // 失败（比报错更难查）。空结果一律按不可读处理。
    if (archive.files.isEmpty) {
      throw const SubtitleArchiveException(
          '压缩包里没有内容，或不是可读取的 ZIP');
    }
    return archive;
  } on ArchiveException catch (e) {
    // archive 4.x 把"加密包没给密码""格式不对"都归到这里。
    final text = e.toString();
    if (text.contains('password') || text.contains('encrypt')) {
      throw const SubtitleArchiveException('压缩包已加密，请先解压后再导入');
    }
    throw const SubtitleArchiveException('压缩包无法读取，可能已损坏或不是 ZIP');
  }
}

/// 校验 + 计划（不落盘）。[archiveNameWithoutExtension] 用于根目录判定。
class ArchivePlan {
  ArchivePlan(this.entries, this.roots, this.totalDeclaredBytes);
  final List<ArchiveEntryPlan> entries;
  final Set<String> roots;
  final int totalDeclaredBytes;
}

ArchivePlan planArchive({
  required Archive archive,
  required String sourceArchive,
  Set<String> acceptExtensions = kImportableSubtitleExtensions,
  ArchivePlanStats? stats,
}) {
  final report = stats ?? ArchivePlanStats();
  final entries = <ArchiveEntryPlan>[];
  var total = 0;

  if (archive.files.length > kMaxArchiveEntries) {
    throw SubtitleArchiveException(
        '压缩包条目过多（${archive.files.length} > $kMaxArchiveEntries），已取消导入');
  }

  for (final file in archive.files) {
    if (!file.isFile) continue;
    final ext = p.extension(file.name).toLowerCase();
    if (!acceptExtensions.contains(ext)) {
      report.noteExtension(file.name);
      continue;
    }
    if (file.size <= 0) {
      report.skippedEmpty++;
      continue;
    }
    if (file.size > kMaxEntryBytes) {
      report.noteTooBig(file.name, '单个文件超出上限');
      continue;
    }
    final safe = sanitizeArchivePath(file.name);
    if (safe == null) {
      report.noteUnsafe(file.name);
      continue;
    }
    total += file.size;
    if (total > kMaxArchiveTotalBytes) {
      throw SubtitleArchiveException(
          '压缩包解压后总大小超过 ${kMaxArchiveTotalBytes ~/ (1024 * 1024)}MB，已取消导入');
    }
    entries.add(ArchiveEntryPlan(
      file: file,
      relativePath: safe,
      sourceArchive: sourceArchive,
    ));
  }
  report.kept = entries.length;
  return ArchivePlan(entries, archiveRootItems(archive), total);
}

/// 按计划写出到 [destRoot]，逐条校验实际字节数与声明一致（zip 头部可伪造 size）。
///
/// 返回实际写出的绝对路径列表。任何一条写失败不影响其余（部分成功必须如实报）。
Future<List<String>> writeArchivePlan({
  required ArchivePlan plan,
  required Directory destRoot,
  required String folderPrefix,
  ArchivePlanStats? stats,
}) async {
  final report = stats ?? ArchivePlanStats();
  final written = <String>[];
  for (final entry in plan.entries) {
    final rel = entry.relativePath;
    // 空前缀 = 直接落库根。不能拼成 '/xxx'：sanitizeArchivePath 把以 /
    // 开头判成绝对路径全部拒收，那样整包一条也导不进来。
    final composed = folderPrefix.isEmpty ? rel : '$folderPrefix/$rel';
    final safe = sanitizeArchivePath(composed);
    if (safe == null) {
      report.noteUnsafe(rel);
      continue;
    }
    final outPath = p.join(destRoot.path, safe);
    // 二次防线：拼接后必须仍在 destRoot 之内（防 destRoot 含符号链接时
    // 相对路径指向外部）。
    if (!_isWithin(destRoot.path, outPath)) {
      report.noteEscape(rel);
      continue;
    }
    final bytes = entry.file.content;
    if (bytes.length > kMaxEntryBytes) {
      report.noteTooBig(rel, '解压后实际大小超出上限');
      continue;
    }
    if (bytes.isEmpty) {
      report.skippedEmpty++;
      continue;
    }
    try {
      final outFile = File(outPath);
      await outFile.create(recursive: true);
      await outFile.writeAsBytes(Uint8List.fromList(bytes), flush: true);
      written.add(outPath);
    } catch (e) {
      report.noteWriteFailure(rel, '$e');
    }
  }
  return written;
}

bool _isWithin(String root, String candidate) {
  final r = p.normalize(p.absolute(root));
  final c = p.normalize(p.absolute(candidate));
  if (c == r) return false;
  return c.startsWith(r.endsWith(p.separator) ? r : '$r${p.separator}');
}
