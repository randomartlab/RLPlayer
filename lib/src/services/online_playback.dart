import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/audio_track.dart';
import '../models/online_models.dart';
import '../models/work.dart';
import 'file_tree_order.dart';
import 'kikoeru_api_service.dart';
import 'online_file_paths.dart';
import 'scan_rules.dart';
import 'subtitle_matcher.dart';
import 'work_identity.dart';

List<OnlineFileNode> sortedOnlineFiles(List<OnlineFileNode> nodes) =>
    [...nodes]..sort(
      (a, b) => a.isFolder == b.isFolder
          ? naturalFileCompare(a.title, b.title)
          : a.isFolder
          ? -1
          : 1,
    );

List<OnlineFileNode> orderedOnlineAudio(List<OnlineFileNode> tree) {
  final audio = <OnlineFileNode>[];
  void collect(List<OnlineFileNode> nodes) {
    for (final node in sortedOnlineFiles(nodes)) {
      if (node.isFolder) {
        collect(node.children);
      } else if (node.isAudio) {
        audio.add(node);
      }
    }
  }

  collect(tree);
  return audio;
}

bool _isLocalAudio(FileNode node) =>
    !node.isDirectory &&
    !node.isVideoFile &&
    !node.isImageFile &&
    !node.isSubtitleFile &&
    classifyFile(node.name) == FileClass.audio &&
    node.filePath != null &&
    classifyFile(p.basename(node.filePath!)) == FileClass.audio;

typedef OnlineAudioSource = ({
  String source,
  Map<String, String> headers,
  FileNode? local,
});

/// Shared eligibility for the browser and queue. Exact original paths win;
/// basename fallback is only safe when unique on both sides of the index.
Future<Map<OnlineFileNode, OnlineAudioSource>> resolveOnlineAudioSources({
  required List<OnlineFileNode> audio,
  required Map<OnlineFileNode, String> paths,
  required KikoeruApiService api,
  required List<FileNode> localNodes,
}) async {
  final exact = <String, FileNode>{};
  final byName = <String, FileNode?>{};
  for (final node in localNodes.where(_isLocalAudio)) {
    exact.putIfAbsent(node.relativePath, () => node);
    final key = audioMatchKey(node.name);
    byName[key] = byName.containsKey(key) ? null : node;
  }
  final onlineCounts = <String, int>{};
  if (byName.isNotEmpty) {
    for (final node in audio) {
      final key = audioMatchKey(node.title);
      onlineCounts.update(key, (count) => count + 1, ifAbsent: () => 1);
    }
  }

  final result = <OnlineFileNode, OnlineAudioSource>{};
  for (final node in audio) {
    final relative = paths[node];
    if (relative == null || classifyFile(node.title) == FileClass.video) {
      continue;
    }
    var local = exact[relative];
    if (local == null && byName.isNotEmpty) {
      final key = audioMatchKey(node.title);
      if (onlineCounts[key] == 1) local = byName[key];
    }
    final file = local?.filePath;
    if (file != null && await File(file).exists()) {
      result[node] = (source: file, headers: const {}, local: local);
      continue;
    }
    try {
      final url = api.nodeStreamUrl(node);
      final uri = Uri.tryParse(url);
      if (uri == null ||
          (uri.scheme != 'https' && uri.scheme != 'http') ||
          uri.host.isEmpty) {
        continue;
      }
      result[node] = (
        source: url,
        headers: api.mediaHeadersFor(url),
        local: null,
      );
    } catch (_) {
      // A missing or malformed stream URL does not make other rows unusable.
    }
  }
  return result;
}

Future<List<AudioTrack>> onlinePlaybackTracks({
  required OnlineWork work,
  required List<OnlineFileNode> tree,
  required KikoeruApiService api,
  Work? localWork,
  List<FileNode> localNodes = const [],
  Map<OnlineFileNode, String>? resourcePaths,
}) async {
  final paths = resourcePaths ?? onlineFilePaths(tree, skipUnavailable: true);
  final audio = orderedOnlineAudio(tree).where(paths.containsKey).toList();
  final sources = await resolveOnlineAudioSources(
    audio: audio,
    paths: paths,
    api: api,
    localNodes: localNodes,
  );
  if (sources.isEmpty) return const [];
  final audioPaths = audio.map((node) => paths[node]!).toList();
  final captions = paths.keys
      .where((n) => !n.isFolder && isSubtitleCandidateFileName(n.title))
      .toList();
  final result = <AudioTrack>[];
  for (final entry in sources.entries) {
    final node = entry.key;
    final relative = paths[node]!;
    final (:source, :headers, :local) = entry.value;
    final captionsForTrack = subtitlePathCandidates(
      relative,
      captions,
      pathOf: (n) => paths[n]!,
      audioPaths: audioPaths,
    );
    final remoteCaptions = <RemoteSubtitleCandidate>[];
    for (final caption in captionsForTrack) {
      try {
        final url = api.nodeStreamUrl(caption);
        remoteCaptions.add(
          RemoteSubtitleCandidate(
            url: url,
            name: caption.title,
            headers: api.mediaHeadersFor(url),
          ),
        );
      } catch (_) {
        // A broken caption link must not remove the audio from the queue.
      }
    }
    result.add(
      AudioTrack(
        id: local != null
            ? 'node_${local.id}'
            : 'online_${work.id}_${node.hash ?? relative}',
        title: p.basenameWithoutExtension(node.title),
        artist: work.title,
        source: source,
        headers: headers,
        artworkPath: localWork?.coverPath,
        artworkUrl: api.coverUrl(work.id),
        lyricPath: local?.lyricPath,
        subtitlePath: local?.subtitlePath,
        subtitleUrl: remoteCaptions.firstOrNull?.url,
        subtitleCandidates: remoteCaptions,
        rjCode: canonicalWorkKey(work.sourceId ?? work.rjCode),
        onlineWorkId: work.id,
        originalFileName: node.title,
        relativePath: relative,
      ),
    );
  }
  return result;
}
