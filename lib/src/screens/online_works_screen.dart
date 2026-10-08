import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:provider/provider.dart';

import '../models/online_models.dart';
import '../providers/library_provider.dart';
import '../providers/mirror_provider.dart';
import '../providers/online_provider.dart';
import '../utils/cover_loading.dart';
import '../utils/paged_request_gate.dart';
import '../utils/paging.dart';
import '../utils/ui_tokens.dart';
import '../widgets/responsive_sheet.dart';
import 'online_work_detail_screen.dart';

/// 在线封面墙（M12，布局复用中卡网格规格，UI 规范 §5.8）。
///
/// - 排序 chips：发行日 / 评分 / 销量 / 价格（PRD §5.12）；
/// - 滚动分页加载；游客可浏览；
/// - 已下载作品角标 → 点击进入本地详情（M4 版）；未下载 → 在线详情；
/// - 断网/失败错误态不崩溃（验收 #15）。
class OnlineWorksScreen extends StatefulWidget {
  const OnlineWorksScreen(
      {super.key, this.circleId, this.circleTitle, this.likedOnly = false});

  /// 社团模式：传入则列出该社团全部作品（点社团名进入，用户需求 2026-09-02）。
  final int? circleId;
  final String? circleTitle;

  /// 只显示本机 ♥ 喜欢（作品页过滤，2026-09-03）。
  final bool likedOnly;

  @override
  State<OnlineWorksScreen> createState() => _OnlineWorksScreenState();
}

enum _OnlineViewMode { large, small, list }

class _OnlineWorksScreenState extends State<OnlineWorksScreen> {
  final ScrollController _scrollController = ScrollController();
  _OnlineViewMode _viewMode = _OnlineViewMode.large;

  /// 滚动监听节流（32ms 一片）：120Hz 设备每帧回调一次，
  /// 旧实现每次都跑一遍"是否到底"判断。
  final ScrollThrottler _throttler = ScrollThrottler();

  /// 社团模式的在途请求闸门：快速切排序时旧页结果不得写进列表。
  final PagedRequestGate _circleGate = PagedRequestGate();

  // ---- 社团模式（点社团名进入；独立于全局 OnlineProvider）----
  final List<OnlineWork> _circleWorks = [];
  int _circlePage = 0;
  bool _circleLoading = false;
  bool _circleHasMore = true;
  String? _circleError;
  String _circleOrder = 'release';

  bool get _isCircleMode => widget.circleId != null;

  // order 实测可用值（2026-09-02）：release / rate_average_2dp / dl_count /
  // price / review_count。'rating' 为无效值会返回空列表——已修正。
  static const _orders = [
    ('release', '发行日'),
    ('rate_average_2dp', '评分'),
    ('dl_count', '销量'),
    ('review_count', '评价量'),
    ('price', '价格'),
  ];

  @override
  void initState() {
    super.initState();
    _throttler.bind(_onScroll);
    _scrollController.addListener(_scrollListener);
    if (_isCircleMode) {
      unawaited(_loadCircleMore());
    } else {
      final online = context.read<OnlineProvider>();
      if (online.works.isEmpty && !online.loading) {
        unawaited(online.goToPage(1));
      }
    }
  }

  void _scrollListener() => _throttler.call();

  /// 预取本页之后的封面（滚动到新条目时不再现取现解码）。
  void _prefetchCovers(List<OnlineWork> works) {
    if (!mounted || works.isEmpty) return;
    final mirror = context.read<MirrorProvider>();
    final columns = _viewMode == _OnlineViewMode.small ? 3 : 2;
    CoverPrefetcher.instance.enqueue(
      context,
      works.map((w) => mirror.api.coverUrl(w.id)),
      coverCacheWidthForColumns(context, columns: columns),
    );
  }

  Future<void> _loadCircleMore() async {
    if (_circleLoading || !_circleHasMore || !_isCircleMode) return;
    final token = _circleGate.begin();
    setState(() => _circleLoading = true);
    try {
      final mirror = context.read<MirrorProvider>();
      final works = await mirror.api.getCircleWorksPage(
          widget.circleId!, _circlePage + 1,
          order: _circleOrder);
      if (!mounted || !_circleGate.isCurrent(token)) {
        debugPrint('[Online] 社团页已过期，丢弃第 ${_circlePage + 1} 页');
        return;
      }
      _circleWorks.addAll(mergePagedItems(
          _circleWorks, works, idOf: (w) => w.id));
      _circleHasMore = works.length >= 20;
      _circlePage++;
      _circleError = null;
      _prefetchCovers(works);
    } catch (e) {
      if (!mounted || !_circleGate.isCurrent(token)) return;
      _circleError = '$e';
    } finally {
      if (mounted && _circleGate.isCurrent(token)) {
        setState(() => _circleLoading = false);
      }
    }
  }

  Future<void> _refreshCircle() async {
    _circleGate.invalidate(); // 作废在途旧页
    _circlePage = 0;
    _circleHasMore = true;
    _circleLoading = false;
    _circleWorks.clear();
    await _loadCircleMore();
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_scrollListener)
      ..dispose();
    _throttler.dispose();
    super.dispose();
  }

  void _onScroll() {
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 400 ||
        pos.pixels >= pos.maxScrollExtent * 0.85) {
      // 只社团模式保留自动追加：它是"一个社团的作品集"，规模有限，
      // 无限滚到底更顺手。全局列表按 2026-10-07 决定改成分页
      // （T-D01），两套并存时下拉一次会吃两页。
      if (_isCircleMode) unawaited(_loadCircleMore());
    }
  }

  @override
  Widget build(BuildContext context) {
    final online = context.watch<OnlineProvider>();
    final mirror = context.watch<MirrorProvider>();
    final scheme = Theme.of(context).colorScheme;
    if (!_isCircleMode) {
      // 首次进入加载书签状态（游客静默失败）。
      if (!online.favoritesLoaded) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          online.loadFavorites();
        });
      }
    }

    if (_isCircleMode) {
      // 社团模式：标题 + 排序 + 列表（无分类 chips）。
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(UiSpacing.medium,
                UiSpacing.xSmall, UiSpacing.medium, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.circleTitle ?? '社团作品',
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w500),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                PopupMenuButton<String>(
                  initialValue: _circleOrder,
                  onSelected: (value) {
                    setState(() => _circleOrder = value);
                    _circlePage = 0;
                    _circleHasMore = true;
                    _circleWorks.clear();
                    unawaited(_loadCircleMore());
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'release', child: Text('发行日')),
                    PopupMenuItem(
                        value: 'rate_average_2dp', child: Text('评分')),
                    PopupMenuItem(value: 'dl_count', child: Text('销量')),
                    PopupMenuItem(value: 'review_count', child: Text('评价量')),
                    PopupMenuItem(value: 'price', child: Text('价格')),
                  ],
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [Icon(Icons.sort), Text('排序')],
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: _buildBody(context, online)),
        ],
      );
    }

    return Column(
      children: [
        _offlineBanner(context, online),
        // 分类 chips（用户清单 #2：全部/全年龄/R18/带字幕）。
        // 列表模式（T-D02）：全部 / 热门 / 推荐。
        // 推荐在游客态置灰而不是隐藏：隐藏会让人以为功能不存在，
        // 置灰 + 说明才告诉他"登录就有"。
        Padding(
          padding: const EdgeInsets.fromLTRB(
              UiSpacing.medium, UiSpacing.xSmall, UiSpacing.medium, 0),
          child: Row(
            children: [
              for (final mode in OnlineListMode.values)
                Padding(
                  padding: const EdgeInsets.only(right: UiSpacing.small),
                  child: _ModeChip(mode: mode, online: online),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
              UiSpacing.medium, UiSpacing.xSmall, UiSpacing.medium, 0),
          child: SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final (value, label) in const [
                  (0, '全部'),
                  (1, '全年龄'),
                  (2, 'R18'),
                  (3, '带字幕'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: UiSpacing.small),
                    child: FilterChip(
                      label: Text(label),
                      selected: online.category == value,
                      // 热门模式下服务端忽略这些筛选参数，禁用而不是让
                      // 用户改了看到同一批结果。
                      onSelected: online.modeSupportsFilters
                          ? (_) => unawaited(online.setCategory(value))
                          : null,
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ],
            ),
          ),
        ),
        // 工具行：视图切换（大网格/小网格/列表，对齐 KikoFlu 卡片模式）+ 排序 chips。
        Padding(
          padding: const EdgeInsets.fromLTRB(
              UiSpacing.medium, UiSpacing.xSmall, UiSpacing.medium, 0),
          child: SizedBox(
            height: UiControlSize.standard,
            child: Row(
              children: [
                _ViewModeIcon(
                  icon: Icons.grid_view,
                  selected: _viewMode == _OnlineViewMode.large,
                  tooltip: '大网格',
                  onTap: () =>
                      setState(() => _viewMode = _OnlineViewMode.large),
                ),
                _ViewModeIcon(
                  icon: Icons.grid_view_outlined,
                  selected: _viewMode == _OnlineViewMode.small,
                  tooltip: '小网格',
                  onTap: () =>
                      setState(() => _viewMode = _OnlineViewMode.small),
                ),
                _ViewModeIcon(
                  icon: Icons.view_list_outlined,
                  selected: _viewMode == _OnlineViewMode.list,
                  tooltip: '列表',
                  onTap: () =>
                      setState(() => _viewMode = _OnlineViewMode.list),
                ),
                const VerticalDivider(width: 1, indent: 12, endIndent: 12),
                Expanded(
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final (value, label) in _orders)
                        Padding(
                          padding: const EdgeInsets.only(right: UiSpacing.small),
                          child: FilterChip(
                            label: Text(label),
                            selected: online.order == value,
                            // 热门模式忽略 order（实测），一并禁用。
                            onSelected: online.modeSupportsFilters
                                ? (_) => unawaited(online.setOrder(value))
                                : null,
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: UiSpacing.medium),
          child: Row(
            children: [
              Icon(Icons.dns_outlined,
                  size: UiIconSize.small, color: scheme.onSurfaceVariant),
              const SizedBox(width: UiSpacing.xSmall),
              Expanded(
                child: Text(
                  '当前镜像：${mirror.activeHost}'
                  '${mirror.activeMirror?.latencyMs != null ? '（${mirror.activeMirror!.latencyMs}ms）' : ''}'
                  '${mirror.currentUser != null ? ' · 已登录 ${mirror.currentUser!.name}' : ' · 游客浏览'}',
                  style: UiTextStyles.supporting
                      .copyWith(color: scheme.onSurfaceVariant),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        Expanded(child: _buildBody(context, online)),
      ],
    );
  }

  /// 离线/请求失败横幅（T-D05）。
  ///
  /// 判据用"有错误**且**列表非空"：列表为空时的错误页已经 full-screen 说了
  /// 同一件事，再来一条横幅就是重复噪音。
  Widget _offlineBanner(BuildContext context, OnlineProvider online) {
    final failed = online.error != null && online.works.isNotEmpty;
    return OfflineBanner(
      offline: failed,
      message: '网络请求失败，显示的是上次加载的内容',
      onRetry: failed ? () => unawaited(online.refresh()) : null,
    );
  }

  Widget _buildBody(BuildContext context, OnlineProvider online) {
    final scheme = Theme.of(context).colorScheme;

    // 社团模式：独立数据源渲染。
    if (_isCircleMode) {
      if (_circleError != null && _circleWorks.isEmpty) {
        return Center(child: Text('加载失败：$_circleError'));
      }
      if (_circleWorks.isEmpty && _circleLoading) {
        return const Center(child: CircularProgressIndicator());
      }
      return RefreshIndicator(
        onRefresh: _refreshCircle,
        child: MasonryGridView.count(
          controller: _scrollController,
          padding: const EdgeInsets.all(UiSpacing.small),
          crossAxisCount: 2,
          mainAxisSpacing: UiSpacing.small,
          crossAxisSpacing: UiSpacing.small,
          cacheExtent: kListCacheExtent,
          physics: kAlwaysScrollablePhysics,
          itemCount: _circleWorks.length + (_circleHasMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= _circleWorks.length) {
              return _LoadMoreFooter(
                loading: _circleLoading,
                hasMore: _circleHasMore,
                onLoad: () => _loadCircleMore(),
              );
            }
            // 每 6 格预取其后若干张封面（队列去重，重复入队是空操作）。
            if (index % 6 == 0) {
              _prefetchCovers(_circleWorks
                  .skip(index)
                  .take(7)
                  .toList(growable: false));
            }
            return _OnlineWorkCard(
                work: _circleWorks[index], mode: CardMode.medium);
          },
        ),
      );
    }

    // ♥ 喜欢过滤（作品页过滤；仅对全局在线流，社团模式不受影响）。
    final likedOnly = widget.likedOnly;
    final library = context.watch<LibraryProvider>();
    final likedIds = library.likedRjCodes
        .map((rj) => rj.replaceFirst(RegExp(r'^(RJ|BJ|VJ)', caseSensitive: false), ''))
        .map(int.tryParse)
        .whereType<int>()
        .toSet();
    final List<OnlineWork> works = likedOnly
        ? online.works
            .where((w) => likedIds.contains(w.id.toString()))
            .toList()
        : online.works;

    if (likedOnly && works.isEmpty && !online.loading) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(UiSpacing.xLarge),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.favorite_border,
                  size: 48,
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(height: UiSpacing.medium),
              Text('没有 ♥ 喜欢的在线作品',
                  style: TextStyle(
                      color:
                          Theme.of(context).colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
      );
    }

    // 错误态（断网/镜像不可达）：保留页面结构不崩溃（验收 #15）。
    if (online.error != null && online.works.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(UiSpacing.xLarge),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.cloud_off, size: 64, color: scheme.onSurfaceVariant),
              const SizedBox(height: UiSpacing.medium),
              Text(
                '在线服务暂不可用',
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: UiSpacing.xSmall),
              Text(
                online.error!,
                style: UiTextStyles.supporting
                    .copyWith(color: scheme.onSurfaceVariant),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: UiSpacing.large),
              FilledButton.icon(
                onPressed: () => online.refresh(),
                icon: const Icon(Icons.refresh),
                label: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }

    if (online.works.isEmpty && online.loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_viewMode == _OnlineViewMode.list) {
      return RefreshIndicator(
        onRefresh: () => online.refresh(),
        child: ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(vertical: UiSpacing.small),
          itemCount: works.length + (!likedOnly && online.totalPages > 1 ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= works.length) {
              return _PagerFooter(online: online);
            }
            return _OnlineWorkCard(work: works[index], mode: CardMode.list);
          },
        ),
      );
    }

    final small = _viewMode == _OnlineViewMode.small;
    return RefreshIndicator(
      onRefresh: () => online.refresh(),
      child: MasonryGridView.count(
        controller: _scrollController,
        padding: const EdgeInsets.all(UiSpacing.small),
        crossAxisCount: small ? 3 : 2,
        mainAxisSpacing: UiSpacing.small,
        crossAxisSpacing: UiSpacing.small,
        cacheExtent: kListCacheExtent,
        physics: kAlwaysScrollablePhysics,
        itemCount: works.length + (!likedOnly && online.totalPages > 1 ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= works.length) {
            return _PagerFooter(online: online);
          }
          if (index % 6 == 0) {
            _prefetchCovers(works
                .skip(index)
                .take(7)
                .toList(growable: false));
          }
          return _OnlineWorkCard(
              work: works[index],
              mode: small ? CardMode.compact : CardMode.medium);
        },
      ),
    );
  }
}

/// 在线作品卡片三变体（对齐本地墙 / KikoFlu 卡片模式）。
enum CardMode { compact, medium, list }

class _OnlineWorkCard extends StatelessWidget {
  const _OnlineWorkCard({required this.work, this.mode = CardMode.medium});

  final OnlineWork work;
  final CardMode mode;

  @override
  Widget build(BuildContext context) {
    return switch (mode) {
      CardMode.compact => _CompactCard(work: work),
      CardMode.list => _ListCard(work: work),
      CardMode.medium => _MediumCard(work: work),
    };
  }
}

mixin _OnlineCardBase {
  Widget coverStack(BuildContext context, OnlineWork work,
      {double? aspectRatio, double? width, double? height}) {
    final online = context.watch<OnlineProvider>();
    final mirror = context.read<MirrorProvider>();
    final library = context.watch<LibraryProvider>();
    final scheme = Theme.of(context).colorScheme;
    final downloaded = online.downloadedRjCodes.contains(work.rjCode);
    final liked = library.isLiked(work.rjCode);

    Widget cover = _cover(context, mirror, work);

    // 定尺寸容器在外（masonry 需要子项有固有尺寸），Stack 在内 expand 填满。
    // 修复白屏：裸 Stack 在无界高度约束下抛布局异常。
    final stack = Stack(
      fit: StackFit.expand,
      children: [
        cover,
        Positioned(
          left: UiSpacing.xSmall,
          bottom: UiSpacing.xSmall,
          child: _badge(work.rjCode),
        ),
        if (work.nsfw)
          Positioned(
            right: UiSpacing.xSmall,
            bottom: UiSpacing.xSmall,
            child: _badge('R18', color: scheme.error),
          ),
        // ♥ 本机喜欢快捷（在线流也可标记/筛选，2026-09-04）。
        Positioned(
          left: UiSpacing.xSmall,
          top: UiSpacing.xSmall,
          child: GestureDetector(
            onTap: () =>
                library.toggleLike(work.rjCode, work.title),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.black38,
                shape: BoxShape.circle,
              ),
              child: Icon(
                liked ? Icons.favorite : Icons.favorite_border,
                size: 15,
                color: liked ? Colors.pinkAccent : Colors.white,
              ),
            ),
          ),
        ),
        if (downloaded)
          Positioned(
            right: UiSpacing.xSmall,
            top: UiSpacing.xSmall,
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(UiRadii.tag),
              ),
              child: const Text('已下载',
                  style: TextStyle(
                      color: Colors.white, fontSize: 10, height: 1.2)),
            ),
          ),
      ],
    );

    if (aspectRatio != null) {
      return AspectRatio(aspectRatio: aspectRatio, child: stack);
    }
    return SizedBox(
      width: width ?? 80,
      height: height ?? 80,
      child: stack,
    );
  }

  Widget _cover(BuildContext context, MirrorProvider mirror, OnlineWork work) {
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(UiRadii.control),
      child: CachedNetworkImage(
        imageUrl: mirror.api.coverUrl(work.id),
        fit: BoxFit.cover,
        placeholder: (context, url) =>
            Container(color: scheme.surfaceContainerHighest),
        errorWidget: (context, url, error) => Container(
          color: scheme.surfaceContainerHighest,
          child: Icon(Icons.album, color: scheme.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _badge(String text, {Color? color}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: (color ?? Colors.black).withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(UiRadii.tag),
      ),
      child: Text(text,
          style: const TextStyle(
              color: Colors.white,
              fontSize: 10,
              height: 1.2,
              fontWeight: FontWeight.w500)),
    );
  }

  String dateLabel(OnlineWork work) {
    final r = work.release;
    if (r == null) return '';
    return '${r.year}-${r.month.toString().padLeft(2, '0')}-${r.day.toString().padLeft(2, '0')}';
  }

  void openDetail(BuildContext context, OnlineWork work) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => OnlineWorkDetailScreen(work: work),
      ),
    );
  }
}

/// 中卡（大网格）：封面 1.3 + 标题/社团/评分行。
class _MediumCard extends StatelessWidget with _OnlineCardBase {
  _MediumCard({required this.work});

  final OnlineWork work;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () => openDetail(context, work),
      borderRadius: BorderRadius.circular(UiRadii.control),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 封面 4:3（实测 asmr.one 封面 560×420，零裁切）。
            coverStack(context, work, aspectRatio: 4 / 3),
            const SizedBox(height: UiSpacing.xSmall),
            Text(work.title,
                style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    height: 1.35)),
            if (work.circleName != null) ...[
              const SizedBox(height: 2),
              Text(work.circleName!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13,
                      height: 1.3,
                      color: scheme.onSurfaceVariant)),
            ],
            const SizedBox(height: 3),
            Text(
              [
                if (work.averageRating != null)
                  '★${work.averageRating!.toStringAsFixed(1)}',
                if (work.dlCount != null) '${work.dlCount}',
                dateLabel(work),
              ].where((s) => s.isNotEmpty).join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 13, height: 1.3, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// 紧凑卡（小网格）：正方形封面 + 单行标题。
class _CompactCard extends StatelessWidget with _OnlineCardBase {
  _CompactCard({required this.work});

  final OnlineWork work;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => openDetail(context, work),
      borderRadius: BorderRadius.circular(UiRadii.control),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            coverStack(context, work, aspectRatio: 4 / 3),
            const SizedBox(height: UiSpacing.xSmall),
            // 实机反馈 2026-09-02：三列窄卡单行截断 → 两行自适应。
            Text(work.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    height: 1.25)),
          ],
        ),
      ),
    );
  }
}

/// 全卡（列表行）：80×80 封面 + 两行信息。
class _ListCard extends StatelessWidget with _OnlineCardBase {
  _ListCard({required this.work});

  final OnlineWork work;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () => openDetail(context, work),
      borderRadius: BorderRadius.circular(UiRadii.list),
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: UiSpacing.medium, vertical: UiSpacing.small),
        child: Row(
          children: [
            SizedBox(
              width: 80,
              height: 80,
              child: coverStack(context, work, width: 80, height: 80),
            ),
            const SizedBox(width: UiSpacing.medium),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(work.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 3),
                  Text(
                    [
                      if (work.circleName != null) work.circleName!,
                      work.rjCode,
                      if (work.averageRating != null)
                        '★${work.averageRating!.toStringAsFixed(1)}',
                      if (work.dlCount != null) '${work.dlCount} 销量',
                      dateLabel(work),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        height: 1.3,
                        color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

/// 工具栏视图切换按钮。
class _ViewModeIcon extends StatelessWidget {
  const _ViewModeIcon({
    required this.icon,
    required this.selected,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final bool selected;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      icon: Icon(icon),
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      color: selected ? scheme.primary : scheme.onSurfaceVariant,
      onPressed: onTap,
    );
  }
}

/// 列表底部加载态（兜底按钮 + 自动触发说明，2026-09-03：
/// 防止滚动监听失效导致下拉不继续加载）。
/// 列表模式 chip（T-D02）：全部 / 热门 / 推荐。
///
/// 不可用的模式置灰，点它给一句解释（"登录后可见"），不做成"点了没反应"
/// —— 那是最难判断是 bug 还是设计的交互。
class _ModeChip extends StatelessWidget {
  const _ModeChip({required this.mode, required this.online});

  final OnlineListMode mode;
  final OnlineProvider online;

  @override
  Widget build(BuildContext context) {
    final available = mode.availableFor(context.watch<MirrorProvider>().hasAnyLogin);
    return FilterChip(
      // 不可用时走弱化配色：FilterChip 没有 disabled 态（onSelected 仍要给，
      // 否则点了连解释都没有），所以用 label 颜色 + 不显示勾选表达"现在不能用"。
      label: Text(mode.label,
          style: TextStyle(
            fontSize: 12,
            color: available ? null : Theme.of(context).disabledColor,
          )),
      showCheckmark: available && online.mode == mode,
      selected: online.mode == mode,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onSelected: (_) {
        if (!available) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(const SnackBar(
                content: Text('「推荐」需要登录后才有效果，请先在设置里登录'),
                duration: Duration(seconds: 3)));
          return;
        }
        unawaited(online.setMode(mode));
      },
    );
  }
}

/// 分页条（T-E06 页码跳转 + T-E07 每页条数）。
///
/// 只在 totalPages > 1 时才被挂进列表（itemCount 那侧已判过），
/// 所以这里不再处理"只有一页"的空条。
class _PagerFooter extends StatelessWidget {
  const _PagerFooter({required this.online});

  final OnlineProvider online;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final current = online.currentPage;
    final total = online.totalPages;
    return Padding(
      padding: const EdgeInsets.symmetric(
          horizontal: UiSpacing.small, vertical: UiSpacing.medium),
      child: Column(
        children: [
          Wrap(
            spacing: UiSpacing.xSmall,
            runSpacing: UiSpacing.xSmall,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IconButton(
                iconSize: UiIconSize.standard,
                icon: const Icon(Icons.chevron_left),
                onPressed: online.loading || !canGoPrevious(current, total)
                    ? null
                    : () => unawaited(online.goToPage(current - 1)),
              ),
              for (final page in pageWindow(current: current, total: total))
                if (page == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Text('…',
                        style: TextStyle(color: scheme.onSurfaceVariant)),
                  )
                else
                  // 当前页用 ChoiceChip 的选中态：省一套自绘样式，
                  // 且它与本页排序 chips 同一观感（列表里已有 ChoiceChip）。
                  ChoiceChip(
                    label: Text('$page'),
                    selected: page == current,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: page == current || online.loading
                        ? null
                        : (_) => unawaited(online.goToPage(page)),
                  ),
              IconButton(
                iconSize: UiIconSize.standard,
                icon: const Icon(Icons.chevron_right),
                onPressed: online.loading || !canGoNext(current, total)
                    ? null
                    : () => unawaited(online.goToPage(current + 1)),
              ),
            ],
          ),
          const SizedBox(height: UiSpacing.xSmall),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text('每页', style: UiTextStyles.supporting),
              for (final size in OnlineProvider.pageSizes)
                Padding(
                  padding: const EdgeInsets.only(left: UiSpacing.xSmall),
                  child: ActionChip(
                    label: Text('$size', style: const TextStyle(fontSize: 12)),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    backgroundColor: size == online.pageSize
                        ? scheme.secondaryContainer
                        : null,
                    onPressed: () => unawaited(online.setPageSize(size)),
                  ),
                ),
              const SizedBox(width: UiSpacing.small),
              Text('$current / $total 页', style: UiTextStyles.supporting),
            ],
          ),
          // 加载中不再吞掉整条：分页时用户可能正要点页，按钮必须可见可点。
          if (online.loading)
            Padding(
              padding: const EdgeInsets.only(top: UiSpacing.small),
              child: SizedBox(
                height: 16,
                width: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: scheme.primary),
              ),
            ),
        ],
      ),
    );
  }
}

class _LoadMoreFooter extends StatelessWidget {
  const _LoadMoreFooter({
    required this.loading,
    required this.hasMore,
    required this.onLoad,
  });

  final bool loading;
  final bool hasMore;
  final VoidCallback onLoad;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (loading) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(
            child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    if (!hasMore) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Text('已加载全部',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Center(
        child: OutlinedButton.icon(
          onPressed: onLoad,
          icon: const Icon(Icons.expand_more, size: 18),
          label: const Text('加载更多'),
          style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact),
        ),
      ),
    );
  }
}
