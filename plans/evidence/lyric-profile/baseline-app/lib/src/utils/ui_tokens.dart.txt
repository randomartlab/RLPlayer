import 'package:flutter/material.dart';

/// 几何设计令牌（KikoFlu `ui_tokens.dart` 像素级移植，UI 规范 §1）。
///
/// 所有页面与组件必须引用令牌，禁止散落硬编码。
abstract final class UiSpacing {
  static const double unit = 4;
  static const double xSmall = unit;
  static const double small = 2 * unit;
  static const double medium = 3 * unit;
  static const double large = 4 * unit;
  static const double xLarge = 6 * unit;
}

abstract final class UiRadii {
  static const double tag = 8;
  static const double list = 12;
  static const double control = list;
  static const double cover = 16;
  static const double sheetTop = 28;
  static const double capsule = 20;
}

abstract final class UiControlSize {
  static const double compact = 40;
  static const double standard = 48;
  static const double settingsLeading = 52;
  static const double iconButton = 40;
}

abstract final class UiIconSize {
  static const double small = 16;
  static const double standard = 20;
  static const double large = 24;
}

/// 动效令牌（UI 规范 §6：主节奏 180ms 全局统一）。
abstract final class UiMotion {
  static const Duration fast = Duration(milliseconds: 120);
  static const Duration feedback = Duration(milliseconds: 160);
  static const Duration primary = Duration(milliseconds: 180);
  static const Duration exit = Duration(milliseconds: 140);
  static const Duration playerRoute = Duration(milliseconds: 260);

  static const Curve entryCurve = Cubic(0.23, 1, 0.32, 1);
  static const Curve reversalsCurve = Cubic(0.77, 0, 0.175, 1);

  /// 离场与入场共用同一快速减速曲线（002：去掉慢启动配置）。
  static const Curve exitCurve = entryCurve;

  static const Duration lyricScroll = Duration(milliseconds: 300);
  static const Curve lyricScrollCurve = Curves.easeOut;

  static const Duration lyricFade = Duration(milliseconds: 200);
}
