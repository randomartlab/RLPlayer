import 'package:flutter/material.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:provider/provider.dart';

import '../models/audio_track.dart';
import '../models/work.dart';
import '../providers/audio_provider.dart';
import '../providers/library_provider.dart';
import '../utils/playback_helpers.dart';
import '../utils/responsive_grid_helper.dart';
import '../utils/ui_tokens.dart';
import '../widgets/enhanced_work_card.dart';
import '../widgets/scroll_top_scrim.dart';
import 'online_works_screen.dart';
import 'work_detail_screen.dart';
import 'folder_picker_screen.dart';

/// Tab1 作品页（M3 封面墙）。
///
/// - 顶部「本地 / 在线」双源切换（默认本地；在线视图 M3 里程碑接入）；
/// - 瀑布流封面墙：大网格 2/3/4 列、小网格 3/5 列，间距 竖屏 8 / 横屏 24；
/// - 悬浮工具栏：视图切换（大网格/小网格/列表）+ 排序 + 重新扫描，
///   48dp 胶囊 r24（PRD §5.4 / UI 规范 §5.1）。
class WorksScreen extends StatefulWidget {
  const WorksScreen({super.key});

  @override
  State<WorksScreen> createState() => _WorksScreenState();
}

enum _GridViewMode { large, small, list }

class _WorksScreenState extends State<WorksScreen> {
  int _sourceIndex = 0; // 0 = 本地（默认），1 = 在线
  _GridViewMode _viewMode = _GridViewMode.large;
  bool _likesOnly = false;

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryProvider>();
    final works = library.visibleWorks;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text('作品', style: UiTextStyles.pageTitle),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(kToolbarHeight),
          child: Padding(
            padding:
                const EdgeInsets.symmetric(horizontal: UiSpacing.medium),
            child: Row(
              children: [
                SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(value: 0, label: Text('本地')),
                    ButtonSegment(value: 1, label: Text('在线')),
                  ],
                  selected: {_sourceIndex},
                  style: const ButtonStyle(
                      visualDensity: VisualDensity.compact),
                  onSelectionChanged: (selection) =>
                      setState(() => _sourceIndex = selection.first),
                ),
                const SizedBox(width: UiSpacing.medium),
                // ♥ 喜欢过滤（两处都要：本地/在线流，2026-09-03）。
                FilterChip(
                  avatar: Icon(
                    _likesOnly ? Icons.favorite : Icons.favorite_border,
                    size: 15,
                    color: _likesOnly
                        ? Colors.pinkAccent
                        : scheme.onSurfaceVariant,
                  ),
                  label: const Text('喜欢', style: TextStyle(fontSize: 12)),
                  selected: _likesOnly,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onSelected: (v) => setState(() => _likesOnly = v),
                ),
              ],
            ),
          ),
        ),
      ),
      // 顶栏滚动联动（T-D04）：包在 body 外层，一处覆盖本地/在线/收藏三种
      // 内容态 —— 在线列表自带 ScrollController，不要求它把 controller 传上来。
      body: ScrollTopScrim(
        child: _likesOnly
            ? (_sourceIndex == 1
                ? const OnlineWorksScreen(likedOnly: true)
                : _buildLikedLocalBody(context, library))
            : (_sourceIndex == 1
                ? _buildOnlineBody()
                : _buildLocalBody(works)),
      ),
      floatingActionButton: !_likesOnly &&
              _sourceIndex == 0 &&
              works.isNotEmpty
          ? FloatingActionButton.small(
              onPressed: () => _playAll(context, works.first),
              tooltip: '随机播放',
              child: const Icon(Icons.shuffle),
            )
          : null,
    );
  }

  Widget _buildLikedLocalBody(
      BuildContext context, LibraryProvider library) {
    final liked = library.works
        .where((w) => w.rjCode != null && library.isLiked(w.rjCode!))
        .toList();
    final scheme = Theme.of(context).colorScheme;
    if (liked.isEmpty) {
      return Center(
        child: Text('没有 ♥ 喜欢的本地作品',
            style: TextStyle(color: scheme.onSurfaceVariant)),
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

  Widget _buildLocalBody(List<Work> works) {
    final library = context.watch<LibraryProvider>();

    if (library.scanning) {
      return _buildScanningView(library);
    }
    if (works.isEmpty) {
      return _buildEmptyView();
    }

    return Column(
      children: [
        _buildToolbar(),
        Expanded(
          child: _buildGrid(works),
        ),
      ],
    );
  }

  /// 扫描进行中视图：进度可见、可取消（PRD 验收：扫描不阻塞 UI）。
  Widget _buildScanningView(LibraryProvider library) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(UiSpacing.xLarge),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: UiSpacing.large),
            Text(
              '正在扫描本地库…',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: UiSpacing.small),
            Text(
              '已发现 ${library.scanningFound} 个作品',
              style: UiTextStyles.supporting
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
            if (library.scanningPath != null) ...[
              const SizedBox(height: UiSpacing.xSmall),
              Text(
                library.scanningPath!,
                style: UiTextStyles.supporting
                    .copyWith(color: scheme.onSurfaceVariant),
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
    final scheme = Theme.of(context).colorScheme;
    final library = context.watch<LibraryProvider>();
    // 扫描完成但零作品：给出诊断提示（不再静默，实机反馈 2026-09-01）。
    final scanInfo = library.lastScanError != null
        ? '扫描出错：${library.lastScanError}'
        : (library.roots.isNotEmpty && library.lastScannedWorks == 0)
            ? '上次扫描完成但未发现作品。可能原因：\n'
                '1. 文件夹内音频格式不支持（支持 mp3/m4a/flac/wav/ogg/opus/aac/wma）\n'
                '2. 无存储访问权限（设置 → 应用 → 权限 → 允许所有文件访问）\n'
                '3. 扫描根目录路径不正确'
            : null;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(UiSpacing.xLarge),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.library_music_outlined,
                size: 64, color: scheme.onSurfaceVariant),
            const SizedBox(height: UiSpacing.medium),
            Text(
              library.roots.isEmpty ? '尚未指定扫描根目录' : '指定目录中未发现音频作品',
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (scanInfo != null) ...[
              const SizedBox(height: UiSpacing.medium),
              Container(
                padding: const EdgeInsets.all(UiSpacing.medium),
                decoration: BoxDecoration(
                  color: scheme.errorContainer.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(UiRadii.list),
                ),
                child: Text(
                  scanInfo,
                  style: UiTextStyles.supporting
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ],
            const SizedBox(height: UiSpacing.xSmall),
            Text(
              '到 设置 → 本地库 添加扫描根目录\n支持任意层级嵌套的 RJ 作品文件夹',
              style: UiTextStyles.supporting
                  .copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: UiSpacing.large),
            FilledButton.icon(
              onPressed: _goToSettings,
              icon: const Icon(Icons.folder_open),
              label: const Text('选择扫描根目录'),
            ),
            const SizedBox(height: UiSpacing.small),
            TextButton.icon(
              onPressed: _showScanGuide,
              icon: const Icon(Icons.help_outline, size: 18),
              label: const Text('如何准备音频文件与文件夹？'),
            ),
          ],
        ),
      ),
    );
  }

  /// 悬浮工具栏：48dp 胶囊 r24（视图切换 + 排序 + 重新扫描）。
  Widget _buildToolbar() {
    final scheme = Theme.of(context).colorScheme;
    final library = context.read<LibraryProvider>();

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        UiSpacing.medium, UiSpacing.xSmall, UiSpacing.medium, UiSpacing.small),
      child: SizedBox(
        height: UiControlSize.standard,
        child: Material(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(UiControlSize.standard / 2),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: UiSpacing.xSmall),
            child: Row(
              children: [
                _ToolbarIcon(
                  icon: Icons.grid_view,
                  selected: _viewMode == _GridViewMode.large,
                  tooltip: '大网格',
                  onTap: () =>
                      setState(() => _viewMode = _GridViewMode.large),
                ),
                _ToolbarIcon(
                  icon: Icons.grid_view_outlined,
                  selected: _viewMode == _GridViewMode.small,
                  tooltip: '小网格',
                  onTap: () =>
                      setState(() => _viewMode = _GridViewMode.small),
                ),
                _ToolbarIcon(
                  icon: Icons.view_list_outlined,
                  selected: _viewMode == _GridViewMode.list,
                  tooltip: '列表',
                  onTap: () => setState(() => _viewMode = _GridViewMode.list),
                ),
                const VerticalDivider(
                    width: 1, indent: 10, endIndent: 10),
                PopupMenuButton<WorkSortBy>(
                  icon: Icon(Icons.sort_by_alpha,
                      color: scheme.onSurfaceVariant),
                  tooltip: '排序',
                  initialValue: library.sortBy,
                  onSelected: (value) async {
                    // 网络维度排序前预热 NetMeta（一次）。
                    if (value == WorkSortBy.netRating ||
                        value == WorkSortBy.netDlCount ||
                        value == WorkSortBy.netRateCount) {
                      await library.warmNetMetas();
                    }
                    await library.setSortBy(value);
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: WorkSortBy.title,
                      child: Text('按标题'),
                    ),
                    PopupMenuItem(
                      value: WorkSortBy.addedAt,
                      child: Text('按添加时间'),
                    ),
                    PopupMenuItem(
                      value: WorkSortBy.rjCode,
                      child: Text('按 RJ 号'),
                    ),
                    PopupMenuItem(
                      value: WorkSortBy.netRating,
                      child: Text('按评分'),
                    ),
                    PopupMenuItem(
                      value: WorkSortBy.netDlCount,
                      child: Text('按销量'),
                    ),
                    PopupMenuItem(
                      value: WorkSortBy.netRateCount,
                      child: Text('按评价量'),
                    ),
                  ],
                ),
                // 正/逆序切换（用户需求 2026-09-02：排序能切换顺序倒序）。
                IconButton(
                  icon: Icon(
                    library.sortDescending
                        ? Icons.arrow_downward
                        : Icons.arrow_upward,
                    color: scheme.onSurfaceVariant,
                  ),
                  tooltip: library.sortDescending ? '降序' : '升序',
                  onPressed: () =>
                      library.setSortDescending(!library.sortDescending),
                ),
                // 筛选入口（社团/CV/标签，独立入口；文件树页点标签筛选保留）。
                IconButton(
                  icon: Icon(Icons.filter_list,
                      color: library.filterCircle != null ||
                              library.filterVas != null ||
                              library.filterTags.isNotEmpty
                          ? scheme.primary
                          : scheme.onSurfaceVariant),
                  tooltip: '筛选',
                  onPressed: () => _showFilterSheet(context, library),
                ),
                const Spacer(),
                IconButton(
                  icon: Icon(Icons.refresh,
                      color: scheme.onSurfaceVariant),
                  tooltip: '重新扫描',
                  onPressed: () => library.rescan(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 瀑布流网格（flutter_staggered_grid_view，KikoFlu 沿用清单）。
  Widget _buildGrid(List<Work> works) {
    final layout = ResponsiveGridHelper.of(context);
    final isPortrait =
        MediaQuery.of(context).orientation == Orientation.portrait;
    final spacing =
        isPortrait ? UiSpacing.small : UiSpacing.xLarge; // 8 / 24

    if (_viewMode == _GridViewMode.list) {
      return ListView.builder(
        key: const PageStorageKey('works_list'),
        itemCount: works.length,
        itemBuilder: (context, index) => EnhancedWorkCard(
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

    return MasonryGridView.count(
      key: PageStorageKey('works_grid_$_viewMode'),
      crossAxisCount: crossAxisCount,
      mainAxisSpacing: spacing,
      crossAxisSpacing: spacing,
      padding: EdgeInsets.fromLTRB(
        spacing, UiSpacing.xSmall, spacing, UiSpacing.xLarge),
      itemCount: works.length,
      itemBuilder: (context, index) => EnhancedWorkCard(
        work: works[index],
        size: cardSize,
        onTap: () => _openDetail(context, works[index]),
      ),
    );
  }

  Widget _buildOnlineBody() {
    // M12 在线封面墙（游客可浏览；断网错误态不崩溃）。
    return const OnlineWorksScreen();
  }

  void _openDetail(BuildContext context, Work work) {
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
        title: const Text('本地音频识别规则'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('推荐结构（任意层级可嵌套）：',
                  style: TextStyle(fontWeight: FontWeight.w600,
                      color: scheme.primary, fontSize: 14)),
              Container(
                margin: const EdgeInsets.symmetric(vertical: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  '扫描根/\n'
                  '  ├ RJ123456 作品标题/          ← 文件夹带 RJ 号\n'
                  '  │   ├ 01_track.mp3\n'
                  '  │   ├ cover.jpg               ← 封面（可选）\n'
                  '  │   └ track.lrc / track.srt   ← 歌词/字幕（可选）\n'
                  '  └ 非 RJ 文件夹/               ← 无 RJ 也能入库\n'
                  '      └ song.mp3（文件夹名作标题）',
                  style: TextStyle(fontSize: 12, height: 1.6, fontFamily: 'monospace'),
                ),
              ),
              const SizedBox(height: 8),
              const Text('带 RJ 号文件夹：自动识别并拉取社团/CV/封面/评论。', style: TextStyle(fontSize: 13)),
              const SizedBox(height: 4),
              const Text('无 RJ 的音频/文件夹：以文件夹名或文件名作标题入本地库，标注「未识别 RJ」；'
                  '打开作品后可点「填写 RJ」手动补录，补录后同样能拉取网络元数据。', style: TextStyle(fontSize: 13)),
              const SizedBox(height: 8),
              const Text('支持音频格式：mp3 / m4a / flac / wav / ogg / opus / aac / wma', style: TextStyle(fontSize: 13)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('知道了')),
        ],
      ),
    );
  }

  void _goToSettings() {
    // 直接打开扫描根目录选择（免切 Tab，更短路径）。
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => const FolderPickerScreen(),
      ),
    );
  }

  /// 随机播放全部作品音轨（M3 简化入口；播放列表管理 M4 引入）。
  Future<void> _playAll(BuildContext context, Work firstWork) async {
    final library = context.read<LibraryProvider>();
    final audio = context.read<AudioPlayerProvider>();

    final tracks = <AudioTrack>[];
    for (final work in library.works) {
      final nodes = await library.nodesOf(work);
      tracks.addAll(tracksOf(work, nodes));
    }
    if (tracks.isEmpty) return;
    tracks.shuffle();
    await audio.playTracks(tracks);
  }

  /// 筛选弹层：社团/CV/标签（独立入口，2026-09-02 用户需求）。
  Future<void> _showFilterSheet(
      BuildContext context, LibraryProvider library) async {
    // 预热网络元数据（筛选用社团/CV/标签含网络回填值）。
    await library.warmNetMetas();

    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            // 候选值聚合（本地字段 + 网络回填）。
            final circles = <String>{};
            final vas = <String>{};
            final tags = <String>{};
            for (final w in library.works) {
              if (w.circleName != null) circles.add(w.circleName!);
              final meta = library.netMetaOf(w);
              if (meta?.netCircle != null) circles.add(meta!.netCircle!);
              vas.addAll(w.vasNames);
              vas.addAll(meta?.netVas ?? const []);
              tags.addAll(w.tags);
              tags.addAll(meta?.netTags ?? const []);
            }
            final sortedCircles = circles.toList()..sort();
            final sortedVas = vas.toList()..sort();
            final sortedTags = tags.toList()..sort();

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.75,
              builder: (_, __) => Padding(
                padding: const EdgeInsets.all(UiSpacing.large),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text('筛选',
                            style: Theme.of(sheetContext)
                                .textTheme
                                .titleMedium),
                        const Spacer(),
                        TextButton(
                          onPressed: () {
                            library.clearFilters();
                            setSheetState(() {});
                          },
                          child: const Text('清除'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          child: const Text('完成'),
                        ),
                      ],
                    ),
                    Expanded(
                      child: ListView(
                        children: [
                          Text('社团（${sortedCircles.length}）',
                              style: Theme.of(sheetContext)
                                  .textTheme
                                  .titleSmall),
                          if (library.filterCircle != null)
                            ActionChip(
                              label: Text(
                                  '已选：${library.filterCircle}'),
                              onPressed: () {
                                library.setFilterCircle(null);
                                setSheetState(() {});
                              },
                            ),
                          SizedBox(
                            height: 160,
                            child: ListView(
                              children: [
                                for (final c in sortedCircles.take(50))
                                  ListTile(
                                    dense: true,
                                    title: Text(c, maxLines: 1),
                                    trailing: library.filterCircle == c
                                        ? Icon(Icons.check,
                                            color: scheme.primary)
                                        : null,
                                    onTap: () {
                                      library.setFilterCircle(
                                          library.filterCircle == c
                                              ? null
                                              : c);
                                      setSheetState(() {});
                                    },
                                  ),
                              ],
                            ),
                          ),
                          const Divider(),
                          Text('CV（${sortedVas.length}）',
                              style: Theme.of(sheetContext)
                                  .textTheme
                                  .titleSmall),
                          SizedBox(
                            height: 160,
                            child: ListView(
                              children: [
                                for (final v in sortedVas.take(50))
                                  ListTile(
                                    dense: true,
                                    title: Text(v, maxLines: 1),
                                    trailing: library.filterVas == v
                                        ? Icon(Icons.check,
                                            color: scheme.primary)
                                        : null,
                                    onTap: () {
                                      library.setFilterVas(
                                          library.filterVas == v
                                              ? null
                                              : v);
                                      setSheetState(() {});
                                    },
                                  ),
                              ],
                            ),
                          ),
                          const Divider(),
                          Text('标签（${sortedTags.length}）',
                              style: Theme.of(sheetContext)
                                  .textTheme
                                  .titleSmall),
                          Wrap(
                            spacing: UiSpacing.small,
                            runSpacing: UiSpacing.xSmall,
                            children: [
                              for (final t in sortedTags.take(80))
                                FilterChip(
                                  label: Text(t),
                                  selected:
                                      library.filterTags.contains(t),
                                  onSelected: (_) {
                                    library.toggleFilterTag(t);
                                    setSheetState(() {});
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: UiSpacing.large),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _ToolbarIcon extends StatelessWidget {
  const _ToolbarIcon({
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
      color: selected ? scheme.primary : scheme.onSurfaceVariant,
      onPressed: onTap,
    );
  }
}
