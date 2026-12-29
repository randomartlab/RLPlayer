import 'package:flutter/material.dart';

import '../utils/theme.dart';
import '../utils/ui_tokens.dart';

enum WorkFileKind { audio, lyric, subtitle, image, video, other }

/// A file is not selected just because it has a particular type.
/// Only the current audio receives an accent surface; all other rows are quiet.
class WorkFileRow extends StatelessWidget {
  const WorkFileRow({
    super.key,
    required this.name,
    required this.kind,
    this.indent = 0,
    this.ordinal,
    this.metadata = const [],
    this.current = false,
    this.playing = false,
    this.dense = false,
    this.onTap,
    this.onLongPress,
  });
  final String name;
  final WorkFileKind kind;
  final double indent;
  final int? ordinal;
  final List<String> metadata;
  final bool current, playing, dense;
  final VoidCallback? onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final type = AppTypography.of(context);
    final foreground = current ? scheme.onPrimaryContainer : null;
    final secondary = foreground ?? scheme.onSurfaceVariant;
    const radius = BorderRadius.all(Radius.circular(UiRadii.list));
    final icon = switch (kind) {
      WorkFileKind.audio =>
        current && playing
            ? Icons.graphic_eq_rounded
            : Icons.music_note_outlined,
      WorkFileKind.lyric => Icons.lyrics_outlined,
      WorkFileKind.subtitle => Icons.subtitles_outlined,
      WorkFileKind.image => Icons.image_outlined,
      WorkFileKind.video => Icons.movie_outlined,
      WorkFileKind.other => Icons.insert_drive_file_outlined,
    };
    final label = switch (kind) {
      WorkFileKind.audio => '音频',
      WorkFileKind.lyric => '歌词',
      WorkFileKind.subtitle => '字幕',
      WorkFileKind.image => '图片',
      WorkFileKind.video => '视频',
      WorkFileKind.other => '文件',
    };
    final parts = [label, ...metadata, if (current) playing ? '正在播放' : '当前音轨'];
    final metadataText = [
      if (ordinal != null) ordinal.toString().padLeft(2, '0'),
      ...parts,
    ].join(' · ');
    final actionIcon = kind == WorkFileKind.audio || kind == WorkFileKind.video
        ? Icons.play_arrow_rounded
        : Icons.open_in_full_rounded;
    return Semantics(
      selected: current,
      child: Material(
        color: current ? scheme.primaryContainer : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: radius,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: dense ? 44 : 64),
            child: dense
                ? Padding(
                    padding: EdgeInsets.only(
                      left: UiSpacing.small + indent,
                      top: 6,
                      right: UiSpacing.small,
                      bottom: 6,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        SizedBox(
                          width: 20,
                          height: 20,
                          child: Icon(icon, size: 20, color: secondary),
                        ),
                        const SizedBox(width: UiSpacing.small),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                name,
                                style:
                                    (current
                                            ? type.currentFileName
                                            : type.fileName)
                                        .copyWith(color: foreground),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                metadataText,
                                style: type.fileMetadata.copyWith(
                                  color: secondary,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        if (onTap != null)
                          Padding(
                            padding: const EdgeInsets.only(
                              left: UiSpacing.small,
                            ),
                            child: Icon(actionIcon, size: 18, color: secondary),
                          ),
                      ],
                    ),
                  )
                : Padding(
                    padding: EdgeInsets.only(
                      left: UiSpacing.medium + indent,
                      top: 10,
                      right: UiSpacing.small,
                      bottom: 10,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: SizedBox(
                            width: 26,
                            child: Icon(icon, size: 22, color: secondary),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                name,
                                style:
                                    (current
                                            ? type.regularCurrentFileName
                                            : type.regularFileName)
                                        .copyWith(color: foreground),
                              ),
                              const SizedBox(height: UiSpacing.xSmall),
                              Text(
                                metadataText,
                                style: type.regularFileMetadata.copyWith(
                                  color: secondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (onTap != null)
                          Padding(
                            padding: const EdgeInsets.only(
                              left: UiSpacing.small,
                              top: 3,
                            ),
                            child: Icon(actionIcon, size: 18, color: secondary),
                          ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
