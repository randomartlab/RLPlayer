import 'dart:io';

import 'package:flutter/material.dart';

import '../models/net_meta.dart';
import '../models/work.dart';
import '../models/work_edition.dart';
import '../providers/library_provider.dart';
import '../services/work_identity.dart';
import '../services/privacy_mode.dart';
import 'artwork_image.dart';
import 'work_browse_bits.dart';
import 'subtitle_badges.dart';
import '../providers/mirror_provider.dart';
import '../providers/subtitle_library_provider.dart';
import 'package:provider/provider.dart';
import '../utils/cover_loading.dart';
import '../utils/interaction.dart';
import '../utils/ui_tokens.dart';
import 'work_status_sheet.dart';

/// 作品卡片三变体（KikoFlu `enhanced_work_card.dart` 移植 + 本地化改造，
/// PRD §5.4 / UI 规范 §4.1）。
///
/// - 中卡（大网格/封面墙）：封面 AspectRatio 1.3 + 信息区；
/// - 紧凑卡（小网格）：封面 1.0 正方形 + 单行标题（§4.7 例外条款）；
/// - 全卡（列表模式）：80×80 封面 + 右侧两行信息。
///
/// 信息区字段本地优先（PRD §5.4）：标题必有；社团名有则显示；
/// 总时长 + 音轨数必有；评分/CV/标签行仅 NetMeta 已缓存时显示（M4 引入，
/// 未缓存时整行隐藏，卡片自动收拢不留空白）。
class WorkCardVariant {
  const WorkCardVariant._();

  /// 实测 asmr.one 封面 24/24 为 560×420（4:3 横版，2026-09-01 采集）。
  static const double compactCoverRatio = 4 / 3;
  static const double mediumCoverRatio = 4 / 3;
  static const double listCoverSize = 80;
}

enum WorkCardSize { compact, medium, list }

/// 按作品号复用的长按防抖（T-D09）。
///
/// 卡片是 StatelessWidget 且封面墙每帧重建，guard 不能挂在实例上；
/// 用全局 Map 又要防泄漏 —— 键是作品号，数量与库容量同阶（数百），
/// 一个 OpeningGuard 几十字节，可接受。
final Map<String, OpeningGuard> _longPressGuards = {};

OpeningGuard _longPressGuard(String key) =>
    _longPressGuards.putIfAbsent(key, OpeningGuard.new);

class EnhancedWorkCard extends StatelessWidget {
  const EnhancedWorkCard({
    super.key,
    required this.work,
    required this.onTap,
    this.size = WorkCardSize.medium,
    this.onLongPress,
  });

  final Work work;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final WorkCardSize size;

  @override
  Widget build(BuildContext context) {
    // 长按快速标记（T-E01）：默认行为放在卡片内部而不是逐个调用点传参。
    // 封面墙的卡散在 works/my/search 五处列表里，逐处传必漏（紧凑卡就是这么
    // 漏掉 onLongPress 的）；放这里所有作品卡一次生效。
    // 防抖（T-D09）：长按连点会把同一个 sheet 开两层，现象是"弹出又立刻
    // 消失"且第二层关不掉 —— 这不是性能问题，是可见故障，所以默认行为
    // 自带 guard（每个卡片一个实例，挂在 State 无关的局部静态里不行，
    // 因此用 Map 按作品号复用）。
    final effectiveLongPress =
        onLongPress ??
        () => _longPressGuard(work.rjCode ?? work.title).run(
          () => showWorkStatusSheet(
            context,
            rjCode: work.rjCode,
            serverWorkId: work.onlineWorkId,
            workTitle: work.title,
          ),
        );

    final meta = context.watch<LibraryProvider>().netMetaOf(work);
    final netTitle = meta?.netTitle;
    final useNetTitle =
        netTitle != null &&
        netTitle.isNotEmpty &&
        isBareWorkTitle(work.title, work.rjCode);
    final displayWork = work.copyWith(
      title: useNetTitle ? netTitle : work.title,
      circleName: meta?.netCircle ?? work.circleName,
      vasNames: {...work.vasNames, ...?meta?.netVas}.toList(),
    );
    return switch (size) {
      WorkCardSize.compact => _CompactCard(
        work: displayWork,
        onTap: onTap,
        onLongPress: effectiveLongPress,
        translatedTitle: _translationOf(meta, displayWork),
      ),
      WorkCardSize.list => _ListCard(
        work: displayWork,
        onTap: onTap,
        onLongPress: effectiveLongPress,
      ),
      WorkCardSize.medium => _MediumCard(
        work: displayWork,
        onTap: onTap,
        onLongPress: effectiveLongPress,
        translatedTitle: _translationOf(meta, displayWork),
      ),
    };
  }
}

/// 本地封面优先，失败时使用联网回退和固定比例占位。
class WorkCover extends StatelessWidget {
  const WorkCover({
    super.key,
    required this.work,
    this.borderRadius = UiRadii.cover,
    this.fit = BoxFit.cover,
  });

  final Work work;
  final double borderRadius;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final privacy = context.watch<PrivacyModeStore>().current;
    final hideCode = privacy.coverShouldBlur || privacy.hidesArtist;
    final coverPath = work.coverPath;
    final meta = context.watch<LibraryProvider>().netMetaOf(work);
    final subtitles = context.watch<SubtitleLibraryProvider>();
    subtitles.confirmLocalMatch(
      work,
      () => context.read<LibraryProvider>().nodesOf(work),
    );
    final local =
        subtitles.labelForWork(work.rjCode) ??
        (work.hasSubtitle
            ? '本地·已匹配字幕'
            : work.hasLyric
            ? '本地·已匹配歌词'
            : null);
    final site = meta == null
        ? null
        : onlineCaptionLabel(
            hasSubtitle: meta.siteHasSubtitle,
            language: meta.captionLanguage,
            title: meta.netTitle ?? work.title,
          );
    return LayoutBuilder(
      builder: (context, box) => ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(child: _buildBody(coverPath)),
            if (!hideCode && work.rjCode != null)
              Positioned(
                top: 6,
                left: 6,
                right: 6,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: WorkCodeBadge(code: work.rjCode!),
                ),
              ),
            if (box.maxWidth >= 120 && (site != null || local != null))
              Positioned(
                left: 6,
                right: 6,
                bottom: 6,
                child: SubtitleBadges(
                  siteLabel: site,
                  localLabel: local,
                  onCover: true,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(String? coverPath) {
    // 解码宽度按"这一格实际多宽"算，而不是写死 640：
    // 封面墙一列只有 ~180dp，用 640 解码等于多解 3~4 倍的像素。
    return LayoutBuilder(
      builder: (context, constraints) {
        final logicalWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 200.0;
        final decodeWidth = coverCacheWidthFor(context, logicalWidth);

        if (coverPath != null && work.coverSource != CoverSource.placeholder) {
          return ArtworkImage(
            identity: work.id,
            image: ResizeImage(FileImage(File(coverPath)), width: decodeWidth),
            fit: fit,
            radius: borderRadius,
            errorBuilder: (context, _, _) =>
                _networkFallback(context, decodeWidth),
          );
        }
        return _networkFallback(context, decodeWidth);
      },
    );
  }

  /// 网络封面兜底（RJ 号 → asmr.one 封面 URL 直取；2026-09-02 实机反馈：
  /// 无图作品未显示网络封面——不依赖 NetMeta 缓存，URL 可直接组装）。
  Widget _networkFallback(BuildContext context, int decodeWidth) {
    final rj = work.rjCode;
    final numeric = rj != null
        ? int.tryParse(rj.replaceAll(RegExp(r'[^0-9]'), ''))
        : null;
    return ArtworkImage(
      identity: work.id,
      image: numeric == null
          ? null
          : ResizeImage(
              NetworkImage(
                metaCoverUrl(context, work) ??
                    context.read<MirrorProvider>().api.coverUrl(
                      work.onlineWorkId ?? numeric,
                    ),
              ),
              width: decodeWidth,
            ),
      fit: fit,
      radius: borderRadius,
      fallbackLabel: work.rjCode ?? work.title,
    );
  }
}

/// 008：可用译名 = NetMeta 网络标题翻译；空或与显示标题相同则不出现。
String? _translationOf(NetMeta? meta, Work displayWork) {
  final t = meta?.netTitleTrans;
  if (t == null || t.trim().isEmpty || t == displayWork.title) return null;
  return t;
}

String? _formatDuration(int? seconds) {
  if (seconds == null) return null;
  if (seconds < 60) return '$seconds 秒';
  if (seconds < 3600) return '${seconds ~/ 60} 分钟';
  return '${seconds ~/ 3600} 小时 ${(seconds % 3600) ~/ 60} 分';
}

class _MediumCard extends StatelessWidget {
  const _MediumCard({
    required this.work,
    required this.onTap,
    this.onLongPress,
    this.translatedTitle,
  });
  final Work work;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// 可用译名（网格全名弹层展示；null = 无）。
  final String? translatedTitle;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(UiRadii.cover),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Hero(
            tag: 'work_cover_${work.id}',
            flightShuttleBuilder: artworkFlightShuttle,
            placeholderBuilder: artworkFlightPlaceholder,
            child: AspectRatio(
              aspectRatio: 4 / 3,
              child: WorkCover(work: work, borderRadius: 16),
            ),
          ),
          const SizedBox(height: 10),
          BrowseWorkTitle(
            title: work.title,
            style: theme.textTheme.titleSmall,
            expand: BrowseTitleExpand.modal,
            translatedTitle: translatedTitle,
          ),
          const SizedBox(height: 5),
          Text(
            work.circleName ?? '本地音频',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 5),
          if (work.vasNames.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Text(
                'CV：${work.vasNames.join(' / ')}',
                style: theme.textTheme.bodySmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                [
                  if (context
                          .watch<LibraryProvider>()
                          .netMetaOf(work)
                          ?.netRateAverage !=
                      null)
                    '★${context.read<LibraryProvider>().netMetaOf(work)!.netRateAverage!.toStringAsFixed(1)}',
                  '${work.trackCount} 轨',
                  if (work.durationSeconds != null)
                    _formatDuration(work.durationSeconds)!,
                ].join(' · '),
                style: theme.textTheme.bodySmall?.copyWith(fontSize: 11),
              ),
              if (work.hasSubtitle || work.hasLyric)
                Icon(
                  work.hasSubtitle
                      ? Icons.subtitles_outlined
                      : Icons.lyrics_outlined,
                  size: 14,
                  color: scheme.primary,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CompactCard extends StatelessWidget {
  const _CompactCard({
    required this.work,
    required this.onTap,
    this.onLongPress,
    this.translatedTitle,
  });
  final Work work;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// 可用译名（网格全名弹层展示；null = 无）。
  final String? translatedTitle;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    onLongPress: onLongPress,
    borderRadius: BorderRadius.circular(UiRadii.cover),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 4 / 3,
          child: WorkCover(work: work),
        ),
        const SizedBox(height: 8),
        BrowseWorkTitle(
          title: work.title,
          compact: true,
          style: Theme.of(context).textTheme.labelLarge,
          expand: BrowseTitleExpand.modal,
          translatedTitle: translatedTitle,
        ),
        if (work.vasNames.isNotEmpty)
          Text(
            'CV：${work.vasNames.join(' / ')}',
            style: Theme.of(context).textTheme.bodySmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
      ],
    ),
  );
}

class _ListCard extends StatelessWidget {
  const _ListCard({required this.work, required this.onTap, this.onLongPress});
  final Work work;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(
        left: UiSpacing.large,
        right: UiSpacing.large,
        top: UiSpacing.xSmall,
        bottom: UiSpacing.small,
      ),
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(UiRadii.list),
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(UiRadii.list),
          child: Padding(
            padding: const EdgeInsets.all(UiSpacing.medium),
            child: Row(
              children: [
                SizedBox(
                  width: 88,
                  height: 76,
                  child: Hero(
                    tag: 'work_cover_${work.id}',
                    flightShuttleBuilder: artworkFlightShuttle,
                    placeholderBuilder: artworkFlightPlaceholder,
                    child: WorkCover(work: work),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      BrowseWorkTitle(
                        title: work.title,
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${work.circleName ?? '本地音频'} · ${work.trackCount} 轨',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                      if (work.vasNames.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            'CV：${work.vasNames.join(' / ')}',
                            style: theme.textTheme.bodySmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      SubtitleBadges(
                        siteLabel: onlineCaptionLabel(
                          hasSubtitle:
                              context
                                  .watch<LibraryProvider>()
                                  .netMetaOf(work)
                                  ?.siteHasSubtitle ??
                              false,
                          language: context
                              .read<LibraryProvider>()
                              .netMetaOf(work)
                              ?.captionLanguage,
                          title: work.title,
                        ),
                        localLabel:
                            context
                                .watch<SubtitleLibraryProvider>()
                                .labelForWork(work.rjCode) ??
                            (work.hasSubtitle
                                ? '本地·已匹配字幕'
                                : work.hasLyric
                                ? '本地·已匹配歌词'
                                : null),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String? metaCoverUrl(BuildContext context, Work work) =>
    context.read<LibraryProvider>().netMetaOf(work)?.netCoverUrl;
