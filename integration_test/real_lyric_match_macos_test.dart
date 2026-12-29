// 真实资料评测：用本机 macOS 上的 RLPlayer 匹配内核，直接跑 ~/Downloads 里的
// 真实音频/歌词目录（只读，不写库），回答两个问题：
//   1) 同目录 音频+同名 lrc 能不能配对上；
//   2) 同一个作品的不同版本目录（有音效 / 无音效 / 转码格式）之间，歌词名能不能
//      跨目录找到对应音轨，又会不会误配到别的轨道。
// 运行：flutter test integration_test/real_lyric_match_macos_test.dart -d macos --no-pub
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/scan_rules.dart';
import 'package:kiko_local/src/services/subtitle_matcher.dart';
import 'package:path/path.dart' as p;

String _home() => Platform.environment['HOME']!;

List<FileSystemEntity> _entries(String path) {
  final d = Directory(path);
  if (!d.existsSync()) return const [];
  return d.listSync();
}

bool _isAudio(String name) => classifyFile(name) == FileClass.audio;
bool _isLyric(String name) => classifyFile(name) == FileClass.lyric;

/// 把音轨路径换成同名歌词路径（同目录、同基础名，仅换扩展名）。
String _asLyric(String audioPath) {
  final dot = audioPath.lastIndexOf('.');
  return '${dot > 0 ? audioPath.substring(0, dot) : audioPath}.lrc';
}

void main() {
  testWidgets('真实资料：同目录配对 + 跨版本目录匹配', (tester) async {
    final out = StringBuffer();
    void emit(String line) {
      out.writeln(line);
      debugPrint('[REAL] $line');
    }

    final home = _home();

    // ---------- Part 1：同目录 音频 + 同名 lrc ----------
    final workDirs = <Directory>[];
    final d1222 = Directory(p.join(home, 'Downloads', '12.22'));
    if (d1222.existsSync()) {
      for (final e in d1222.listSync()) {
        if (e is Directory) workDirs.add(e);
      }
    }
    for (final e in _entries(p.join(home, 'Downloads'))) {
      if (e is Directory) {
        final n = p.basename(e.path);
        if (n.startsWith('RJ01774150') || n.startsWith('RJ01783111')) {
          workDirs.add(e);
        }
      }
    }
    var totalAudio = 0, totalLyric = 0, totalMatched = 0;
    for (final work in workDirs..sort((a, b) => a.path.compareTo(b.path))) {
      final files = work.listSync(recursive: true).whereType<File>().toList();
      final audio = files
          .map((f) => p.relative(f.path, from: work.path))
          .where(_isAudio)
          .toList()
        ..sort();
      final lyric = files
          .map((f) => p.relative(f.path, from: work.path))
          .where(_isLyric)
          .toList()
        ..sort();
      // 与扫描器同一入口：以同目录文件名做关联。
      final assoc = associateSameName(audio, lyric);
      totalAudio += audio.length;
      totalLyric += lyric.length;
      totalMatched += assoc.length;
      final unused = lyric.where((l) => !assoc.values.contains(l)).toList();
      emit(
        '[SAME] ${p.basename(work.path)}: audio=${audio.length} lyric=${lyric.length} '
        'matched=${assoc.length} unusedLyric=${unused.length}',
      );
      for (final a in audio.where((a) => !assoc.containsKey(a))) {
        emit('  [SAME][MISS] audio=$a');
      }
      for (final u in unused.take(3)) {
        emit('  [SAME][UNUSED] lyric=$u');
      }
    }
    emit(
      '[SAME][SUM] works=${workDirs.length} audio=$totalAudio lyric=$totalLyric matched=$totalMatched',
    );

    // ---------- Part 2：跨版本目录 ----------
    final tg = Directory(p.join(home, 'Downloads', 'Telegram Desktop'));
    final series = <Directory>[];
    if (tg.existsSync()) {
      for (final e in tg.listSync()) {
        if (e is Directory) {
          final n = p.basename(e.path);
          if (RegExp(r'^(?:RJ|BJ|VJ)\d+', caseSensitive: false).hasMatch(n)) {
            series.add(e);
          }
        }
      }
    }
    for (final s in series..sort((a, b) => a.path.compareTo(b.path))) {
      final all = s
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => p.relative(f.path, from: s.path))
          .toList();
      final audio = all.where(_isAudio).toList()..sort();
      if (audio.length < 2) continue;
      emit('[VER] ${p.basename(s.path)}: audio=${audio.length}');

      // 2a) 每个音轨跟自己同名（换扩展名）的字幕能否配上。
      var selfNameOk = 0;
      for (final a in audio) {
        if (subtitleMatchRank(a, _asLyric(a)) > 0) selfNameOk++;
      }

      // 2b) 跨版本：把别的版本的文件名当作"字幕名"喂给当前音轨。
      var crossRawName = 0, crossAccepted = 0;
      for (final a in audio) {
        final dirA = p.dirname(a);
        for (final c in audio) {
          if (p.dirname(c) == dirA) continue;
          final raw = subtitleMatchRank(a, _asLyric(c));
          if (raw == 0) continue;
          crossRawName++;
          final hit = subtitlePathCandidates(
            a,
            [_asLyric(c)],
            pathOf: (x) => x,
            audioPaths: audio,
            allowNumberedAlignment: true,
          );
          if (hit.isNotEmpty) {
            crossAccepted++;
          } else {
            emit('  [VER][BLOCKED] audio=$a <- caption=${_asLyric(c)} rawRank=$raw');
          }
        }
      }
      emit(
        '[VER][SUM] ${p.basename(s.path)}: selfName=$selfNameOk/${audio.length} · '
        'crossVersionRawName=$crossRawName crossVersionAccepted=$crossAccepted',
      );
    }

    // ---------- Part 3：同作品号跨目录：中文歌词 → Telegram 日文音轨 ----------
    final lyricFolders = <String, List<File>>{}; // RJ code -> .lrc files
    void collectLyrics(Directory dir) {
      final code = RegExp(
        r'^(?:RJ|BJ|VJ)\d+',
        caseSensitive: false,
      ).firstMatch(p.basename(dir.path))?.group(0)?.toUpperCase();
      if (code != null) {
        final lrcs = dir
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.toLowerCase().endsWith('.lrc'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
        if (lrcs.isNotEmpty) lyricFolders[code] = lrcs;
      }
    }

    if (d1222.existsSync()) {
      for (final e in d1222.listSync()) {
        if (e is Directory) collectLyrics(e);
      }
    }
    for (final e in _entries(p.join(home, 'Downloads'))) {
      if (e is Directory) collectLyrics(e);
    }

    for (final s in series..sort((a, b) => a.path.compareTo(b.path))) {
      final code = RegExp(
        r'^(?:RJ|BJ|VJ)\d+',
        caseSensitive: false,
      ).firstMatch(p.basename(s.path))?.group(0)?.toUpperCase();
      final lrcs = code == null ? null : lyricFolders[code];
      if (lrcs == null || lrcs.isEmpty) continue;
      final audioAbs = s
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => _isAudio(p.basename(f.path)))
          .map((f) => f.path)
          .toList()
        ..sort();
      final capPaths = lrcs.map((f) => f.path).toList();
      var matched = 0;
      for (final a in audioAbs) {
        final hits = subtitlePathCandidates(
          a,
          capPaths,
          pathOf: (x) => x,
          audioPaths: audioAbs,
          allowNumberedAlignment: true,
        );
        if (hits.isNotEmpty) matched++;
        emit(
          '[LIB] $code audio=${p.basename(a)} -> '
          '${hits.isEmpty ? '(no match)' : hits.map((h) => p.basename(h)).join(' | ')}',
        );
      }
      emit(
        '[LIB][SUM] $code: lyrics=${capPaths.length} audio=${audioAbs.length} matched=$matched',
      );
    }

    final report = File(p.join(Directory.systemTemp.path, 'rlp_real_match_report.txt'));
    report.writeAsStringSync(out.toString());
    debugPrint('[REAL] report=${report.path}');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
