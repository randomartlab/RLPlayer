import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:provider/provider.dart';

import '../models/online_models.dart';
import '../providers/library_provider.dart';
import '../providers/mirror_provider.dart';
import '../providers/online_provider.dart';
import '../providers/subtitle_library_provider.dart';
import 'subtitle_works_screen.dart';
import '../utils/cover_loading.dart';
import '../utils/paged_request_gate.dart';
import '../utils/paging.dart';
import '../utils/ui_tokens.dart';
import '../utils/responsive_grid_helper.dart';
import '../widgets/subtitle_badges.dart';
import '../widgets/work_browse_bits.dart';
import '../widgets/artwork_image.dart';
import '../services/privacy_mode.dart';
import '../widgets/responsive_sheet.dart';
import 'online_work_detail_screen.dart';

/// 在线封面墙（M12，布局复用中卡网格规格，UI 规范 §5.8）。
///
/// - 排序 chips：发行日 / 评分 / 销量 / 价格（PRD §5.12）；
/// - 滚动分页加载；游客可浏览；
/// - 已下载作品角标 → 点击进入本地详情（M4 版）；未下载 → 在线详情；
/// - 断网/失败错误态不崩溃（验收 #15）。
class OnlineWorksScreen extends StatefulWidget {
  const OnlineWorksScreen({
    super.key,
    this.circleId,
    this.circleTitle,
    this.likedOnly = false,
    this.onOpenWork,
  });

  /// 社团模式：传入则列出该社团全部作品（点社团名进入，用户需求 2026-09-02）。
  final int? circleId;
  final String? circleTitle;

  /// 只显示本机 ♥ 喜欢（作品页过滤，2026-09-03）。
  final bool likedOnly;
  final ValueChanged<OnlineWork>? onOpenWork;

  @override
  State<OnlineWorksScreen> createState() => _OnlineWorksScreenState();
}

enum _OnlineViewMode { large, small, list }

class _OnlineWorksScreenState extends State<OnlineWorksScreen> {
  bool _favoritesRequested = false;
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
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final online = context.read<OnlineProvider>();
        if (online.works.isEmpty && !online.loading) {
          unawaited(online.goToPage(1));
        }
      });
    }
  }

  void _scrollListener() => _throttler.call();

  /// 预取本页之后的封面（滚动到新条目时不再现取现解码）。
  void _prefetchCovers(List<OnlineWork> works, {double? width}) {
    if (!mounted || works.isEmpty) return;
    final mirror = context.read<MirrorProvider>();
    final layout = ResponsiveGridHelper.forBrowsePane(
      width ?? MediaQuery.sizeOf(context).width,
      home: widget.onOpenWork != null,
    );
    final columns = _isCircleMode
        ? 2
        : _viewMode == _OnlineViewMode.small
        ? layout.smallGridColumns
        : layout.largeGridColumns;
    CoverPrefetcher.instance.enqueue(
      context,
      works.map((w) => mirror.api.coverUrl(w.id)),
      coverCacheWidthForColumns(
        context,
        columns: columns,
        spacing: _isCircleMode ? 16 : 12,
        horizontalPadding: _isCircleMode ? 40 : 32,
        availableWidth: width,
      ),
    );
  }

  Future<void> _loadCircleMore() async {
    if (_circleLoading || !_circleHasMore || !_isCircleMode) return;
    final token = _circleGate.begin();
    setState(() => _circleLoading = true);
    try {
      final mirror = context.read<MirrorProvider>();
      final works = await mirror.api.getCircleWorksPage(
        widget.circleId!,
        _circlePage + 1,
        order: _circleOrder,
      );
      if (!mounted || !_circleGate.isCurrent(token)) {
        debugPrint('[Online] 社团页已过期，丢弃第 ${_circlePage + 1} 页');
        return;
      }
      _circleWorks.addAll(
        mergePagedItems(_circleWorks, works, idOf: (w) => w.id),
      );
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
    if (!_isCircleMode) {
      // 首次进入加载书签状态（游客静默失败）。
      if (!online.favoritesLoaded && !_favoritesRequested) {
        _favoritesRequested = true;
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
            padding: const EdgeInsets.fromLTRB(
              UiSpacing.medium,
              UiSpacing.xSmall,
              UiSpacing.medium,
              0,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.circleTitle ?? '社团作品',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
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
                    PopupMenuItem(value: 'rate_average_2dp', child: Text('评分')),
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

    final subtitles = context.watch<SubtitleLibraryProvider>();
    return LayoutBuilder(
      builder: (context, constraints) => _buildCatalogue(
        context,
        online,
        mirror,
        subtitles,
        constraints.maxWidth,
      ),
    );
  }

  Widget _buildCatalogue(
    BuildContext context,
    OnlineProvider online,
    MirrorProvider mirror,
    SubtitleLibraryProvider subtitles,
    double width,
  ) {
    return RefreshIndicator(
      onRefresh: online.refresh,
      child: CustomScrollView(
        controller: _scrollController,
        key: const PageStorageKey('online_work_scroll'),
        physics: kAlwaysScrollablePhysics,
        slivers: [
          SliverToBoxAdapter(child: _offlineBanner(context, online)),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<OnlineListMode>(
                        isExpanded: true,
                        value: online.mode,
                        items: [
                          for (final mode in OnlineListMode.values)
                            DropdownMenuItem(
                              value: mode,
                              child: Text(
                                mode.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (mode) {
                          if (mode == null) return;
                          if (!mode.availableFor(mirror.hasAnyLogin)) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('个性推荐需要先登录账号')),
                            );
                          } else {
                            unawaited(online.setMode(mode));
                          }
                        },
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '筛选与排序',
                    icon: Badge(
                      isLabelVisible: online.category != 0,
                      child: const Icon(Icons.tune_rounded),
                    ),
                    onPressed: () => _showFilters(online),
                  ),
                  PopupMenuButton<_OnlineViewMode>(
                    tooltip: '切换视图',
                    initialValue: _viewMode,
                    onSelected: (v) => setState(() => _viewMode = v),
                    icon: const Icon(Icons.grid_view_rounded),
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: _OnlineViewMode.large,
                        child: Text('大网格'),
                      ),
                      PopupMenuItem(
                        value: _OnlineViewMode.small,
                        child: Text('小网格'),
                      ),
                      PopupMenuItem(
                        value: _OnlineViewMode.list,
                        child: Text('列表'),
                      ),
                    ],
                  ),
                  if (subtitles.availability.isNotEmpty)
                    IconButton(
                      tooltip: '本地字幕作品',
                      icon: const Icon(Icons.subtitles_outlined),
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const SubtitleWorksScreen(),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (online.category != 0)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  online.filterDescription,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
          _buildBody(context, online, width: width),
        ],
      ),
    );
  }

  Future<void> _showFilters(OnlineProvider online) async {
    var category = online.category, order = online.order;
    final apply = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          scrollable: true,
          title: const Text('筛选与排序'),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('作品分类'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final e in const [
                      (0, '全部'),
                      (1, '全年龄'),
                      (2, 'R18'),
                      (3, '有字幕'),
                    ])
                      ChoiceChip(
                        label: Text(e.$2),
                        selected: category == e.$1,
                        onSelected: (_) => update(() => category = e.$1),
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                const Text('排序'),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final e in _orders)
                      ChoiceChip(
                        label: Text(e.$2),
                        selected: order == e.$1,
                        onSelected: (_) => update(() => order = e.$1),
                      ),
                  ],
                ),
                if (online.mode != OnlineListMode.all)
                  const Padding(
                    padding: EdgeInsets.only(top: 16),
                    child: Text('在当前热门或推荐的完整结果中筛选和排序。'),
                  ),
                if (category == 3)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text('包含站点字幕；热门与推荐同时识别已导入的本地字幕。'),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => update(() {
                category = 0;
                order = 'release';
              }),
              child: const Text('重置'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('应用'),
            ),
          ],
        ),
      ),
    );
    if (apply == true)
      await online.applyFilters(category: category, order: order);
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

  Widget _buildBody(
    BuildContext context,
    OnlineProvider online, {
    double? width,
  }) {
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
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 100),
          crossAxisCount: 2,
          mainAxisSpacing: 20,
          crossAxisSpacing: 16,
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
              _prefetchCovers(
                _circleWorks.skip(index).take(7).toList(growable: false),
              );
            }
            return OnlineWorkBrowserCard(
              work: _circleWorks[index],
              mode: CardMode.medium,
            );
          },
        ),
      );
    }

    // ♥ 喜欢过滤（作品页过滤；仅对全局在线流，社团模式不受影响）。
    final likedOnly = widget.likedOnly;
    final library = context.watch<LibraryProvider>();
    final likedIds = library.likedRjCodes
        .map(
          (rj) =>
              rj.replaceFirst(RegExp(r'^(RJ|BJ|VJ)', caseSensitive: false), ''),
        )
        .map(int.tryParse)
        .whereType<int>()
        .toSet();
    final List<OnlineWork> works = likedOnly
        ? online.works.where((w) => likedIds.contains(w.id)).toList()
        : online.works;

    if (likedOnly && works.isEmpty && !online.loading) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(UiSpacing.xLarge),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.favorite_border,
                  size: 48,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: UiSpacing.medium),
                Text(
                  '没有 ♥ 喜欢的在线作品',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // 错误态（断网/镜像不可达）：保留页面结构不崩溃（验收 #15）。
    if (online.error != null && online.works.isEmpty) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(UiSpacing.xLarge),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.cloud_off, size: 64, color: scheme.onSurfaceVariant),
                const SizedBox(height: UiSpacing.medium),
                Text(
                  '在线服务暂不可用',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: UiSpacing.xSmall),
                Text(
                  online.error!,
                  style: Theme.of(context).textTheme.bodySmall,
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
        ),
      );
    }

    if (online.works.isEmpty && online.loading) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (works.isEmpty && !online.loading)
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text('当前筛选下没有作品，请调整筛选条件。'),
          ),
        ),
      );
    if (_viewMode == _OnlineViewMode.list) {
      return SliverList.builder(
        itemCount: works.length + (!likedOnly && online.totalPages > 1 ? 1 : 0),
        itemBuilder: (context, index) => index >= works.length
            ? _PagerFooter(online: online)
            : _catalogueCard(works[index], CardMode.list),
      );
    }
    final small = _viewMode == _OnlineViewMode.small;
    final layout = ResponsiveGridHelper.forBrowsePane(
      width!,
      home: widget.onOpenWork != null,
    );
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      sliver: SliverMasonryGrid.count(
        crossAxisCount: small
            ? layout.smallGridColumns
            : layout.largeGridColumns,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childCount:
            works.length + (!likedOnly && online.totalPages > 1 ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= works.length) return _PagerFooter(online: online);
          if (index % 6 == 0) {
            _prefetchCovers(works.skip(index).take(7).toList(), width: width);
          }
          return _catalogueCard(
            works[index],
            small ? CardMode.compact : CardMode.medium,
          );
        },
      ),
    );
  }

  Widget _catalogueCard(OnlineWork work, CardMode mode) {
    final open = widget.onOpenWork;
    return OnlineWorkBrowserCard(
      key: ValueKey(work.id),
      work: work,
      mode: mode,
      onOpen: open == null ? null : () => open(work),
    );
  }
}

/// 在线作品卡片三变体（对齐本地墙 / KikoFlu 卡片模式）。
enum CardMode { compact, medium, list }

/// 008：在线网格可用译名 = titleTranslation；空或同名则不出现。
String? _onlineTranslation(OnlineWork work) {
  final t = work.titleTranslation;
  if (t == null || t.trim().isEmpty || t == work.title) return null;
  return t;
}

class OnlineWorkBrowserCard extends StatelessWidget {
  const OnlineWorkBrowserCard({
    super.key,
    required this.work,
    this.mode = CardMode.medium,
    this.onOpen,
  });

  final OnlineWork work;
  final CardMode mode;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    void open() => Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OnlineWorkDetailScreen(work: work),
      ),
    );
    final action = onOpen ?? open;
    return switch (mode) {
      CardMode.compact => _CompactCard(work: work, onOpen: action),
      CardMode.list => _ListCard(work: work, onOpen: action),
      CardMode.medium => _MediumCard(work: work, onOpen: action),
    };
  }
}

mixin _OnlineCardBase {
  Widget coverStack(
    BuildContext context,
    OnlineWork work, {
    double? aspectRatio,
    double? width,
    double? height,
  }) {
    final online = context.watch<OnlineProvider>();
    final mirror = context.read<MirrorProvider>();
    final library = context.watch<LibraryProvider>();
    final scheme = Theme.of(context).colorScheme;
    final downloaded = online.isDownloaded(work);
    final liked = library.isLiked(work.rjCode);
    final subtitleLabel = context.watch<SubtitleLibraryProvider>().labelForWork(
      work.sourceId ?? work.rjCode,
    );
    context.read<SubtitleLibraryProvider>().confirmOnlineMatch(
      work.sourceId ?? work.rjCode,
      () => mirror.api.getTracks(work.id),
    );

    final privacy = context.watch<PrivacyModeStore>().current;
    final hideCode = privacy.coverShouldBlur || privacy.hidesArtist;
    final image = CachedNetworkImageProvider(mirror.api.coverUrl(work.id));

    // 定尺寸容器在外（masonry 需要子项有固有尺寸），Stack 在内 expand 填满。
    // 修复白屏：裸 Stack 在无界高度约束下抛布局异常。
    final stack = LayoutBuilder(
      builder: (context, box) => ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ArtworkImage(
              identity: work.id,
              image: ResizeImage(
                image,
                width: coverCacheWidthFor(
                  context,
                  box.maxWidth.clamp(60.0, 480.0),
                ),
              ),
              fallbackLabel: work.rjCode,
            ),
            if (!hideCode)
              Positioned(
                left: 6,
                top: 6,
                right: box.maxWidth < 120 ? 6 : 48,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: WorkCodeBadge(code: work.rjCode),
                ),
              ),
            if (box.maxWidth >= 120 &&
                (subtitleLabel != null || work.siteCaptionLabel != null))
              Positioned(
                left: 6,
                right: 28,
                bottom: 6,
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: SubtitleBadges(
                    work: work,
                    localLabel: subtitleLabel,
                    onCover: true,
                  ),
                ),
              ),
            if (box.maxWidth >= 120)
              Positioned(
                right: 2,
                top: 2,
                child: IconButton(
                  tooltip: liked ? '取消喜欢' : '喜欢作品',
                  style: IconButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    backgroundColor: Colors.black.withValues(alpha: 0.16),
                  ),
                  onPressed: () => library.toggleLike(work.rjCode, work.title),
                  icon: Icon(
                    liked
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: 18,
                    color: Colors.white,
                  ),
                ),
              ),
            if (downloaded)
              Positioned(
                right: 8,
                bottom: 8,
                child: Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: scheme.surfaceContainerLowest,
                ),
              ),
          ],
        ),
      ),
    );

    if (aspectRatio != null) {
      return AspectRatio(aspectRatio: aspectRatio, child: stack);
    }
    return SizedBox(width: width ?? 80, height: height ?? 80, child: stack);
  }

  String dateLabel(OnlineWork work) {
    final r = work.release;
    if (r == null) return '';
    return '${r.year}-${r.month.toString().padLeft(2, '0')}-${r.day.toString().padLeft(2, '0')}';
  }
}

/// 中卡（大网格）：封面 1.3 + 标题/社团/评分行。
class _MediumCard extends StatelessWidget with _OnlineCardBase {
  _MediumCard({required this.work, required this.onOpen});

  final OnlineWork work;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(UiRadii.control),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 封面 4:3（实测 asmr.one 封面 560×420，零裁切）。
            coverStack(context, work, aspectRatio: 4 / 3),
            const SizedBox(height: 10),
            BrowseWorkTitle(
              title: work.title,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
              expand: BrowseTitleExpand.modal,
              translatedTitle: _onlineTranslation(work),
            ),
            if (work.circleName != null) ...[
              const SizedBox(height: 5),
              Text(
                work.circleName!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.3,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 6),
            Text(
              [
                if (work.averageRating != null)
                  '★${work.averageRating!.toStringAsFixed(1)}',
                if (work.dlCount != null) '${work.dlCount} 销量',
                if (work.release != null)
                  '${work.release!.year}-${work.release!.month.toString().padLeft(2, '0')}',
                if (work.nsfw) 'R18',
              ].where((s) => s.isNotEmpty).join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                height: 1.3,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 紧凑卡（小网格）：正方形封面 + 单行标题。
class _CompactCard extends StatelessWidget with _OnlineCardBase {
  _CompactCard({required this.work, required this.onOpen});

  final OnlineWork work;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(UiRadii.control),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            coverStack(context, work, aspectRatio: 4 / 3),
            const SizedBox(height: UiSpacing.xSmall),
            // 实机反馈 2026-09-02：三列窄卡单行截断 → 两行自适应。
            BrowseWorkTitle(
              title: work.title,
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(height: 1.25),
              expand: BrowseTitleExpand.modal,
              translatedTitle: _onlineTranslation(work),
            ),
          ],
        ),
      ),
    );
  }
}

/// 全卡（列表行）：80×80 封面 + 两行信息。
class _ListCard extends StatelessWidget with _OnlineCardBase {
  _ListCard({required this.work, required this.onOpen});

  final OnlineWork work;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(UiRadii.list),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: UiSpacing.medium,
          vertical: UiSpacing.small,
        ),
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
                  BrowseWorkTitle(
                    title: work.title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  SubtitleBadges(
                    work: work,
                    localLabel: context
                        .watch<SubtitleLibraryProvider>()
                        .labelForWork(work.rjCode),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    [
                      if (work.circleName != null) work.circleName!,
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
                      color: scheme.onSurfaceVariant,
                    ),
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
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (!hasMore) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Text(
            '已加载全部',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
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
          style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
        ),
      ),
    );
  }
}

class _PagerFooter extends StatelessWidget {
  const _PagerFooter({required this.online});
  final OnlineProvider online;
  Future<void> _jump(BuildContext context) async {
    final input = TextEditingController(text: '${online.currentPage}');
    final page = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('跳转页面'),
        content: TextField(
          controller: input,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: '第 1 到 ${online.totalPages} 页',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, int.tryParse(input.text)),
            child: const Text('前往'),
          ),
        ],
      ),
    );
    input.dispose();
    if (page != null) await online.goToPage(clampPage(page, online.totalPages));
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: '上一页',
              onPressed:
                  online.loading ||
                      !canGoPrevious(online.currentPage, online.totalPages)
                  ? null
                  : () => unawaited(online.goToPage(online.currentPage - 1)),
              icon: const Icon(Icons.chevron_left),
            ),
            TextButton(
              onPressed: () => _jump(context),
              child: Text('${online.currentPage} / ${online.totalPages}'),
            ),
            IconButton(
              tooltip: '下一页',
              onPressed:
                  online.loading ||
                      !canGoNext(online.currentPage, online.totalPages)
                  ? null
                  : () => unawaited(online.goToPage(online.currentPage + 1)),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        PopupMenuButton<int>(
          tooltip: '每页条数',
          onSelected: (size) => unawaited(online.setPageSize(size)),
          itemBuilder: (_) => [
            for (final size in OnlineProvider.pageSizes)
              PopupMenuItem(value: size, child: Text('每页 $size 条')),
          ],
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              '每页 ${online.pageSize} 条',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
      ],
    ),
  );
}
