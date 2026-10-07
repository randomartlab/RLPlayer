import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/player_lyric_settings.dart';
import '../../providers/ui_settings_provider.dart';
import '../../utils/ui_tokens.dart';
import 'lyric_view.dart';

/// 封面视图下方的当前字幕行（T-B04），无字幕时回落专辑名。
///
/// 对齐 KikoFlu `widgets/player/lyric_display_widget.dart` 的 LyricDisplay：
/// 有词 → 当前行（small 档，主色加粗）；无词 → 专辑名（次要色，单行省略）。
///
/// 位置放在"标题 + 艺术家"之后、进度条之前，而不是紧贴封面：PRD §4.7 要求
/// 音轨名完整显示不省略，大字体档下再压一层上去会先挤掉标题。字面上仍在
/// 封面下方，观感一致，但不牺牲既有规格。
class CoverLyricLine extends StatelessWidget {
  const CoverLyricLine({
    super.key,
    required this.controller,
    this.albumName,
  });

  final LyricController controller;

  /// 无字幕时的回落文本（我方 AudioTrack.artist 存的就是所属作品标题）。
  final String? albumName;

  @override
  Widget build(BuildContext context) {
    if (!controller.hasLyrics) return _fallback(context);

    // 只在有字幕时监听控制器：换行是高频事件，无词状态没必要跟着重建。
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final settings = context.watch<PlayerLyricSettingsProvider>().settings;
        final scale = context.watch<UiSettingsProvider>().lyricFontScale;
        final scheme = Theme.of(context).colorScheme;
        return AnimatedSize(
          duration: UiMotion.lyricFade,
          curve: UiMotion.reversalsCurve,
          alignment: Alignment.center,
          child: ConstrainedBox(
            // 保底一行高：文本从空变有、或切到很短的一行时不塌下去跳动。
            constraints: const BoxConstraints(minHeight: 23),
            child: Text(
              // 首行之前（activeIndex 还是 -1）与行间空隙给音符占位，
              // 而不是整块消失 —— 消失会让人觉得字幕功能坏了。
              controller.activeText ?? '♪',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.bold,
                    fontSize: settings.smallFontSize * scale,
                    height: settings.smallLineHeight,
                  ),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        );
      },
    );
  }

  Widget _fallback(BuildContext context) {
    final album = albumName;
    if (album == null || album.trim().isEmpty) {
      // 既没字幕也没专辑名：不占位（这一档本来就是"封面下额外一行"，
      // 没有内容时应该把高度让给进度条，而不是留一行空白）。
      return const SizedBox.shrink();
    }
    return Text(
      album,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
      textAlign: TextAlign.center,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
