import '../widgets/local_library_controls.dart';
import '../widgets/scan_notice.dart';
import '../widgets/storage_access_prompt.dart';
import 'package:flutter/material.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:provider/provider.dart';

import '../models/audio_track.dart';
import '../models/online_models.dart';
import '../models/work.dart';
import '../providers/audio_provider.dart';
import '../providers/library_provider.dart';
import '../utils/adaptive_viewport.dart';
import '../utils/playback_helpers.dart';
import '../utils/responsive_grid_helper.dart';
import '../utils/ui_tokens.dart';
import '../widgets/enhanced_work_card.dart';
import '../widgets/scroll_top_scrim.dart';
import '../widgets/library_visuals.dart';
import '../services/net_meta_service.dart';
import 'online_work_detail_screen.dart';
import 'online_works_screen.dart';
import 'work_detail_screen.dart';
import 'folder_picker_screen.dart';
import 'my_screen.dart' show LocalIdentificationScreen;
import 'search_screen.dart';
import 'mirror_management_screen.dart';

/// Tab1 作品页（M3 封面墙）。
///
/// - 在线与本地库各占一个主导航入口，冷启动默认在线；
/// - 瀑布流封面墙：大网格 2/3/4 列、小网格 3/5 列，间距 竖屏 8 / 横屏 24；
/// - 悬浮工具栏：视图切换（大网格/小网格/列表）+ 排序 + 重新扫描，
///   48dp 胶囊 r24（PRD §5.4 / UI 规范 §5.1）。
class WorksScreen extends StatefulWidget {
  const WorksScreen({super.key, this.online = false});
  final bool online;

  @override
  State<WorksScreen> createState() => _WorksScreenState();
}

enum _GridViewMode { large, small, list }

class _WorksScreenState extends State<WorksScreen> {
  _GridViewMode _viewMode = _GridViewMode.large;
  bool _likesOnly = false;
  bool _visitedLikes = false;
  Work? _localSelection;
  OnlineWork? _onlineSelection;
  FocusNode? _selectionOrigin;

  bool get _hasSelection => _localSelection != null || _onlineSelection != null;

  void _clearSelection() {
    setState(() {
      _localSelection = null;
      _onlineSelection = null;
    });
    final origin = _selectionOrigin;
    _selectionOrigin = null;
    if (origin != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_hasSelection &&
            origin.context != null &&
            origin.canRequestFocus) {
          origin.requestFocus();
        }
      });
    }
  }

  void _selectLocal(Work work) {
    if (_onlineSelection == null) {
      _selectionOrigin = FocusManager.instance.primaryFocus;
    }
    setState(() {
      _localSelection = work;
      _onlineSelection = null;
    });
  }

  void _selectOnline(OnlineWork work) {
    _selectionOrigin = FocusManager.instance.primaryFocus;
    setState(() {
      _onlineSelection = work;
      _localSelection = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scope = BrowseViewportScope.maybeOf(context);
    final libraryPane = LayoutBuilder(
      builder: (_, constraints) =>
          _buildLibrary(context, constraints.maxWidth, scope != null),
    );
    if (scope == null) return libraryPane;
    final viewport = scope.viewport;
    final bounds = viewport.browseBounds;
    final split = viewport.detail != null;
    final showList = split || !_hasSelection;
    final local = _localSelection;
    final online = _onlineSelection;
    final detail = local != null
        ? WorkDetailScreen(
            key: ValueKey(('local', local.id)),
            work: local,
            onClose: _clearSelection,
          )
        : online != null
        ? OnlineWorkDetailScreen(
            key: ValueKey(('online', online.id, online.sourceId)),
            work: online,
            onClose: _clearSelection,
            onOpenLocal: _selectLocal,
          )
        : null;
    return PopScope<Object?>(
      canPop: !scope.active || !_hasSelection,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && scope.active && _hasSelection) _clearSelection();
      },
      child: Stack(
        children: [
          Positioned(
            key: const ValueKey('browse-list-pane'),
            left: viewport.list.left - bounds.left,
            width: viewport.list.width,
            top: 0,
            bottom: 0,
            child: TickerMode(
              enabled: showList,
              child: ExcludeFocus(
                excluding: !showList,
                child: Offstage(
                  offstage: !showList,
                  child: HeroMode(
                    enabled: showList,
                    child: ClipRect(child: libraryPane),
                  ),
                ),
              ),
            ),
          ),
          if (split || detail != null)
            Positioned(
              key: const ValueKey('browse-detail-pane'),
              left: (viewport.detail ?? viewport.single).left - bounds.left,
              width: (viewport.detail ?? viewport.single).width,
              top: 0,
              bottom: 0,
              // The list and embedded detail are on the same Navigator route.
              child: ClipRect(
                child: HeroMode(
                  enabled: false,
                  child: FocusScope(
                    autofocus: !split && scope.active,
                    child:
                        detail ??
                        const Center(
                          child: Padding(
                            padding: EdgeInsets.all(UiSpacing.large),
                            child: Text(
                              '选择一部作品查看详情',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildLibrary(BuildContext context, double width, bool embedded) {
    final library = context.watch<LibraryProvider>();
    final works = library.visibleWorks;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.online ? '在线作品' : '本地库',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (widget.online) ...[
            IconButton(
              tooltip: '喜欢的在线作品',
              icon: Icon(_likesOnly ? Icons.favorite : Icons.favorite_border),
              onPressed: () => setState(() {
                _likesOnly = !_likesOnly;
                _visitedLikes = true;
              }),
            ),
            IconButton(
              tooltip: '服务器与账号',
              icon: const Icon(Icons.dns_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const MirrorManagementScreen(),
                ),
              ),
            ),
          ] else ...[
            if (_likesOnly)
              IconButton(
                tooltip: '显示全部本地作品',
                icon: const Icon(Icons.favorite_rounded),
                onPressed: () => setState(() => _likesOnly = false),
              ),
            IconButton(
              tooltip: '搜索本地',
              icon: const Icon(Icons.search),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const SearchScreen(initialOnline: false),
                ),
              ),
            ),
            IconButton(
              tooltip: '添加音频目录',
              icon: const Icon(Icons.create_new_folder_outlined),
              onPressed: _goToSettings,
            ),
            IconButton(
              tooltip: '识别整理与目录管理',
              icon: const Icon(Icons.manage_search),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const LocalIdentificationScreen(),
                ),
              ),
            ),
          ],
        ],
      ),
      // 顶栏滚动联动（T-D04）：包在 body 外层，一处覆盖本地/在线/收藏三种
      // 内容态 —— 在线列表自带 ScrollController，不要求它把 controller 传上来。
      body: ScrollTopScrim(
        child: widget.online
            ? IndexedStack(
                index: _likesOnly ? 1 : 0,
                children: [
                  for (final liked in [false, if (_visitedLikes) true])
                    TickerMode(
                      enabled: liked == _likesOnly,
                      child: ExcludeFocus(
                        excluding: liked != _likesOnly,
                        child: OnlineWorksScreen(
                          key: PageStorageKey(
                            liked ? 'online_liked' : 'online_all',
                          ),
                          likedOnly: liked,
                          onOpenWork: embedded ? _selectOnline : null,
                        ),
                      ),
                    ),
                ],
              )
            : _likesOnly
            ? _buildLikedLocalBody(context, library)
            : _buildLocalBody(works, width, embedded),
      ),
    );
  }

  Widget _buildLikedLocalBody(BuildContext context, LibraryProvider library) {
    final liked = library.visibleWorks
        .where((w) => w.rjCode != null && library.isLiked(w.rjCode!))
        .toList();
    if (liked.isEmpty) {
      return Center(
        child: Text(
          '没有 ♥ 喜欢的本地作品',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    }
    return MasonryGridView.count(
      key: const PageStorageKey('liked_local_grid'),
      padding: const EdgeInsets.all(UiSpacing.medium),
      crossAxisCount: 3,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      itemCount: liked.length,
      itemBuilder: (context, index) => EnhancedWorkCard(
        work: liked[index],
        size: WorkCardSize.compact,
        onTap: () => _openDetail(context, liked[index]),
      ),
    );
  }

  Widget _buildLocalBody(List<Work> works, double width, bool embedded) {
    final library = context.watch<LibraryProvider>();

    if (library.scanning) {
      return _buildScanningView(library);
    }
    if (library.works.isEmpty) {
      return _buildEmptyView();
    }

    return RefreshIndicator(
      onRefresh: () async {
        final service = context.read<NetMetaService>();
        final library = context.read<LibraryProvider>();
        for (final work in works.take(20)) {
          if (work.rjCode != null)
            await service.getMeta(work.rjCode!, forceRefresh: true);
        }
        await library.reloadWorks();
      },
      child: CustomScrollView(
        key: const PageStorageKey('local_work_scroll'),
        slivers: [
          SliverToBoxAdapter(child: _buildToolbar()),
          const SliverToBoxAdapter(child: ScanNoticeCard()),
          if (library.hasActiveFilters)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextButton.icon(
                  onPressed: () => library.clearFilters(),
                  icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                  label: const Text('清除筛选'),
                ),
              ),
            ),
          _buildGrid(works, width, embedded),
        ],
      ),
    );
  }

  /// 扫描进行中视图：进度可见、可取消（PRD 验收：扫描不阻塞 UI）。
  Widget _buildScanningView(LibraryProvider library) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(UiSpacing.xLarge),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: UiSpacing.large),
            Text('正在扫描本地库…', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: UiSpacing.small),
            Text(
              '已发现 ${library.scanningFound} 个作品',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (library.scanningPath != null) ...[
              const SizedBox(height: UiSpacing.xSmall),
              Text(
                library.scanningPath!,
                style: Theme.of(context).textTheme.bodySmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
            ],
            const SizedBox(height: UiSpacing.large),
            OutlinedButton.icon(
              onPressed: library.cancelScan,
              icon: const Icon(Icons.close),
              label: const Text('取消扫描'),
            ),
          ],
        ),
      ),
    );
  }

  /// 空态：引导到设置添加扫描根目录。
  Widget _buildEmptyView() {
    final library = context.watch<LibraryProvider>();
    final reasons =
        '可能原因：\n'
        '1. 文件夹内音频格式不支持（支持 mp3/m4a/flac/wav/ogg/opus/aac/wma）\n'
        '2. 无存储访问权限（设置 → 应用 → 权限 → 允许所有文件访问）\n'
        '3. 扫描根目录路径不正确';
    final String? scanInfo;
    final s = library.lastScanSummary;
    if (library.lastScanError != null) {
      scanInfo = '扫描出错：${library.lastScanError}';
    } else if (library.roots.isNotEmpty &&
        library.lastScanOutcome == ScanOutcome.completed &&
        library.lastScannedWorks == 0) {
      scanInfo = s == null
          ? '扫描完成但未发现作品。\n$reasons'
          : '扫描完成但未发现作品：目录 ${s.directoriesVisited} 个，'
                '条目 ${s.entriesSeen} 个，音频 ${s.audioFilesSeen} 个'
                '（小文件过滤 ${s.tinyAudioSkipped} 个，'
                '不可读目录 ${s.skippedDirectories} 个）。\n$reasons';
    } else if (library.roots.isNotEmpty &&
        library.lastScanOutcome == ScanOutcome.cancelled) {
      scanInfo = '上次扫描已取消或被新的目录变更打断，请重新扫描。';
    } else if (library.roots.isNotEmpty &&
        library.lastScanOutcome == ScanOutcome.none) {
      scanInfo = '尚未完成扫描，请点「重新扫描」或添加音频目录。';
    } else {
      scanInfo = null;
    }
    return LibraryEmptyState(
      icon: Icons.library_music_outlined,
      title: library.roots.isEmpty ? '把喜欢的声音留在身边' : '还没有发现作品',
      message: scanInfo ?? '选择音频目录，自动整理作品、封面和字幕。没有作品号的音频也能离线播放。',
      action: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FilledButton.icon(
            onPressed: _goToSettings,
            icon: const Icon(Icons.add_rounded, size: 20),
            label: const Text('添加音频目录'),
          ),
          const SizedBox(height: 8),
          TextButton(onPressed: _showScanGuide, child: const Text('了解文件整理方式')),
        ],
      ),
    );
  }

  /// 悬浮工具栏：48dp 胶囊 r24（视图切换 + 排序 + 重新扫描）。
  Widget _buildToolbar() {
    final library = context.watch<LibraryProvider>();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 12, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${library.visibleWorks.length} 个作品',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          const LocalLibrarySortButton(),
          const LocalLibraryFilterButton(),
          PopupMenuButton<_GridViewMode>(
            tooltip: '切换视图',
            initialValue: _viewMode,
            onSelected: (v) => setState(() => _viewMode = v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: _GridViewMode.large, child: Text('大网格')),
              PopupMenuItem(value: _GridViewMode.small, child: Text('小网格')),
              PopupMenuItem(value: _GridViewMode.list, child: Text('列表')),
            ],
            icon: const Icon(Icons.grid_view_rounded, size: 20),
          ),
          PopupMenuButton<String>(
            tooltip: '更多筛选与扫描',
            onSelected: (value) {
              switch (value) {
                case 'filter':
                  showLocalLibraryFilterSheet(context);
                case 'direction':
                  library.setSortDescending(!library.sortDescending);
                case 'shuffle':
                  if (library.visibleWorks.isNotEmpty) _playAll(context);
                case 'scan':
                  requestLibraryScan(context);
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'filter', child: Text('筛选作品')),
              PopupMenuItem(
                value: 'direction',
                child: Text(library.sortDescending ? '切换升序' : '切换降序'),
              ),
              const PopupMenuItem(value: 'shuffle', child: Text('随机播放')),
              const PopupMenuItem(value: 'scan', child: Text('重新扫描')),
            ],
            icon: const Icon(Icons.more_horiz_rounded, size: 20),
          ),
        ],
      ),
    );
  }

  /// 瀑布流网格（flutter_staggered_grid_view，KikoFlu 沿用清单）。
  Widget _buildGrid(List<Work> works, double width, bool embedded) {
    final layout = ResponsiveGridHelper.forBrowsePane(width, home: embedded);
    final spacing = layout.widthClass == WindowWidthClass.compact
        ? UiSpacing.large
        : UiSpacing.xLarge;

    if (_viewMode == _GridViewMode.list) {
      return SliverList.builder(
        key: const PageStorageKey('works_list'),
        itemCount: works.length,
        itemBuilder: (context, index) => EnhancedWorkCard(
          key: ValueKey(works[index].id),
          work: works[index],
          size: WorkCardSize.list,
          onTap: () => _openDetail(context, works[index]),
        ),
      );
    }

    final crossAxisCount = _viewMode == _GridViewMode.large
        ? layout.largeGridColumns
        : layout.smallGridColumns;
    final cardSize = _viewMode == _GridViewMode.large
        ? WorkCardSize.medium
        : WorkCardSize.compact;

    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      sliver: SliverMasonryGrid.count(
        key: PageStorageKey('works_grid_$_viewMode'),
        crossAxisCount: crossAxisCount,
        mainAxisSpacing: spacing,
        crossAxisSpacing: spacing,

        childCount: works.length,
        itemBuilder: (context, index) => EnhancedWorkCard(
          key: ValueKey(works[index].id),
          work: works[index],
          size: cardSize,
          onTap: () => _openDetail(context, works[index]),
        ),
      ),
    );
  }

  void _openDetail(BuildContext context, Work work) {
    if (BrowseViewportScope.maybeOf(this.context) != null) {
      _selectLocal(work);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => WorkDetailScreen(work: work),
      ),
    );
  }

  /// 本地识别规则引导（2026-09-02 用户需求：引导命名/无 RJ 处理）。
  void _showScanGuide() {
    final scheme = Theme.of(context).colorScheme;
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('本地音频识别规则'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '推荐结构（任意层级可嵌套）：',
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(color: scheme.primary),
              ),
              Container(
                margin: const EdgeInsets.symmetric(vertical: UiSpacing.small),
                padding: const EdgeInsets.all(UiSpacing.medium),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(UiRadii.list),
                ),
                child: Text(
                  '扫描根/\n'
                  '  ├ RJ123456 作品标题/          ← 文件夹带 RJ 号\n'
                  '  │   ├ 01_track.mp3\n'
                  '  │   ├ cover.jpg               ← 封面（可选）\n'
                  '  │   └ track.lrc / track.srt   ← 歌词/字幕（可选）\n'
                  '  └ 非 RJ 文件夹/               ← 无 RJ 也能入库\n'
                  '      └ song.mp3（文件夹名作标题）',
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                ),
              ),
              const SizedBox(height: 8),
              const Text('带 RJ 号文件夹：自动识别并拉取社团/CV/封面/评论。'),
              const SizedBox(height: 4),
              const Text(
                '无 RJ 的音频/文件夹：以文件夹名或文件名作标题入本地库，标注「未识别 RJ」；'
                '打开作品后可点「填写 RJ」手动补录，补录后同样能拉取网络元数据。',
              ),
              const SizedBox(height: 8),
              const Text(
                '支持音频格式：mp3 / m4a / flac / wav / ogg / opus / aac / wma',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  void _goToSettings() {
    // 直接打开扫描根目录选择（免切 Tab，更短路径）。
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (context) => const FolderPickerScreen()),
    );
  }

  /// 随机播放当前筛选结果的全部音轨（M3 简化入口；播放列表管理 M4 引入）。
  Future<void> _playAll(BuildContext context) async {
    final library = context.read<LibraryProvider>();
    final audio = context.read<AudioPlayerProvider>();

    final tracks = <AudioTrack>[];
    for (final work in library.visibleWorks) {
      final nodes = await library.nodesOf(work);
      tracks.addAll(tracksOf(work, nodes));
    }
    if (tracks.isEmpty) return;
    tracks.shuffle();
    await audio.playTracks(tracks);
  }
}
