import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../utils/adaptive_viewport.dart';
import '../utils/ui_tokens.dart';
import 'playback_action_icon.dart';
import 'mini_player_visibility.dart';
import 'main_bottom_navigation_bar.dart';

/// One line only. The title still scales with the user's font preference;
/// constrained ellipsis keeps the 48dp transport controls independently tappable.
class CompactPlaybackBar extends StatefulWidget {
  const CompactPlaybackBar({
    super.key,
    required this.title,
    required this.playing,
    required this.onOpen,
    required this.onToggle,
    required this.onNext,
    this.progress = 0,
    this.progressIndicator,
    this.onCollapse,
    this.collapsed = false,
    this.visible = true,
    this.onClearanceChanged,
  });
  static double heightFor(BuildContext context) =>
      (MediaQuery.textScalerOf(context).scale(14) * 1.25 + 16).clamp(
        52.0,
        64.0,
      );
  final String title;
  final bool playing;
  final VoidCallback onOpen, onToggle, onNext;

  final double progress;
  final Widget? progressIndicator;
  final VoidCallback? onCollapse;
  final bool collapsed;

  /// Keep the bar mounted when suppressing it, so its clearance is released
  /// and any animation stops even if playback and collapse state are unchanged.
  final bool visible;

  /// Publishes only discrete height changes, after layout: expand start,
  /// collapse end, visibility changes, and height changes from text scaling.
  final ValueChanged<double>? onClearanceChanged;

  @override
  State<CompactPlaybackBar> createState() => _CompactPlaybackBarState();
}

class _CompactPlaybackBarState extends State<CompactPlaybackBar>
    with SingleTickerProviderStateMixin {
  static final _fadeFraction =
      UiMotion.fast.inMicroseconds / UiMotion.primary.inMicroseconds;
  static const _buttonSize = UiControlSize.standard;
  static const _minimumTitleWidth = UiSpacing.xLarge + 2 * UiSpacing.small;

  late final _expansion = AnimationController(
    vsync: this,
    duration: UiMotion.primary,
    value: widget.collapsed ? 0 : 1,
  )..addListener(_onAnimationTick);
  bool _reduceMotion = false;
  late double _height;
  bool _clearanceScheduled = false;
  double? _reportedClearance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final wasReduced = _reduceMotion;
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _height = CompactPlaybackBar.heightFor(context);
    if (wasReduced != _reduceMotion) _syncExpansion();
    _publishClearance();
  }

  @override
  void didUpdateWidget(covariant CompactPlaybackBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible ||
        widget.collapsed != oldWidget.collapsed) {
      _syncExpansion();
    }
    if (oldWidget.onClearanceChanged == null) _reportedClearance = null;
    _publishClearance();
  }

  void _syncExpansion() {
    if (!widget.visible || _reduceMotion) {
      _expansion.stop();
      _expansion.value = widget.collapsed ? 0 : 1;
    } else if (widget.collapsed) {
      _expansion.reverse();
    } else {
      _expansion.forward();
    }
  }

  void _onAnimationTick() {
    // Flutter may mark the ticker dismissed on the frame after value reaches
    // zero. The last painted edge, not the ticker status, releases clearance.
    if (_expansion.value == 0) _publishClearance();
  }

  double get _clearance =>
      widget.visible && (!widget.collapsed || _expansion.value > 0)
      ? _height
      : 0;

  void _publishClearance() {
    if (_clearanceScheduled ||
        widget.onClearanceChanged == null ||
        _reportedClearance == _clearance) {
      return;
    }
    _clearanceScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _clearanceScheduled = false;
      if (!mounted) return;
      final publish = widget.onClearanceChanged;
      final value = _clearance;
      if (publish == null || value == _reportedClearance) return;
      _reportedClearance = value;
      publish(value);
    });
  }

  @override
  void dispose() {
    _expansion.dispose();
    super.dispose();
  }

  Widget _control(String tooltip, Widget icon, VoidCallback? onPressed) =>
      SizedBox.square(
        dimension: _buttonSize,
        child: IconButton(tooltip: tooltip, icon: icon, onPressed: onPressed),
      );

  void _openIfExpanded() {
    if (widget.visible && !widget.collapsed) widget.onOpen();
  }

  void _nextIfExpanded() {
    if (widget.visible && !widget.collapsed) widget.onNext();
  }

  Widget _optional({
    required double opacity,
    required bool enabled,
    required Widget child,
  }) {
    return ExcludeFocus(
      excluding: !enabled,
      child: ExcludeSemantics(
        excluding: !enabled,
        child: IgnorePointer(
          ignoring: !enabled,
          child: TooltipVisibility(
            visible: enabled,
            child: Opacity(opacity: opacity, child: child),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final widthFallback = MediaQuery.sizeOf(context).width;
    final controlsWidth = widget.onCollapse == null
        ? _buttonSize
        : 2 * _buttonSize;
    final controls = Row(
      children: [
        if (widget.onCollapse != null)
          _control(
            widget.collapsed ? '展开播放条' : '收起播放条',
            Icon(
              widget.collapsed
                  ? Icons.unfold_more_rounded
                  : Icons.unfold_less_rounded,
            ),
            widget.onCollapse,
          ),
        // 014：形变图标由真实 playing 驱动；语义仍是下一动作，一次点击
        // 一次回调（onToggle 原样）。
        _control(
          widget.playing ? '暂停' : '播放',
          PlaybackActionIcon(playing: widget.playing),
          widget.onToggle,
        ),
      ],
    );
    final title = Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: UiSpacing.small),
        child: Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelLarge,
        ),
      ),
    );
    final open = InkWell(onTap: _openIfExpanded, child: title);
    final next = _control(
      '下一首',
      const Icon(Icons.skip_next_rounded),
      _nextIfExpanded,
    );
    final progress =
        widget.progressIndicator ??
        LinearProgressIndicator(
          value: widget.progress,
          minHeight: 2,
          backgroundColor: Colors.transparent,
        );
    return SizedBox(
      height: _height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final available = constraints.hasBoundedWidth
              ? constraints.maxWidth
              : widthFallback;
          final closedWidth = available.clamp(0.0, 100.0).toDouble();
          final availableRoom = available - controlsWidth;
          final hasNextSlot = availableRoom >= _minimumTitleWidth + _buttonSize;
          final nextWidth = hasNextSlot ? _buttonSize : 0.0;
          final optionalMinWidth = _minimumTitleWidth + nextWidth;
          final reveal = (availableRoom - optionalMinWidth).clamp(
            0.0,
            UiSpacing.large,
          );
          return AnimatedBuilder(
            animation: _expansion,
            builder: (context, _) {
              final t = _expansion.value;
              final shape = UiMotion.reversalsCurve.transform(t);
              final width = closedWidth + (available - closedWidth) * shape;
              final fade = UiMotion.entryCurve.transform(
                ((t - (1 - _fadeFraction)) / _fadeFraction)
                    .clamp(0.0, 1.0)
                    .toDouble(),
              );
              final room = width - controlsWidth;
              final titleRoom = room - nextWidth;
              // Avoid revealing text or actions through a partly clipped slot.
              // Ease the final few pixels of the reveal on narrow layouts too.
              final opacity = room < optionalMinWidth
                  ? 0.0
                  : reveal == 0
                  ? (t == 1 ? fade : 0.0)
                  : fade * ((room - optionalMinWidth) / reveal).clamp(0.0, 1.0);
              final optionalEnabled = opacity > 0 && !widget.collapsed;

              return Align(
                alignment: Alignment.bottomRight,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(
                    UiRadii.cover * (1 - shape),
                  ),
                  child: Material(
                    color: theme.colorScheme.surfaceContainerLow,
                    child: SizedBox(
                      width: width,
                      height: _height,
                      child: Stack(
                        children: [
                          Positioned(
                            left: 0,
                            top: 0,
                            bottom: 0,
                            width: titleRoom.clamp(0.0, available).toDouble(),
                            child: _optional(
                              opacity: opacity,
                              enabled: optionalEnabled,
                              child: open,
                            ),
                          ),
                          if (hasNextSlot)
                            Positioned(
                              right: controlsWidth,
                              top: (_height - _buttonSize) / 2,
                              child: _optional(
                                opacity: opacity,
                                enabled: optionalEnabled,
                                child: next,
                              ),
                            ),
                          Positioned(
                            right: 0,
                            top: (_height - _buttonSize) / 2,
                            width: controlsWidth,
                            child: controls,
                          ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            height: 2,
                            child: IgnorePointer(child: progress),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// One app-level transport and clearance owner. The navigator and home content
/// share the same reservation; only the current route's inset consumes it.
class PlaybackBarHost extends StatefulWidget {
  const PlaybackBarHost({
    super.key,
    required this.child,
    required this.routes,
    required this.hasTrack,
    this.rootNavigationHeight = 0,
    this.rootLiquidGlass,
    required this.title,
    required this.playing,
    required this.onOpen,
    required this.onToggle,
    required this.onNext,
    this.progressIndicator,
  });

  final Widget child;
  final MiniPlayerRouteObserver routes;
  final bool hasTrack, playing;
  final double rootNavigationHeight;

  /// When the root has adaptive navigation, compute the dock from its same
  /// safe viewport; the value selects which bottom navigation height to use.
  final bool? rootLiquidGlass;
  final String title;
  final VoidCallback onOpen, onToggle, onNext;
  final Widget? progressIndicator;

  /// The root applies this as body padding, above its own bottom navigation.
  static double rootClearanceOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_RootBarClearance>()?.height ??
      0;

  @override
  State<PlaybackBarHost> createState() => _PlaybackBarHostState();
}

class _PlaybackBarHostState extends State<PlaybackBarHost> {
  double _height = 0;
  bool _refreshScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.routes.topRoute.addListener(_refresh);
    MiniPlayerController.playerRoutesChanged.addListener(_refresh);
    MiniPlayerController.holdCount.addListener(_refresh);
    MiniPlayerController.collapsed.addListener(_refresh);
  }

  @override
  void didUpdateWidget(covariant PlaybackBarHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.routes == oldWidget.routes) return;
    oldWidget.routes.topRoute.removeListener(_refresh);
    widget.routes.topRoute.addListener(_refresh);
  }

  void _refresh() {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      setState(() {});
      return;
    }
    // A route or its hold can change during the navigator's own build.
    if (_refreshScheduled) return;
    _refreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (mounted) setState(() {});
    });
  }

  void _setHeight(double height) {
    if (_height != height) setState(() => _height = height);
  }

  @override
  void dispose() {
    widget.routes.topRoute.removeListener(_refresh);
    MiniPlayerController.collapsed.removeListener(_refresh);
    MiniPlayerController.playerRoutesChanged.removeListener(_refresh);
    MiniPlayerController.holdCount.removeListener(_refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final route = widget.routes.topRoute.value;
    final atRoot = route?.isFirst ?? true;
    final visible =
        widget.hasTrack &&
        !MiniPlayerController.hasPlayerRoute(widget.routes.navigator) &&
        route?.settings.name != MiniPlayerController.playerRouteName &&
        route is! PopupRoute &&
        MiniPlayerController.holdCount.value == 0 &&
        media.viewInsets.bottom == 0;
    final collapsed = MiniPlayerController.collapsed.value;
    // Reserve before the first moving frame. The bar reports collapse-end,
    // keeping the previous reservation across all intermediate frames.
    final height = !visible
        ? 0.0
        : collapsed
        ? _height
        : CompactPlaybackBar.heightFor(context);
    final nestedMedia = atRoot || height == 0
        ? media
        : media.copyWith(
            padding: media.padding.copyWith(
              bottom: media.padding.bottom + height,
            ),
          );
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final glass = widget.rootLiquidGlass;
        final viewport = glass == null
            ? null
            : AdaptiveViewport.resolve(size, media);
        final dock = viewport == null
            ? Rect.fromLTRB(
                0,
                0,
                size.width,
                size.height - media.viewPadding.bottom,
              )
            : viewport.detail ?? viewport.single;
        final navHeight = !atRoot
            ? 0.0
            : glass == null
            ? widget.rootNavigationHeight
            : viewport!.rail != null
            ? 0.0
            : MainBottomNavigationBar.contentHeightFor(
                context,
                liquidGlass: glass,
                availableWidth: viewport.region.width,
              );
        return Stack(
          children: [
            Positioned.fill(
              child: _RootBarClearance(
                height: atRoot ? height : 0,
                child: MediaQuery(data: nestedMedia, child: widget.child),
              ),
            ),
            Positioned.fill(
              child: Overlay.wrap(
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: dock.left,
                      right: size.width - dock.right,
                      top: dock.top,
                      bottom: size.height - dock.bottom + navHeight,
                    ),
                    child: CompactPlaybackBar(
                      visible: visible,
                      collapsed: collapsed,
                      onClearanceChanged: _setHeight,
                      title: widget.title,
                      playing: widget.playing,
                      onOpen: widget.onOpen,
                      onToggle: widget.onToggle,
                      onNext: widget.onNext,
                      onCollapse: MiniPlayerController.toggleCollapsed,
                      progressIndicator: widget.progressIndicator,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _RootBarClearance extends InheritedWidget {
  const _RootBarClearance({required this.height, required super.child});
  final double height;

  @override
  bool updateShouldNotify(_RootBarClearance oldWidget) =>
      height != oldWidget.height;
}
