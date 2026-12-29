import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

import 'scan_rules.dart' show decodeTextWithFallback;

/// Iterates central directory records directly; neither archive bytes nor a
/// complete directory listing is materialized. STORE/DEFLATE and ZIP64 only.
class SubtitleZipReader {
  SubtitleZipReader(String path)
    : file = File(path).openSync(),
      _memory = null {
    try {
      _readDirectory();
    } catch (_) {
      file?.closeSync();
      rethrow;
    }
  }
  SubtitleZipReader.bytes(Uint8List bytes) : file = null, _memory = bytes {
    _readDirectory();
  }
  final RandomAccessFile? file;
  final Uint8List? _memory;
  Uint8List? _readAhead;
  int _readAheadAt = 0;
  late int length;
  late int directoryOffset;
  late int directoryLength;
  late int count;
  Uint8List? _directory;

  Uint8List _at(int offset, int size) {
    if (offset < 0 || size < 0 || offset + size > length) {
      throw const FormatException('ZIP 字节范围越界');
    }
    if (_memory case final memory?)
      return Uint8List.sublistView(memory, offset, offset + size);
    final cached = _directory;
    if (cached != null &&
        offset >= directoryOffset &&
        offset + size <= directoryOffset + cached.length) {
      return Uint8List.sublistView(
        cached,
        offset - directoryOffset,
        offset - directoryOffset + size,
      );
    }
    final ahead = _readAhead;
    if (ahead != null &&
        offset >= _readAheadAt &&
        offset + size <= _readAheadAt + ahead.length) {
      return Uint8List.sublistView(
        ahead,
        offset - _readAheadAt,
        offset - _readAheadAt + size,
      );
    }
    final n = size < 512 * 1024
        ? (length - offset).clamp(size, 512 * 1024)
        : size;
    file!.setPositionSync(offset);
    final bytes = file!.readSync(n);
    if (bytes.length < size) throw const FormatException('ZIP 内容不完整');
    _readAhead = bytes;
    _readAheadAt = offset;
    return Uint8List.sublistView(bytes, 0, size);
  }

  void _readDirectory() {
    length = _memory?.length ?? file!.lengthSync();
    if (length < 22) throw const FormatException('无法读取 ZIP');
    final size = length < 65557 ? length : 65557;
    final tail = _at(length - size, size);
    var eocd = -1;
    for (var i = tail.length - 22; i >= 0; i--) {
      if (_u32(tail, i) == 0x06054b50 &&
          i + 22 + _u16(tail, i + 20) == tail.length) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) throw const FormatException('ZIP 目录缺失或文件已损坏');
    if (_u16(tail, eocd + 4) != 0 || _u16(tail, eocd + 6) != 0) {
      throw const FormatException('不支持分卷 ZIP');
    }
    count = _u16(tail, eocd + 10);
    directoryLength = _u32(tail, eocd + 12);
    directoryOffset = _u32(tail, eocd + 16);
    if (count == 0xffff ||
        directoryLength == 0xffffffff ||
        directoryOffset == 0xffffffff) {
      final absolute = length - size + eocd;
      final locator = _at(absolute - 20, 20);
      if (_u32(locator, 0) != 0x07064b50 ||
          _u32(locator, 4) != 0 ||
          _u32(locator, 16) != 1) {
        throw const FormatException('ZIP64 目录无效');
      }
      final end = _at(_u64(locator, 8), 56);
      if (_u32(end, 0) != 0x06064b50 ||
          _u32(end, 16) != 0 ||
          _u32(end, 20) != 0) {
        throw const FormatException('ZIP64 分卷不支持');
      }
      count = _u64(end, 32);
      directoryLength = _u64(end, 40);
      directoryOffset = _u64(end, 48);
    }
    if (count > 250000 ||
        directoryLength > 32 * 1024 * 1024 ||
        directoryOffset + directoryLength > length) {
      throw const FormatException('ZIP 目录超出安全预算或已损坏');
    }
    _directory = _at(directoryOffset, directoryLength);
  }

  Iterable<SubtitleZipEntry> get entries => entriesFrom(0);

  Iterable<SubtitleZipEntry> entriesFrom(int startIndex) sync* {
    var cursor = directoryOffset;
    for (var i = 0; i < count; i++) {
      if (cursor + 46 > directoryOffset + directoryLength) {
        throw const FormatException('ZIP 目录被截断');
      }
      final header = _at(cursor, 46);
      if (_u32(header, 0) != 0x02014b50) {
        throw const FormatException('ZIP 条目目录损坏');
      }
      final nameLength = _u16(header, 28),
          extraLength = _u16(header, 30),
          commentLength = _u16(header, 32);
      if (nameLength == 0 ||
          nameLength > 4096 ||
          cursor + 46 + nameLength + extraLength + commentLength >
              directoryOffset + directoryLength) {
        throw const FormatException('ZIP 条目名称或边界无效');
      }
      final nameBytes = _at(cursor + 46, nameLength);
      String name;
      if (_u16(header, 8) & 0x800 != 0) {
        name = utf8.decode(nameBytes);
      } else {
        name = decodeTextWithFallback(nameBytes) ?? latin1.decode(nameBytes);
      }
      var compressed = _u32(header, 20),
          uncompressed = _u32(header, 24),
          offset = _u32(header, 42);
      final extra = _at(cursor + 46 + nameLength, extraLength);
      var at = 0;
      while (at + 4 <= extra.length) {
        final type = _u16(extra, at), n = _u16(extra, at + 2);
        at += 4;
        if (at + n > extra.length) throw const FormatException('ZIP 扩展信息损坏');
        if (type == 1) {
          var p = at;
          int next() {
            if (p + 8 > at + n) throw const FormatException('ZIP64 条目损坏');
            final v = _u64(extra, p);
            p += 8;
            return v;
          }

          if (uncompressed == 0xffffffff) uncompressed = next();
          if (compressed == 0xffffffff) compressed = next();
          if (offset == 0xffffffff) offset = next();
        }
        at += n;
      }
      cursor += 46 + nameLength + extraLength + commentLength;
      if (i < startIndex) continue;
      yield SubtitleZipEntry(
        name: name,
        index: i,
        flags: _u16(header, 8),
        method: _u16(header, 10),
        crc: _u32(header, 16),
        compressed: compressed,
        uncompressed: uncompressed,
        offset: offset,
        unixMode: _u32(header, 38) >> 16,
      );
    }
    if (cursor != directoryOffset + directoryLength) {
      throw const FormatException('ZIP 目录条目计数不一致');
    }
  }

  /// Bounded output sink sees every chunk immediately and validates CRC before
  /// returning. The resulting .part is still invisible to the library index.
  int extract(
    SubtitleZipEntry entry,
    String target, {
    required int maxBytes,
    required void Function(int bytes) account,
    required void Function() checkCancelled,
  }) {
    final output = File(target).openSync(mode: FileMode.write);
    try {
      final sink = _CheckedSink(output, maxBytes, account, checkCancelled);
      _extract(entry, sink, checkCancelled);
      output.flushSync();
      return sink.bytes;
    } finally {
      output.closeSync();
    }
  }

  /// Caption-sized payloads go directly to the parser. Avoid a temporary
  /// write+fsync+read+rename cycle for every tiny ZIP entry.
  Uint8List readBytes(
    SubtitleZipEntry entry, {
    required int maxBytes,
    required void Function(int) account,
    required void Function() checkCancelled,
  }) {
    final sink = _CheckedSink(null, maxBytes, account, checkCancelled);
    _extract(entry, sink, checkCancelled);
    return sink.memory.takeBytes();
  }

  void _extract(
    SubtitleZipEntry entry,
    _CheckedSink sink,
    void Function() checkCancelled,
  ) {
    if (entry.flags & 1 != 0) throw const FormatException('ZIP 已加密，请先解密');
    if (entry.method != 0 && entry.method != 8) {
      throw const FormatException('ZIP 压缩方式不支持（仅 STORE / DEFLATE）');
    }
    if (entry.uncompressed > sink.limit) {
      throw const FormatException('解压条目超过大小上限');
    }
    if (entry.isLink) throw const FormatException('不导入压缩包内的链接');
    final header = _at(entry.offset, 30);
    if (_u32(header, 0) != 0x04034b50 ||
        _u16(header, 8) != entry.method ||
        (_u16(header, 6) & 1) != 0) {
      throw const FormatException('ZIP 本地条目与目录不一致');
    }
    final start = entry.offset + 30 + _u16(header, 26) + _u16(header, 28);
    if (start + entry.compressed > directoryOffset) {
      throw const FormatException('ZIP 数据范围损坏');
    }
    ByteConversionSink? decoder;
    if (entry.method == 8) {
      decoder = ZLibDecoder(raw: true).startChunkedConversion(sink);
    }
    var read = 0;
    while (read < entry.compressed) {
      checkCancelled();
      final n = (entry.compressed - read).clamp(0, 64 * 1024);
      final chunk = _at(start + read, n);
      read += n;
      if (decoder != null) {
        decoder.add(chunk);
      } else {
        sink.add(chunk);
      }
    }
    decoder?.close();
    if (sink.bytes != entry.uncompressed || sink.crc != entry.crc) {
      throw const FormatException('字幕或压缩包 CRC / 长度校验失败');
    }
  }

  void close() => file?.closeSync();
}

class SubtitleZipEntry {
  const SubtitleZipEntry({
    required this.name,
    required this.index,
    required this.flags,
    required this.method,
    required this.crc,
    required this.compressed,
    required this.uncompressed,
    required this.offset,
    required this.unixMode,
  });
  final String name;
  final int index,
      flags,
      method,
      crc,
      compressed,
      uncompressed,
      offset,
      unixMode;
  bool get isDirectory => name.endsWith('/') || name.endsWith(r'\');
  bool get isLink => (unixMode & 0xf000) == 0xa000;
}

class _CheckedSink implements Sink<List<int>> {
  _CheckedSink(this.file, this.limit, this.account, this.check);
  final RandomAccessFile? file;
  final BytesBuilder memory = BytesBuilder(copy: false);
  final int limit;
  final void Function(int) account;
  final void Function() check;
  int bytes = 0, crc = 0;
  @override
  void add(List<int> data) {
    check();
    if (bytes + data.length > limit) throw const FormatException('实际解压量超过上限');
    account(data.length);
    if (file != null) {
      file!.writeFromSync(data);
    } else {
      memory.add(data);
    }
    crc = getCrc32(data, crc);
    bytes += data.length;
  }

  @override
  void close() {}
}

int _u16(Uint8List b, int p) =>
    ByteData.sublistView(b).getUint16(p, Endian.little);
int _u32(Uint8List b, int p) =>
    ByteData.sublistView(b).getUint32(p, Endian.little);
int _u64(Uint8List b, int p) {
  final value = ByteData.sublistView(b).getUint64(p, Endian.little);
  if (value < 0 || value > 0x1fffffffffffff) {
    throw const FormatException('ZIP64 数值超出范围');
  }
  return value;
}
