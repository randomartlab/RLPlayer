import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/subtitle_zip_reader.dart';

void main() {
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('sub-zip-');
  });
  tearDown(() async {
    await temp.delete(recursive: true);
  });
  Future<File> make() async {
    final archive = Archive()
      ..add(ArchiveFile.bytes('track.lrc', utf8.encode('[00:00.00]actual')));
    return File('${temp.path}/input.zip')
      ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
  }

  test('CRC failure never reports a valid subtitle', () async {
    final file = await make();
    final bytes = file.readAsBytesSync();
    for (var i = 0; i < bytes.length - 46; i++) {
      if (ByteData.sublistView(bytes).getUint32(i, Endian.little) ==
          0x02014b50) {
        bytes[i + 16] ^= 255;
        break;
      }
    }
    file.writeAsBytesSync(bytes);
    final reader = SubtitleZipReader(file.path);
    try {
      expect(
        () => reader.extract(
          reader.entries.single,
          '${temp.path}/part',
          maxBytes: 1024,
          account: (_) {},
          checkCancelled: () {},
        ),
        throwsFormatException,
      );
    } finally {
      reader.close();
    }
  });
  test('declared or actual output budget rejects inflated entries', () async {
    final file = await make();
    final reader = SubtitleZipReader(file.path);
    try {
      expect(
        () => reader.extract(
          reader.entries.single,
          '${temp.path}/part',
          maxBytes: 2,
          account: (_) {},
          checkCancelled: () {},
        ),
        throwsFormatException,
      );
    } finally {
      reader.close();
    }
  });
  test('central directory cursor skips payloads already committed', () async {
    final archive = Archive();
    for (var i = 0; i < 10; i++) {
      archive.add(ArchiveFile.bytes('$i.lrc', utf8.encode('[00:00.00]$i')));
    }
    final file = File('${temp.path}/input.zip')
      ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
    final reader = SubtitleZipReader(file.path);
    try {
      expect(reader.entriesFrom(8).map((e) => e.index), [8, 9]);
    } finally {
      reader.close();
    }
  });
}
