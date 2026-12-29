import '../widgets/local_library_controls.dart';
import '../widgets/scan_notice.dart';
import '../widgets/storage_access_prompt.dart';
import 'package:flutter/material.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:provider/provider.dart';

import '../models/work.dart';
import '../providers/library_provider.dart';
import '../providers/ui_settings_provider.dart';
import '../utils/ui_tokens.dart';
import '../widgets/enhanced_work_card.dart';
import 'downloads_screen.dart';
import 'favorites_tab.dart';
import 'liked_tab.dart';
import 'history_tab.dart';
import 'server_playlists_tab.dart';
import 'status_tab.dart';
import 'subtitle_library_tab.dart';
import 'work_detail_screen.dart';
import 'folder_picker_screen.dart';
import '../providers/update_provider.dart';

/// 「我的」全部可配置 Tab 定义（索引即隐藏键，2026-09-03）。
const List<({String label, IconData icon})> _myTabDefs = [
  (label: '状态', icon: Icons.bookmark_outline),
  (label: '评价与进度', icon: Icons.cloud_outlined),
  (label: '喜欢', icon: Icons.favorite_outline),
  (label: '本地库', icon: Icons.folder_outlined),
  (label: '历史', icon: Icons.history),
  (label: '播放列表', icon: Icons.queue_music),
  (label: '字幕库', icon: Icons.subtitles_outlined),
  (label: '下载', icon: Icons.download_outlined),
];

/// 011：分组索引（原定义顺序与索引 0–7 不变；3=本地库归入「作品」组，
/// 主框架本地库快捷入口保持不变）。
const List<({String label, IconData icon, List<int> ids})> _myGroups = [
  (label: '收听', icon: Icons.headphones_outlined, ids: [2, 4, 5]),
  (label: '作品', icon: Icons.folder_outlined, ids: [0, 1, 3]),
  (label: '管理', icon: Icons.tune_outlined, ids: [6, 7]),
];

/// Tab3 我的页（2026-09-03：可配置 Tab 显示 + 状态/收藏/本地库视角）。
class MyScreen extends StatefulWidget {
  const MyScreen({super.key, this.onOpenSettings, this.onOpenLocal});
  final VoidCallback? onOpenLocal;

  /// 跳到主框架「设置」Tab。
  final VoidCallback? onOpenSettings;

  @override
  State<MyScreen> createState() => _MyScreenState();
}

class _MyScreenState extends State<MyScreen> with TickerProviderStateMixin {
  bool _shortcutsExpanded = false;

  /// 011：当前分组与每组记住的上次选择（原索引；会话内记忆）。
  int _group = 0;
  final Map<int, int> _lastSelectedByGroup = {};

  /// 受管 TabController：同组程序化选中与滑动记忆都走它。
  TabController? _tabController;
  int _currentGroup = -1;
  List<int> _currentIds = const [];

  /// 可见 ids 是否真的变化（长度相同但内容不同的重排也重建）。
  static bool _idsChanged(List<int> a, List<int> b) {
    if (a.length != b.length) return true;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return true;
    }
    return false;
  }

  void _syncController(int group, List<int> ids, int selected) {
    // selected 是原索引：先映射成面板下标。
    final paneIndex = ids.indexOf(selected);
    final target = paneIndex < 0 ? 0 : paneIndex;
    final old = _tabController;
    if (old == null ||
        old.length != ids.length ||
        _idsChanged(_currentIds, ids)) {
      // 可见 ids 实际变化（3→2→0→3 等）：重建 controller。
      // TickerProviderStateMixin 允许先后创建不同 length 的 controller；
      // 旧 controller 先摘除监听，延后一帧 dispose（动画可能仍在运行）。
      if (old != null) {
        old.removeListener(_onTabChanged);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (old != _tabController) old.dispose();
        });
      }
      _tabController = TabController(
        length: ids.length,
        vsync: this,
        initialIndex: target.clamp(0, ids.length - 1).toInt(),
      )..addListener(_onTabChanged);
    } else if (old.index != target && !old.indexIsChanging) {
      // 不在 build 期间同步赋 index：延迟到帧末再做程序化更新。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tabController == old && !old.indexIsChanging) {
          old.index = target;
        }
      });
    }
    _currentGroup = group;
    _currentIds = ids;
  }

  /// 全隐藏：摘除监听并延后释放旧 controller，清空当前 ids 防过期回调。
  void _teardownController() {
    final old = _tabController;
    if (old == null) return;
    _tabController = null;
    _currentGroup = -1;
    _currentIds = const [];
    old.removeListener(_onTabChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (old != _tabController) old.dispose();
    });
  }

  void _onTabChanged() {
    final c = _tabController;
    if (c == null || c.indexIsChanging || c.index >= _currentIds.length) {
      return;
    }
    // 落定后按当前可见 ids 映射回原索引记录（滑动/程序化切换同一路径）。
    _lastSelectedByGroup[_currentGroup] = _currentIds[c.index];
  }

  List<int> _visibleIdsOf(int g, Set<int> hidden) => [
    for (final i in _myGroups[g].ids)
      if (!hidden.contains(i)) i,
  ];

  /// 组内上次选择被隐藏 → 同组下一可见项（无则首个可见）。
  int _resolveSelected(int g, Set<int> hidden) {
    final ids = _visibleIdsOf(g, hidden);
    if (ids.isEmpty) return -1;
    final last = _lastSelectedByGroup[g];
    if (last != null && ids.contains(last)) return last;
    if (last != null) {
      final pos = _myGroups[g].ids.indexOf(last);
      for (var i = pos + 1; i < _myGroups[g].ids.length; i++) {
        final id = _myGroups[g].ids[i];
        if (!hidden.contains(id)) return id;
      }
    }
    return ids.first;
  }

  /// 当前组空 → 首个非空组；全隐藏返回 -1。
  int _effectiveGroup(Set<int> hidden) {
    if (_visibleIdsOf(_group, hidden).isNotEmpty) return _group;
    for (var g = 0; g < _myGroups.length; g++) {
      if (_visibleIdsOf(g, hidden).isNotEmpty) return g;
    }
    return -1;
  }

  @override
  void dispose() {
    _tabController?.dispose();
    super.dispose();
  }

  void _openTabSheet(BuildContext context) {
    final ui = context.read<UiSettingsProvider>();
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        // 局部刷新：监听 provider 变化。
        return ListenableBuilder(
          listenable: ui,
          builder: (_, __) {
            final hidden = ui.myTabsHidden;
            return SafeArea(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Padding(
                      padding: EdgeInsets.all(UiSpacing.small),
                      child: Text(
                        '显示哪些 Tab',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                    ),
                    // 011：本地库（索引 3）现为作品组真实页签，一并可配置。
                    for (var i = 0; i < _myTabDefs.length; i++)
                      SwitchListTile(
                        dense: true,
                        secondary: Icon(_myTabDefs[i].icon, size: 20),
                        title: Text(_myTabDefs[i].label),
                        value: !hidden.contains(i),
                        onChanged: (show) async {
                          // 至少保留一个可见 Tab。
                          if (!show && hidden.length >= _myTabDefs.length - 1) {
                            if (ctx.mounted) {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                const SnackBar(
                                  content: Text('至少保留一个 Tab'),
                                  duration: Duration(seconds: 2),
                                ),
                              );
                            }
                            return;
                          }
                          await ui.setMyTabHidden(i, !show);
                        },
                      ),
                    const SizedBox(height: UiSpacing.medium),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 011：全部入口面板——按组列出可见项 + 显示设置入口。
  void _openAllEntriesSheet(BuildContext context, Set<int> hidden) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Padding(
                  padding: EdgeInsets.all(UiSpacing.small),
                  child: Text(
                    '全部入口',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                  ),
                ),
                for (var g = 0; g < _myGroups.length; g++) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      UiSpacing.large,
                      UiSpacing.small,
                      UiSpacing.large,
                      0,
                    ),
                    child: Text(
                      _myGroups[g].label,
                      style: Theme.of(sheetContext).textTheme.labelSmall
                          ?.copyWith(
                            color: Theme.of(
                              sheetContext,
                            ).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ),
                  for (final id in _visibleIdsOf(g, hidden))
                    ListTile(
                      dense: true,
                      leading: Icon(_myGroups[g].icon, size: 18),
                      title: Text(_myTabDefs[id].label),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        final ids = _visibleIdsOf(g, hidden);
                        if (g == _group &&
                            _tabController != null &&
                            _tabController!.length == ids.length) {
                          // 同组：受管 controller 直接动画到位。
                          _lastSelectedByGroup[g] = id;
                          _tabController!.animateTo(ids.indexOf(id));
                          setState(() {});
                        } else {
                          setState(() {
                            _group = g;
                            _lastSelectedByGroup[g] = id;
                          });
                        }
                      },
                    ),
                ],
                const Divider(height: UiSpacing.medium),
                ListTile(
                  leading: const Icon(Icons.tune, size: 18),
                  title: const Text('显示设置'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _openTabSheet(context);
                  },
                ),
                const SizedBox(height: UiSpacing.small),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final uiSettings = context.watch<UiSettingsProvider>();
    final hidden = uiSettings.myTabsHidden;
    final group = _effectiveGroup(hidden);
    final allHidden = group < 0;
    final visibleIds = group >= 0 ? _visibleIdsOf(group, hidden) : <int>[];
    final selected = group >= 0 ? _resolveSelected(group, hidden) : -1;
    if (allHidden) {
      _teardownController();
    } else if (visibleIds.isNotEmpty) {
      _syncController(group, visibleIds, selected);
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('我的'),
        actions: [
          IconButton(
            tooltip: _shortcutsExpanded ? '收起快捷入口' : '展开快捷入口',
            onPressed: () =>
                setState(() => _shortcutsExpanded = !_shortcutsExpanded),
            icon: Icon(
              _shortcutsExpanded
                  ? Icons.unfold_less_rounded
                  : Icons.apps_rounded,
            ),
          ),
          IconButton(
            icon: const Icon(Icons.tune),
            tooltip: '显示 Tab',
            onPressed: () => _openTabSheet(context),
          ),
          if (widget.onOpenSettings != null)
            IconButton(
              icon: Badge(
                isLabelVisible: context.watch<UpdateProvider>().hasUpdate,
                child: const Icon(Icons.settings_outlined),
              ),
              tooltip: '设置',
              onPressed: widget.onOpenSettings,
            ),
        ],
      ),
      body: Column(
        children: [
          // 011：当前分组 + 全部入口。
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Wrap(
              spacing: UiSpacing.small,
              runSpacing: UiSpacing.xSmall,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (var g = 0; g < _myGroups.length; g++)
                  ChoiceChip(
                    label: Text(_myGroups[g].label),
                    selected: !allHidden && g == group,
                    onSelected: _visibleIdsOf(g, hidden).isNotEmpty
                        ? (_) => setState(() => _group = g)
                        : null,
                  ),
                ActionChip(
                  avatar: const Icon(Icons.apps_rounded, size: 16),
                  label: const Text('全部入口'),
                  onPressed: () => _openAllEntriesSheet(context, hidden),
                ),
              ],
            ),
          ),
          if (allHidden)
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.visibility_off_outlined,
                      size: 40,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: UiSpacing.medium),
                    const Text('所有入口都已隐藏'),
                    const SizedBox(height: UiSpacing.medium),
                    FilledButton.icon(
                      onPressed: () async {
                        for (var i = 0; i < _myTabDefs.length; i++) {
                          await uiSettings.setMyTabHidden(i, false);
                        }
                      },
                      icon: const Icon(Icons.restore_rounded, size: 18),
                      label: const Text('恢复默认显示'),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            if (_shortcutsExpanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Material(
                  color: Theme.of(context).colorScheme.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(20),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 16,
                    ),
                    child: Row(
                      children: [
                        _shortcut(
                          Icons.library_music_outlined,
                          '本地库',
                          widget.onOpenLocal,
                        ),
                        _shortcut(
                          Icons.subtitles_outlined,
                          '字幕导入',
                          () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => Scaffold(
                                appBar: AppBar(title: const Text('字幕库')),
                                body: const SubtitleLibraryTab(),
                              ),
                            ),
                          ),
                        ),
                        _shortcut(
                          Icons.download_outlined,
                          '下载',
                          () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const DownloadsScreen(),
                            ),
                          ),
                        ),
                        _shortcut(
                          Icons.history_rounded,
                          '历史',
                          () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => Scaffold(
                                appBar: AppBar(title: const Text('播放历史')),
                                body: const HistoryTab(),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            TabBar(
              controller: _tabController,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tabs: [
                for (final i in visibleIds)
                  Tab(
                    text: _myTabDefs[i].label,
                    height:
                        (MediaQuery.textScalerOf(context).scale(14) * 1.3 + 18)
                            .clamp(44, 64),
                  ),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  // 仅挂载当前分组的页面；keyed 保留各页签状态。
                  for (final i in visibleIds)
                    KeyedSubtree(
                      key: ValueKey('my-page-$i'),
                      child: _pageByIndex(i),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _shortcut(IconData icon, String label, VoidCallback? action) {
    final scheme = Theme.of(context).colorScheme;
    return Expanded(
      child: InkWell(
        onTap: action,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(UiRadii.list),
                ),
                child: Icon(icon, size: 22, color: scheme.onPrimaryContainer),
              ),
              const SizedBox(height: 10),
              SizedBox(
                height: MediaQuery.textScalerOf(context).scale(12) > 18
                    ? 56
                    : 18,
                child: Center(
                  child: Text(
                    label,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pageByIndex(int i) {
    switch (i) {
      case 0:
        return const StatusTab();
      case 1:
        return const FavoritesTab();
      case 2:
        return const LikedTab();
      case 3:
        return const _LocalLibraryView();
      case 4:
        return const HistoryTab();
      case 5:
        return const ServerPlaylistsTab();
      case 6:
        return const SubtitleLibraryTab();
      default:
        return const DownloadsScreen();
    }
  }
}

/// 本地库页：统一读取 LibraryProvider 的筛选/排序结果。
class _LocalLibraryView extends StatefulWidget {
  const _LocalLibraryView();

  @override
  State<_LocalLibraryView> createState() => _LocalLibraryViewState();
}

class _LocalLibraryViewState extends State<_LocalLibraryView> {
  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryProvider>();
    final allWorks = library.works;
    // 来源文件夹 = 该作品所属扫描根目录名（source_root 或按根推断）。
    final folders = library.sourceFolders;
    final works = library.visibleWorks;
    final unident = allWorks.where((w) => w.rjCode == null).toList();
    final scheme = Theme.of(context).colorScheme;
    final selectedFolder = library.filterSourceFolder;
    return Column(
      children: [
        // 200% 大字/矮视口：头部区块过高时头部自身滚动，不挤压网格也不溢出。
        Flexible(
          fit: FlexFit.loose,
          child: SingleChildScrollView(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    UiSpacing.medium,
                    UiSpacing.small,
                    UiSpacing.medium,
                    0,
                  ),
                  child: SegmentedButton<LocalIdentifiedFilter>(
                    segments: const [
                      ButtonSegment(
                        value: LocalIdentifiedFilter.all,
                        label: Text('全部'),
                      ),
                      ButtonSegment(
                        value: LocalIdentifiedFilter.identified,
                        label: Text('已识别'),
                      ),
                      ButtonSegment(
                        value: LocalIdentifiedFilter.unident,
                        label: Text('未识别'),
                      ),
                    ],
                    selected: {library.filterIdentified},
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                    ),
                    onSelectionChanged: (v) =>
                        library.setFilterIdentified(v.first),
                  ),
                ),
                // 来源文件夹标签筛选（2026-09-04）。
                if (folders.length > 1 || selectedFolder != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      UiSpacing.medium,
                      UiSpacing.xSmall,
                      UiSpacing.medium,
                      0,
                    ),
                    child: SizedBox(
                      height: 36,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: const Text(
                                '全部来源',
                                style: TextStyle(fontSize: 12),
                              ),
                              selected: selectedFolder == null,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  library.setFilterSourceFolder(null),
                            ),
                          ),
                          for (final f in folders)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                avatar: const Icon(
                                  Icons.folder_outlined,
                                  size: 14,
                                ),
                                label: Text(
                                  f,
                                  style: const TextStyle(fontSize: 12),
                                ),
                                selected: selectedFolder == f,
                                visualDensity: VisualDensity.compact,
                                onSelected: (_) =>
                                    library.setFilterSourceFolder(
                                      selectedFolder == f ? null : f,
                                    ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                const ScanNoticeCard(),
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
                          '${works.length} 个作品',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                      const LocalLibrarySortButton(),
                      const LocalLibraryFilterButton(),
                      if (library.hasActiveFilters)
                        TextButton(
                          onPressed: () => library.clearFilters(),
                          child: const Text('清除筛选'),
                        ),
                    ],
                  ),
                ),
                if (library.filterIdentified == LocalIdentifiedFilter.unident &&
                    unident.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      UiSpacing.medium,
                      UiSpacing.xSmall,
                      UiSpacing.medium,
                      0,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.help_outline,
                          size: 16,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '${unident.length} 个作品未识别 RJ',
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () => _openBulkRjSheet(context, unident),
                          icon: const Icon(Icons.edit_note, size: 16),
                          label: const Text('批量补录'),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: works.isEmpty
              ? Center(
                  child: allWorks.isNotEmpty && library.hasActiveFilters
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '当前筛选条件下暂无作品',
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                            TextButton(
                              onPressed: () => library.clearFilters(),
                              child: const Text('清除筛选'),
                            ),
                          ],
                        )
                      : Text(
                          allWorks.isEmpty
                              ? (library.scanning ? '正在扫描…' : '本地库为空')
                              : '该视角下暂无作品',
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                )
              : MasonryGridView.count(
                  key: const PageStorageKey('my_library_grid'),
                  crossAxisCount: 3,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  padding: const EdgeInsets.all(UiSpacing.medium),
                  itemCount: works.length,
                  itemBuilder: (context, index) => EnhancedWorkCard(
                    work: works[index],
                    size: WorkCardSize.compact,
                    onTap: () => _openDetail(context, works[index]),
                  ),
                ),
        ),
      ],
    );
  }

  /// 批量补录 RJ（未识别视角，2026-09-03）。
  void _openBulkRjSheet(BuildContext context, List<Work> unident) {
    final library = context.read<LibraryProvider>();
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final remaining = [...unident];
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            if (remaining.isEmpty) {
              return SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(UiSpacing.large),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.check_circle_outline, size: 40),
                      const SizedBox(height: UiSpacing.medium),
                      const Text('全部补录完成 🎉', style: TextStyle(fontSize: 16)),
                      const SizedBox(height: UiSpacing.small),
                      Text(
                        '未识别作品已全部标注 RJ',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }
            return SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(UiSpacing.small),
                    child: Text(
                      '补录 RJ 号（${remaining.length} 个未识别）',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: remaining.length,
                      itemBuilder: (context, i) => ListTile(
                        dense: true,
                        title: Text(
                          remaining[i].title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: const Text('填写后点 ➜'),
                        trailing: IconButton(
                          icon: const Icon(Icons.edit),
                          tooltip: '补 RJ',
                          onPressed: () async {
                            final norm = await _askRj(
                              context,
                              remaining[i].title,
                            );
                            if (norm == null) return;
                            final ok = await library.setWorkRjCode(
                              remaining[i].id,
                              norm,
                            );
                            if (!ctx.mounted) return;
                            if (ok) {
                              setSheetState(() => remaining.removeAt(i));
                            } else {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                const SnackBar(content: Text('保存失败')),
                              );
                            }
                          },
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(UiSpacing.small),
                    child: Text(
                      '提示：可直接输数字，如 416816 → RJ416816',
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// 询问单个 RJ 号，返回规范化值或 null（取消）。
  Future<String?> _askRj(BuildContext context, String title) async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('补录 RJ 号'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: UiSpacing.small),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'RJ416816 或 416816',
                helperText: 'RJ / BJ / VJ 前缀均可',
                border: OutlineInputBorder(),
              ),
              textCapitalization: TextCapitalization.characters,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result == null || result.isEmpty) return null;
    var norm = result.toUpperCase().replaceAll(RegExp(r'[\s\-—]'), '');
    // 纯数字自动补 RJ 前缀。
    if (RegExp(r'^\d+$').hasMatch(norm)) norm = 'RJ\$norm';
    if (!RegExp(r'^(RJ|BJ|VJ)\d+$').hasMatch(norm)) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('格式不对：应为 RJ/BJ/VJ + 数字'),
            duration: Duration(seconds: 3),
          ),
        );
      }
      return null;
    }
    return norm;
  }

  void _openDetail(BuildContext context, dynamic work) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => WorkDetailScreen(work: work),
      ),
    );
  }
}

/// Local recognition is directly reachable from the primary local library.
class LocalIdentificationScreen extends StatefulWidget {
  const LocalIdentificationScreen({super.key});
  @override
  State<LocalIdentificationScreen> createState() =>
      _LocalIdentificationScreenState();
}

class _LocalIdentificationScreenState extends State<LocalIdentificationScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final library = context.read<LibraryProvider>();
      if (library.filterIdentified != LocalIdentifiedFilter.unident) {
        library.setFilterIdentified(LocalIdentifiedFilter.unident);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryProvider>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('识别与整理'),
        actions: [
          IconButton(
            tooltip: '添加目录',
            icon: const Icon(Icons.create_new_folder_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const FolderPickerScreen(),
              ),
            ),
          ),
          IconButton(
            tooltip: '重新扫描',
            icon: const Icon(Icons.refresh),
            onPressed: library.scanning
                ? null
                : () => requestLibraryScan(context),
          ),
        ],
      ),
      body: Column(
        children: [
          ExpansionTile(
            title: Text('扫描根目录 · ${library.roots.length}'),
            children: [
              for (final root in library.roots)
                ListTile(
                  title: Text(root),
                  trailing: IconButton(
                    tooltip: '移除扫描根目录',
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: () => library.removeRoot(root),
                  ),
                ),
            ],
          ),
          if (library.scanning)
            ListTile(
              leading: const CircularProgressIndicator(),
              title: Text('正在扫描 · 已发现 ${library.scanningFound} 部'),
              trailing: TextButton(
                onPressed: library.cancelScan,
                child: const Text('取消'),
              ),
            ),
          const Expanded(child: _LocalLibraryView()),
        ],
      ),
    );
  }
}
