import 'dart:collection';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/widgets.dart';

/// 图片与滚动的性能参数（移植 kikoflu `work_cover_prefetch.dart` +
/// `scroll_optimization.dart` 的思路，按 Android 手机端裁剪）。
///
/// 为什么必须：此前封面墙每处都写死 `cacheWidth: 640`，另有 9 处网络封面
/// 完全没设解码尺寸 —— 一张 800~1200px 的原图整张解码进内存，
/// 一屏 6 张就是数百 MB 解码峰值，低端机滚动时 OOM 或直接掉帧。

/// 列表预构建距离（px）。
///
/// 刻意接近 Flutter 默认 250 而不是放大它：图片解码 + 卡片布局才是瓶颈，
/// cacheExtent 给大了会让主线程在滚动时提前做太多活（kikoflu 同款注释）。
const double kListCacheExtent = 360;

/// 与 RefreshIndicator 共存的安全 physics。
const ScrollPhysics kAlwaysScrollablePhysics = AlwaysScrollableScrollPhysics();

/// 按显示宽度（逻辑像素）算解码像素宽：宽 × devicePixelRatio，并夹到合理区间。
int coverCacheWidthFor(BuildContext context, double logicalWidth) {
  final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
  return (logicalWidth * dpr).round().clamp(120, 1024);
}

/// 按"网格列数"算单张封面的显示宽度（封面墙常用）。
int coverCacheWidthForColumns(
  BuildContext context, {
  required int columns,
  double spacing = 8,
  double horizontalPadding = 16,
  double? availableWidth,
}) {
  final screenWidth =
      availableWidth ?? MediaQuery.maybeSizeOf(context)?.width ?? 400;
  final cellWidth =
      (screenWidth - horizontalPadding - spacing * (columns - 1)) / columns;
  return coverCacheWidthFor(context, cellWidth.clamp(60, 480));
}

/// 封面预取队列。
///
/// 上限 + 去重 + 单 drain 循环：一次性 precache 整页会抢带宽并把
/// 首屏真正可见的图挤到后面；无上限则滚动快时队列堆积。
class CoverPrefetcher {
  CoverPrefetcher._();

  static final CoverPrefetcher instance = CoverPrefetcher._();

  static const int _maxInFlight = 12;

  final Queue<_PrefetchJob> _queue = Queue<_PrefetchJob>();
  final Set<String> _scheduled = {};
  bool _draining = false;

  /// 入队一批网络封面（同 URL 只排一次）。
  void enqueue(BuildContext context, Iterable<String> urls, int cacheWidth) {
    if (urls.isEmpty) return;
    for (final url in urls) {
      if (url.isEmpty || !_scheduled.add(url)) continue;
      _queue.add(_PrefetchJob(url, cacheWidth, context));
      if (_queue.length > _maxInFlight * 3) {
        // 队列过长：丢掉最老的（用户已经滚过去了）。
        final dropped = _queue.removeFirst();
        _scheduled.remove(dropped.url);
      }
    }
    _drain();
  }

  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (_queue.isNotEmpty) {
        final job = _queue.removeFirst();
        _scheduled.remove(job.url);
        if (!job.context.mounted) continue;
        try {
          await precacheImage(
            ResizeImage(CachedNetworkImageProvider(job.url), width: job.width),
            job.context,
          );
        } catch (_) {
          // 预取失败静默：卡片自己会走 placeholder/errorBuilder。
        }
      }
    } finally {
      _draining = false;
    }
  }

  void clear() {
    _queue.clear();
    _scheduled.clear();
  }
}

class _PrefetchJob {
  _PrefetchJob(this.url, this.width, this.context);

  final String url;
  final int width;
  final BuildContext context;
}

/// 滚动监听节流器。
///
/// 120Hz 设备上每帧（~8ms）都会回调一次监听器；旧实现每次都跑
/// "是否该加载更多"判断 + 可能的 setState。这里按时间片合并。
class ScrollThrottler {
  ScrollThrottler({this.interval = const Duration(milliseconds: 32)});

  final Duration interval;
  DateTime _lastFire = DateTime.fromMillisecondsSinceEpoch(0);
  bool _scheduledTrailing = false;
  VoidCallback? _action;

  void bind(VoidCallback action) => _action = action;

  void call() {
    final action = _action;
    if (action == null) return;
    final now = DateTime.now();
    if (now.difference(_lastFire) >= interval) {
      _lastFire = now;
      action();
      return;
    }
    // 尾触发：保证最后一次（贴到底的那一刻）不会被节流吞掉。
    if (!_scheduledTrailing) {
      _scheduledTrailing = true;
      Future.delayed(interval, () {
        _scheduledTrailing = false;
        if (_action != null) {
          _lastFire = DateTime.now();
          _action!();
        }
      });
    }
  }

  void dispose() {
    _action = null;
  }
}
