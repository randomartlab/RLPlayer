/// 迷你条显隐控制器（2026-09-02 重新设计）。
///
/// 全局迷你条由 MaterialApp.builder 的 overlay 渲染（覆盖所有路由）。
/// 为防止遮住「底部主操作按钮」类页面（如扫描根目录选择器的
/// 「设为扫描根目录」），页面在拥有底部关键操作时通过
/// [MiniPlayerController.hold] 暂时隐藏迷你条（引用计数，dispose 释放）。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

/// 全局迷你条控制器。
///
/// 规则：
/// - 所有页面只由全局 overlay 渲染迷你条；
/// - 全屏播放页：从入栈到退场结束持续隐藏；
/// - 带底部主按钮的页面（FolderPicker 等）：调用 [hold] / [release]。
class MiniPlayerController {
  MiniPlayerController._();

  static const playerRouteName = 'AudioPlayer';
  static final _players = <NavigatorState, TransitionRoute<void>>{};
  static final _playerRoutesChanged = ValueNotifier<int>(0);
  static Listenable get playerRoutesChanged => _playerRoutesChanged;

  static bool hasPlayerRoute(NavigatorState? navigator) =>
      _players.containsKey(navigator);

  static void trackPlayerRoute(
    NavigatorState navigator,
    TransitionRoute<void> route,
  ) {
    _players[navigator] = route;
    _playerRoutesChanged.value++;
    unawaited(route.completed.then((_) => forgetPlayerRoute(navigator, route)));
  }

  static void forgetPlayerRoute(
    NavigatorState navigator,
    TransitionRoute<void> route,
  ) {
    if (!identical(_players[navigator], route)) return;
    _players.remove(navigator);
    _playerRoutesChanged.value++;
  }

  /// 隐藏计数（>0 时全局迷你条隐藏）。引用计数便于嵌套页面。
  static final ValueNotifier<int> holdCount = ValueNotifier<int>(0);
  static final ValueNotifier<bool> collapsed = ValueNotifier<bool>(false);
  static void toggleCollapsed() => collapsed.value = !collapsed.value;

  /// 进入隐藏区（如页面 initState）。
  static void hold() {
    holdCount.value++;
  }

  /// 离开隐藏区（如页面 dispose）。
  static void release() {
    if (holdCount.value > 0) holdCount.value--;
  }
}

/// Keep visibility tied to the real top route, not the number of pushes.
class MiniPlayerRouteObserver extends NavigatorObserver {
  final topRoute = ValueNotifier<Route<dynamic>?>(null);

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    this.topRoute.value = topRoute;
  }
}
