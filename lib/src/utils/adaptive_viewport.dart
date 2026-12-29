import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'ui_tokens.dart';

/// Root-window geometry shared by the navigation shell and playback dock.
/// Rectangles are in the root LayoutBuilder's logical coordinates.
class AdaptiveViewport {
  const AdaptiveViewport._({
    required this.region,
    required this.rail,
    required this.single,
    required this.list,
    required this.detail,
  });

  static const railBreakpoint = 600.0;
  static const splitBreakpoint = 840.0;
  static const railWidth = 72.0;
  static const _divider = 1.0;
  static const _railExtent = railWidth + _divider;
  static const _listMin = 320.0;
  static const _detailMin = 400.0;
  static const _gap = UiSpacing.xLarge;
  static const maxBodyWidth = 1040.0;

  static bool usesRail(double width) => width >= railBreakpoint;

  final Rect region;
  final Rect? rail;
  final Rect single;
  final Rect list;
  final Rect? detail;

  Rect get browseBounds =>
      detail == null ? single : list.expandToInclude(detail!);

  /// Project an occlusion through the local safe bounds along its narrow axis.
  /// This also splits on a zero-width folding line, without using global size
  /// as a substitute for the width the shell has actually been given.
  static AdaptiveViewport resolve(Size size, MediaQueryData media) {
    final safe = media.viewPadding;
    final bounds = Rect.fromLTRB(
      safe.left,
      safe.top,
      math.max(safe.left, size.width - safe.right),
      math.max(safe.top, size.height - safe.bottom),
    );
    var regions = [bounds];
    for (final feature in media.displayFeatures) {
      final cut = feature.bounds;
      final vertical = cut.height >= cut.width;
      regions = [
        for (final region in regions)
          if (vertical &&
              cut.top < region.bottom &&
              cut.bottom > region.top &&
              cut.right > region.left &&
              cut.left < region.right) ...[
            if (cut.left > region.left)
              Rect.fromLTRB(region.left, region.top, cut.left, region.bottom),
            if (cut.right < region.right)
              Rect.fromLTRB(cut.right, region.top, region.right, region.bottom),
          ] else if (!vertical &&
              cut.left < region.right &&
              cut.right > region.left &&
              cut.bottom > region.top &&
              cut.top < region.bottom) ...[
            if (cut.top > region.top)
              Rect.fromLTRB(region.left, region.top, region.right, cut.top),
            if (cut.bottom < region.bottom)
              Rect.fromLTRB(
                region.left,
                cut.bottom,
                region.right,
                region.bottom,
              ),
          ] else
            region,
      ];
    }
    final withRail = usesRail(size.width);
    Rect primary = regions.fold(
      bounds.topLeft & Size.zero,
      (best, region) => region.width * region.height > best.width * best.height
          ? region
          : best,
    );
    Rect? companion;
    if (size.width >= splitBreakpoint) {
      // A vertical hinge can be the divider if both unobstructed halves fit.
      for (final left in regions) {
        if (left.width < _railExtent + _listMin) continue;
        for (final right in regions) {
          final physicalGap = right.left - left.right;
          if (physicalGap < 0 ||
              left.top != right.top ||
              left.bottom != right.bottom) {
            continue;
          }
          final inset = math.max(0.0, (_gap - physicalGap) / 2);
          if (left.width - _railExtent - inset >= _listMin &&
              right.width - inset >= _detailMin &&
              math.max(_gap, physicalGap) + _listMin + _detailMin <=
                  maxBodyWidth &&
              (companion == null || left.height > primary.height)) {
            primary = left;
            companion = right;
          }
        }
      }
    }
    final rail = withRail
        ? Rect.fromLTWH(
            primary.left,
            primary.top,
            math.min(_railExtent, primary.width),
            primary.height,
          )
        : null;
    final body = Rect.fromLTRB(
      rail?.right ?? primary.left,
      primary.top,
      primary.right,
      primary.bottom,
    );
    final width = math.min(maxBodyWidth, body.width);
    final single = Rect.fromCenter(
      center: body.center,
      width: width,
      height: body.height,
    );
    Rect list = single;
    Rect? detail;
    if (companion != null) {
      final inset = math.max(0.0, (_gap - (companion.left - body.right)) / 2);
      final listRight = body.right - inset;
      list = Rect.fromLTRB(
        listRight - _listMin,
        body.top,
        listRight,
        body.bottom,
      );
      final detailLeft = companion.left + inset;
      detail = Rect.fromLTRB(
        detailLeft,
        body.top,
        math.min(companion.right, list.left + maxBodyWidth),
        body.bottom,
      );
    } else if (size.width >= splitBreakpoint &&
        width >= _listMin + _gap + _detailMin) {
      list = Rect.fromLTWH(single.left, single.top, _listMin, single.height);
      detail = Rect.fromLTRB(
        list.right + _gap,
        single.top,
        single.right,
        single.bottom,
      );
    }
    return AdaptiveViewport._(
      region: primary,
      rail: rail,
      single: single,
      list: list,
      detail: detail,
    );
  }
}

/// Only the two home browse tabs consume split-pane geometry.
class BrowseViewportScope extends InheritedWidget {
  const BrowseViewportScope({
    super.key,
    required this.viewport,
    required this.active,
    required super.child,
  });

  final AdaptiveViewport viewport;
  final bool active;

  static BrowseViewportScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BrowseViewportScope>();

  @override
  bool updateShouldNotify(BrowseViewportScope oldWidget) =>
      active != oldWidget.active ||
      viewport.browseBounds != oldWidget.viewport.browseBounds ||
      viewport.list != oldWidget.viewport.list ||
      viewport.detail != oldWidget.viewport.detail;
}
