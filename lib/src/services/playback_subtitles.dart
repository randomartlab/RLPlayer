import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';

import '../models/audio_track.dart';
import '../models/lyric.dart';
import '../models/subtitle_entry.dart';
import 'scan_rules.dart';
import 'subtitle_formats.dart';
import 'subtitle_matcher.dart';
import 'subtitle_resolver.dart';
import 'app_log.dart';
import 'work_identity.dart';

class LoadedPlaybackSubtitle {
  const LoadedPlaybackSubtitle(this.source, this.lyrics, [this.signature]);
  final String? signature;
  final ResolvedSubtitle source;
  final Lyrics? lyrics;
}

/// Pure source ordering plus bounded IO. The caller owns the generation guard.
Future<LoadedPlaybackSubtitle> loadPlaybackSubtitle(
  AudioTrack track, {
  required List<SubtitleEntry> entries,
  String? manualPath,
  bool libraryFirst = true,
  Future<List<int>> Function(String)? readLocal,
  Future<String?> Function(String)? readRemote,
  Future<String?> Function(String, Map<String, String>)? readRemoteWithHeaders,
  Iterable<String>? audioRelativePaths,
}) async {
  final candidates = <ResolvedSubtitle>[];
  if (manualPath != null) {
    candidates.add(
      ResolvedSubtitle(
        origin: SubtitleOrigin.manual,
        path: manualPath,
        displayName: manualPath.split('/').last,
      ),
    );
  }
  final trackWork = canonicalWorkKey(track.rjCode);
  final workEntries = entries
      .where(
        (e) => trackWork == null || canonicalWorkKey(e.workKey) == trackWork,
      )
      .toList();
  final relative = track.relativePath?.replaceAll(r'\', '/');
  // Use the same directory decision as the detail count and file-tree badges.
  // Stored asset names may differ from original names after import deduplication.
  final audioPath = relative ?? track.matchingName;
  final matched = subtitlePathCandidates(
    audioPath,
    workEntries,
    pathOf: (e) => e.relativePath.isEmpty ? e.matchingName : e.relativePath,
    nameOf: (e) => e.matchingName,
    audioPaths: audioRelativePaths ?? [audioPath],
    allowNumberedAlignment: true,
  );
  final library = matched.map(
    (e) => ResolvedSubtitle(
      origin: SubtitleOrigin.library,
      path: e.path,
      displayName: e.name,
    ),
  );
  final storedSidecarPaths = <String>{
    ...[track.lyricPath, track.subtitlePath].whereType<String>(),
  };
  String? localRoot;
  if (relative != null &&
      track.source.startsWith('/') &&
      !p.isAbsolute(relative) &&
      !relative.split('/').contains('..')) {
    localRoot = track.source;
    for (var i = 0; i < relative.split('/').length; i++) {
      localRoot = p.dirname(localRoot!);
    }
  }
  final storedSidecars = subtitlePathCandidates(
    audioPath,
    storedSidecarPaths.toList(),
    pathOf: (path) => localRoot != null && p.isWithin(localRoot, path)
        ? p.relative(path, from: localRoot)
        : p.basename(path),
    audioPaths: audioRelativePaths ?? [audioPath],
  );
  final sidecarPaths = <String>{};
  // Existing scanned nodes may predate the matching fix, or a caption may have
  // been added after scanning. Refresh only this audio's directory, without
  // requiring a destructive rescan or looking through other works.
  if (readLocal == null && track.source.startsWith('/')) {
    try {
      var inspected = 0;
      await for (final item in File(
        track.source,
      ).parent.list(followLinks: false)) {
        if (++inspected > 2048) break;
        if (item is File &&
            isSubtitleCandidateFileName(item.path) &&
            subtitleMatchRank(track.matchingName, p.basename(item.path)) > 0) {
          sidecarPaths.add(item.path);
        }
      }
    } catch (_) {
      /* Stored sidecars and library sources remain usable. */
    }
  }
  final orderedSidecars = subtitlePathCandidates(
    track.matchingName,
    sidecarPaths.toList(),
    // These are all in the audio's directory, already checked above.
    pathOf: p.basename,
    audioPaths: [track.matchingName],
  );
  final sidecars = <String>{...orderedSidecars, ...storedSidecars}.map(
    (path) => ResolvedSubtitle(
      origin: SubtitleOrigin.sidecar,
      path: path,
      displayName: path.split('/').last,
    ),
  );
  final remoteHeaders = <String, Map<String, String>>{};
  final remoteNames = <String, String>{};
  final remote = <ResolvedSubtitle>[];
  for (final candidate in track.subtitleCandidates) {
    if (remoteHeaders.containsKey(candidate.url)) continue;
    remoteHeaders[candidate.url] = candidate.headers;
    remoteNames[candidate.url] = candidate.name;
    remote.add(
      ResolvedSubtitle(
        origin: SubtitleOrigin.remoteUrl,
        url: candidate.url,
        displayName: candidate.name,
      ),
    );
  }
  if (track.subtitleUrl != null &&
      !remoteHeaders.containsKey(track.subtitleUrl)) {
    remote.add(
      ResolvedSubtitle(
        origin: SubtitleOrigin.remoteUrl,
        url: track.subtitleUrl,
        displayName: track.originalFileName ?? track.title,
      ),
    );
  }
  // "Library last" includes server captions, just as it does local sidecars.
  candidates.addAll(
    libraryFirst
        ? [...library, ...sidecars, ...remote]
        : [...sidecars, ...remote, ...library],
  );
  for (final source in candidates) {
    try {
      String? text;
      if (source.path != null) {
        final path = source.path!;
        List<int> bytes;
        if (readLocal != null) {
          bytes = await readLocal(path);
        } else if (path.startsWith('asset:')) {
          bytes = (await rootBundle.load(
            path.substring(6),
          )).buffer.asUint8List();
        } else {
          final file = File(path);
          if (await file.length() > 8 * 1024 * 1024) continue;
          bytes = await file.readAsBytes();
        }
        text = decodeTextWithFallback(bytes);
      } else {
        final headers = remoteHeaders[source.url!] ?? track.headers;
        text = readRemoteWithHeaders != null
            ? await readRemoteWithHeaders(source.url!, headers)
            : readRemote != null
            ? await readRemote(source.url!)
            : await _remote(source.url!, headers);
      }
      final lyrics = text == null
          ? null
          : parseSubtitle(
              text,
              filePath: source.path ?? remoteNames[source.url] ?? source.url,
            );
      if (lyrics != null && !lyrics.isEmpty) {
        return LoadedPlaybackSubtitle(
          source,
          lyrics,
          sha256.convert(utf8.encode(text!)).toString(),
        );
      }
    } catch (e) {
      AppLog.instance.warn(
        'Subtitle',
        '候选不可读，继续下一份 origin=${source.origin.name} name=${source.displayName} error=${e.runtimeType}',
      );
    }
  }
  AppLog.instance.info(
    'Subtitle',
    '未找到可用时间轴 work=${track.rjCode} audio=${track.matchingName} candidates=${candidates.length}',
  );
  return const LoadedPlaybackSubtitle(
    ResolvedSubtitle(origin: SubtitleOrigin.none),
    null,
  );
}

Future<String?> _remote(String url, Map<String, String> headers) async {
  final response =
      await Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 15),
        ),
      ).get<ResponseBody>(
        url,
        options: Options(responseType: ResponseType.stream, headers: headers),
      );
  final body = response.data;
  if (body == null) return null;
  final bytes = <int>[];
  await for (final chunk in body.stream) {
    if (bytes.length + chunk.length > 8 * 1024 * 1024) {
      throw StateError('在线字幕超过大小限制');
    }
    bytes.addAll(chunk);
  }
  return decodeTextWithFallback(bytes);
}
