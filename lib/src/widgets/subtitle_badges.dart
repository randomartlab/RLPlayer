import 'package:flutter/material.dart';
import '../models/online_models.dart';

/// Distinct source labels; a work association alone is never called a match.
class SubtitleBadges extends StatelessWidget {
  const SubtitleBadges({
    super.key,
    this.work,
    this.siteLabel,
    this.localLabel,
    this.onCover = false,
  });
  final OnlineWork? work;
  final String? siteLabel;
  final String? localLabel;
  final bool onCover;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final site = siteLabel ?? work?.siteCaptionLabel;
    if (onCover) {
      final labels = [
        if (site != null)
          site.contains('简中')
              ? '站·简中'
              : site.contains('繁中')
              ? '站·繁中'
              : '站·字幕',
        if (localLabel != null) localLabel!.contains('匹配') ? '本·匹配' : '本·导入',
      ];
      if (labels.isEmpty) return const SizedBox.shrink();
      final fullLabel = [
        if (site != null) site,
        if (localLabel != null) localLabel!,
      ].join('；');
      // One translucent line, rather than two opaque blocks over the artwork.
      return Align(
        alignment: Alignment.bottomLeft,
        child: Tooltip(
          message: fullLabel,
          triggerMode: TooltipTriggerMode.longPress,
          child: Semantics(
            label: fullLabel,
            child: ExcludeSemantics(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .58),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    labels.join(' / '),
                    maxLines: 1,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    Widget badge(String text, bool local) => Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: local ? scheme.tertiaryContainer : scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: local
              ? scheme.onTertiaryContainer
              : scheme.onSecondaryContainer,
        ),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (site != null) badge(site, false),
        if (localLabel != null) badge(localLabel!, true),
      ],
    );
  }
}
