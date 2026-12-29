import 'package:flutter/widgets.dart';

/// 窗口宽度断点（UI 规范 §3.1，KikoFlu `responsive_grid_helper.dart` 移植）。
enum WindowWidthClass {
  compact, // < 600dp（竖屏手机）
  medium, // 600–839dp
  expanded, // 840–1199dp
  large, // ≥ 1200dp
}

class ResponsiveGridHelper {
  const ResponsiveGridHelper._({
    required this.widthClass,
    required this.largeGridColumns,
    required this.smallGridColumns,
  });

  final WindowWidthClass widthClass;

  /// 大网格（封面墙，中卡）：竖屏 2 / medium 3 / expanded+ 4 列。
  final int largeGridColumns;

  /// 小网格（紧凑卡）：竖屏 3 / 横屏 5 列。
  final int smallGridColumns;

  static const _compact = ResponsiveGridHelper._(
    widthClass: WindowWidthClass.compact,
    largeGridColumns: 2,
    smallGridColumns: 3,
  );

  static ResponsiveGridHelper fromWidth(double width) {
    if (width >= 1200) {
      return const ResponsiveGridHelper._(
        widthClass: WindowWidthClass.large,
        largeGridColumns: 4,
        smallGridColumns: 5,
      );
    }
    if (width >= 840) {
      return const ResponsiveGridHelper._(
        widthClass: WindowWidthClass.expanded,
        largeGridColumns: 4,
        smallGridColumns: 5,
      );
    }
    if (width >= 600) {
      return const ResponsiveGridHelper._(
        widthClass: WindowWidthClass.medium,
        largeGridColumns: 3,
        smallGridColumns: 5,
      );
    }
    return _compact;
  }

  /// A home list can resize into the 320dp split pane without remounting.
  /// Keep its column assignments stable rather than reflowing a scrolled wall.
  static ResponsiveGridHelper forBrowsePane(
    double width, {
    required bool home,
  }) => home ? _compact : fromWidth(width);

  /// 仅用于占满窗口的调用方；嵌入面板使用 [fromWidth] 与约束宽度。
  static ResponsiveGridHelper of(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return fromWidth(width);
  }
}
