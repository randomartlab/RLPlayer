import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../utils/ui_tokens.dart';

/// Coordinates two presentations of the same action without rebuilding the
/// detail on scroll. The inline button must live in a retained list header.
class DetailPlayHandoff {
  DetailPlayHandoff(ScrollController scroll) : _scroll = scroll {
    _scroll.addListener(geometryChanged);
  }

  final ScrollController _scroll;
  final _inline = GlobalKey();
  final _header = GlobalKey();
  final _above = ValueNotifier(false);
  bool _pending = false;
  bool _disposed = false;

  Widget inlineButton(VoidCallback onPlay) => ValueListenableBuilder<bool>(
    valueListenable: _above,
    builder: (context, above, child) => ExcludeFocus(
      excluding: above,
      child: ExcludeSemantics(
        excluding: above,
        child: IgnorePointer(ignoring: above, child: child),
      ),
    ),
    child: FilledButton.icon(
      key: _inline,
      onPressed: () {
        if (!_isAboveViewport) onPlay();
      },
      icon: const Icon(Icons.play_arrow_rounded),
      label: const Text('播放全部'),
    ),
  );

  Widget appBarSlot(VoidCallback? onPlay) => ValueListenableBuilder<bool>(
    valueListenable: _above,
    builder: (context, above, _) => SizedBox.square(
      dimension: UiControlSize.standard,
      child: above && onPlay != null
          ? IconButton(
              tooltip: '播放全部',
              icon: const Icon(Icons.play_circle_outline),
              onPressed: () {
                if (_isAboveViewport) onPlay();
              },
            )
          : null,
    ),
  );

  /// Scroll metrics and parent builds cover viewport changes; a change in
  /// header layout also matters when scroll extent stays the same.
  Widget watchHeader(Widget child) =>
      NotificationListener<SizeChangedLayoutNotification>(
        onNotification: (_) {
          geometryChanged();
          return false;
        },
        child: SizeChangedLayoutNotifier(key: _header, child: child),
      );

  void geometryChanged() {
    if (_pending || _disposed) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (!_disposed) _above.value = _isAboveViewport;
    });
    // Metrics notifications can arrive between frames without a build queued.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool get _isAboveViewport {
    if (!_scroll.hasClients) return false;
    final position = _scroll.position;
    if (!position.hasContentDimensions ||
        position.pixels <= position.minScrollExtent) {
      return false;
    }
    final render = _inline.currentContext?.findRenderObject();
    if (render is! RenderBox || !render.attached || !render.hasSize) {
      return false;
    }
    final header = _header.currentContext?.findRenderObject();
    if (header is! RenderBox || !header.attached || !header.hasSize) {
      return false;
    }
    final viewport = RenderAbstractViewport.maybeOf(header);
    if (viewport == null) return false;
    // Use scroll-space offsets; a retained header can be laid out but not painted.
    final button = MatrixUtils.transformRect(
      render.getTransformTo(header),
      render.paintBounds,
    );
    final bottom = viewport
        .getOffsetToReveal(
          header,
          0,
          rect: Rect.fromLTWH(button.left, button.bottom, button.width, 0),
        )
        .offset;
    return bottom.isFinite && position.pixels >= bottom;
  }

  void dispose() {
    _disposed = true;
    _scroll.removeListener(geometryChanged);
    _above.dispose();
  }
}

/// Retain the header (including the cover and play anchor) but not the body.
class RetainedDetailHeader extends StatefulWidget {
  const RetainedDetailHeader({super.key, required this.child});
  final Widget child;

  @override
  State<RetainedDetailHeader> createState() => _RetainedDetailHeaderState();
}

class _RetainedDetailHeaderState extends State<RetainedDetailHeader>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
