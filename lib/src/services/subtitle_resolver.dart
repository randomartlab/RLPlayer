/// 播放时"用哪一份字幕"的优先级决策（T-B06 自动加载 + T-B08 优先级 + T-B07 手动）。
///
/// 抽成纯函数的原因：这套顺序原来硬写在 `audio_player_screen._loadLyricsForCurrentTrack`
/// 里（lrc → vtt/srt → 在线 URL 三级 if/else），字幕库要插进这一串，
/// 在 UI 里改就没法测，而"优先级判错"的表现是用户明明导入了字幕却看不见，
/// 最难自查。决策与 IO 分开后，IO 侧只负责按结果读那一个文件。
library;

import 'subtitle_library_service.dart';
import 'work_identity.dart';

/// 字幕来源。顺序即语义优先级（在 [resolveSubtitle] 里按开关重排中间两级）。
enum SubtitleOrigin {
  /// 用户在字幕库/文件树里显式指定的（T-B07）。
  manual,

  /// 字幕库中央目录里匹配上的（T-B06）。
  library,

  /// 音轨同目录、扫描期已关联上的（原有行为）。
  sidecar,

  /// 服务端给的字幕 URL（在线播放）。
  remoteUrl,

  /// 哪都没有。
  none,
}

class ResolvedSubtitle {
  const ResolvedSubtitle({
    required this.origin,
    this.path,
    this.url,
    this.displayName,
  });

  final SubtitleOrigin origin;

  /// 本地文件路径（origin 为 manual/library/sidecar 时有）。
  final String? path;

  /// 远程字幕 URL（origin 为 remoteUrl 时有）。
  final String? url;

  /// 给人看的名字（用于播放器里标明"这条字幕来自字幕库"）。
  final String? displayName;

  bool get isLocalFile => path != null;

  bool get isRemote => url != null;

  bool get isNone => origin == SubtitleOrigin.none;
}

/// 决定当前音轨该用哪份字幕。
///
/// [manualPath] 恒最高：用户显式选过一次，任何自动匹配都不该把它盖掉，
/// 否则"加载为字幕"点完换一首回来又变回去了。
///
/// [libraryFirst] 决定中间两级顺序（T-B08 的开关，默认真）。
///
/// [audioName] 用音轨**完整文件名**（含扩展）：三层匹配的第〇层比的正是
/// 完整名，传去扩展的名字会让 `歌名.mp3.lrc` 这类命名判不中。
ResolvedSubtitle resolveSubtitle({
  String? manualPath,
  required String audioName,
  required List<SubtitleEntry> libraryEntries,
  String? sidecarPath,
  bool libraryFirst = true,
  String? remoteUrl,
  String? workKey,
}) {
  if (workKey != null) {
    final key = canonicalWorkKey(workKey);
    libraryEntries = libraryEntries
        .where((e) => key != null && canonicalWorkKey(e.workKey) == key)
        .toList();
  }
  if (manualPath != null && manualPath.isNotEmpty) {
    return ResolvedSubtitle(
      origin: SubtitleOrigin.manual,
      path: manualPath,
      displayName: _basename(manualPath),
    );
  }

  SubtitleEntry? fromLibrary;
  if (libraryFirst) {
    fromLibrary = matchLibraryEntryFor(audioName, libraryEntries);
    if (fromLibrary != null) {
      return ResolvedSubtitle(
        origin: SubtitleOrigin.library,
        path: fromLibrary.path,
        displayName: fromLibrary.name,
      );
    }
    if (sidecarPath != null && sidecarPath.isNotEmpty) {
      return ResolvedSubtitle(
        origin: SubtitleOrigin.sidecar,
        path: sidecarPath,
        displayName: _basename(sidecarPath),
      );
    }
  } else {
    if (sidecarPath != null && sidecarPath.isNotEmpty) {
      return ResolvedSubtitle(
        origin: SubtitleOrigin.sidecar,
        path: sidecarPath,
        displayName: _basename(sidecarPath),
      );
    }
    if (remoteUrl != null && remoteUrl.isNotEmpty) {
      return ResolvedSubtitle(origin: SubtitleOrigin.remoteUrl, url: remoteUrl);
    }
    fromLibrary = matchLibraryEntryFor(audioName, libraryEntries);
    if (fromLibrary != null) {
      return ResolvedSubtitle(
        origin: SubtitleOrigin.library,
        path: fromLibrary.path,
        displayName: fromLibrary.name,
      );
    }
  }

  if (remoteUrl != null && remoteUrl.isNotEmpty) {
    return ResolvedSubtitle(origin: SubtitleOrigin.remoteUrl, url: remoteUrl);
  }
  return const ResolvedSubtitle(origin: SubtitleOrigin.none);
}

String? _basename(String path) {
  final i = path.lastIndexOf('/');
  return i < 0 ? path : path.substring(i + 1);
}
