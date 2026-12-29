import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../models/subtitle_entry.dart';
import '../providers/subtitle_library_provider.dart';
import '../utils/ui_tokens.dart';
import '../widgets/library_visuals.dart';
import 'subtitle_library_dialogs.dart';

/// 字幕库（T-H10 完整版）：中央库 + 音轨同目录的合并视图。
///
/// 原先这个 Tab 只有 123 行——列出已关联字幕的音轨，仅此。现在覆盖清单
/// 要求的：层级浏览、搜索、四种导入、多选删除、改名、移动、预览、
/// 加载为字幕、改保存目录、使用指引。
///
/// 操作与对话框在 `subtitle_library_dialogs.dart`，本文件只管列表与选择状态。
class SubtitleLibraryTab extends StatefulWidget {
  const SubtitleLibraryTab({super.key});

  @override
  State<SubtitleLibraryTab> createState() => _SubtitleLibraryTabState();
}

class _SubtitleLibraryTabState extends State<SubtitleLibraryTab> {
  final TextEditingController _search = TextEditingController();

  /// 多选模式（键 = 条目路径）；null = 未进入选择模式。
  Set<String>? _selectedPaths;

  @override
  void initState() {
    super.initState();
    // 等一帧再刷新：库连接是异步打开的，太早取会拿到 null 而少掉同目录那一源。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<SubtitleLibraryProvider>().refresh();
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool get _selecting => _selectedPaths != null;

  @override
  Widget build(BuildContext context) {
    final library = context.watch<SubtitleLibraryProvider>();
    return Column(
      children: [
        _topBar(context, library),
        if (library.repairingMatches)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LinearProgressIndicator(),
                const SizedBox(height: 6),
                Text(
                  '正在自动对齐已导入歌词 · 已检查 ${library.repairedMatchCount} 份',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        if (library.busy || library.progress != null)
          _taskProgress(context, library),
        if (!library.busy && library.jobs.any((j) => j['state'] != 'completed'))
          _recoverTasks(context, library),
        if (library.hasError) _errorBanner(context, library),
        if (!library.searching && library.folder.isNotEmpty)
          _breadcrumb(context, library),
        Expanded(
          child: RefreshIndicator(
            onRefresh: library.refresh,
            child: _body(context, library),
          ),
        ),
        if (_selecting) _selectionBar(context, library),
      ],
    );
  }

  // ---- 顶部 ----

  Widget _topBar(BuildContext context, SubtitleLibraryProvider library) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        UiSpacing.medium,
        UiSpacing.small,
        UiSpacing.small,
        UiSpacing.xSmall,
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _search,
              onChanged: library.setKeyword,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: '搜索字幕（跨全部目录）',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: library.searching
                    ? IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          _search.clear();
                          library.setKeyword('');
                        },
                      )
                    : null,
              ),
            ),
          ),
          IconButton(
            tooltip: '导入字幕',
            icon: const Icon(Icons.add),
            onPressed: () => showImportSheet(context, library),
          ),
          IconButton(
            tooltip: '更多',
            icon: const Icon(Icons.more_vert),
            onPressed: () => showLibraryMenu(
              context,
              library,
              onSelectMode: (on) =>
                  setState(() => _selectedPaths = on ? {} : null),
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorBanner(BuildContext context, SubtitleLibraryProvider library) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          UiSpacing.medium,
          UiSpacing.small,
          UiSpacing.xSmall,
          UiSpacing.small,
        ),
        child: Row(
          children: [
            Icon(Icons.error_outline, size: 18, color: scheme.onErrorContainer),
            const SizedBox(width: UiSpacing.small),
            Expanded(
              child: Text(
                library.error!,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close, size: 18),
              onPressed: library.clearError,
            ),
          ],
        ),
      ),
    );
  }

  Widget _breadcrumb(BuildContext context, SubtitleLibraryProvider library) {
    final scheme = Theme.of(context).colorScheme;
    final segments = library.folder.split('/');
    return SizedBox(
      height: 36,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: UiSpacing.small),
        children: [
          TextButton(
            onPressed: library.goRoot,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: const Text('字幕库'),
          ),
          for (var i = 0; i < segments.length; i++)
            Row(
              children: [
                Icon(Icons.chevron_right, size: 16, color: scheme.outline),
                TextButton(
                  onPressed: () =>
                      library.enterFolder(segments.take(i + 1).join('/')),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  child: Text(segments[i]),
                ),
              ],
            ),
        ],
      ),
    );
  }

  // ---- 主体 ----

  Widget _body(BuildContext context, SubtitleLibraryProvider library) {
    if (library.loading) {
      // 用 ListView 而不是 Center：RefreshIndicator 要求子项可滚，
      // 包成 Center 的话这个状态正好刷不动（而它恰恰是最想刷的一次）。
      return ListView(
        children: [
          const SizedBox(height: 120),
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: UiSpacing.large),
          Center(
            child: Text('读取中', style: Theme.of(context).textTheme.bodySmall),
          ),
        ],
      );
    }
    if (library.isEmpty) return _emptyGuide(context, library);
    if (library.searching) return _searchResults(context, library);
    return _hierarchy(context, library);
  }

  /// 空库时把「怎么往里加字幕」说清楚——只留一句"暂无"等于没指引。
  Widget _emptyGuide(BuildContext context, SubtitleLibraryProvider library) {
    return LibraryEmptyState(
      icon: Icons.subtitles_outlined,
      title: '给声音添上文字',
      message: '导入歌词或字幕，即可自动匹配在线与本地作品。支持多个 ZIP、作品合集和嵌套压缩包。',
      action: FilledButton.icon(
        onPressed: () => showImportSheet(context, library),
        icon: const Icon(Icons.add_rounded),
        label: const Text('导入字幕'),
      ),
    );
  }

  Widget _searchResults(BuildContext context, SubtitleLibraryProvider library) {
    final matches = library.visibleEntries;
    if (matches.isEmpty) {
      return ListView(
        children: [
          Padding(
            padding: const EdgeInsets.all(UiSpacing.xLarge),
            child: Text(
              '没有匹配「${library.keyword}」的字幕',
              style: Theme.of(context).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      );
    }
    return ListView.builder(
      itemCount: matches.length + (library.hasMore ? 1 : 0),
      itemBuilder: (context, index) => index == matches.length
          ? TextButton(onPressed: library.loadMore, child: const Text('加载更多'))
          : _entryTile(context, library, matches[index], showPath: true),
    );
  }

  Widget _hierarchy(BuildContext context, SubtitleLibraryProvider library) {
    final folders = library.subFolders;
    final own = library.libraryVisible;
    final sidecar = library.sidecarVisible;
    if (folders.isEmpty && own.isEmpty && sidecar.isEmpty) {
      return ListView(
        children: [
          Padding(
            padding: const EdgeInsets.all(UiSpacing.xLarge),
            child: Text(
              '这一层没有内容',
              style: Theme.of(context).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      );
    }
    final count =
        folders.length +
        own.length +
        sidecar.length +
        (sidecar.isNotEmpty ? 1 : 0) +
        (library.hasMore ? 1 : 0);
    return ListView.builder(
      itemCount: count,
      itemBuilder: (context, index) {
        if (index < folders.length) {
          final folder = folders[index];
          return ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(p.basename(folder)),
            subtitle: Text('${library.folderCount(folder)} 条'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => library.enterFolder(folder),
          );
        }
        index -= folders.length;
        if (index < own.length) return _entryTile(context, library, own[index]);
        index -= own.length;
        if (sidecar.isNotEmpty) {
          if (index == 0) return _sectionLabel(context, '音轨同目录（只索引）');
          index--;
          if (index < sidecar.length) {
            return _entryTile(context, library, sidecar[index], showPath: true);
          }
        }
        return TextButton(
          onPressed: library.loadMore,
          child: const Text('加载更多字幕'),
        );
      },
    );
  }

  Widget _taskProgress(BuildContext context, SubtitleLibraryProvider library) {
    final progress = library.progress;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(UiRadii.list),
      child: Padding(
        padding: const EdgeInsets.all(UiSpacing.large),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (library.busy) const LinearProgressIndicator(),
            Text(
              progress?.summary ?? '准备导入…',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            if (progress?.current.isNotEmpty == true)
              Text(
                progress!.current,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            if (progress?.message != null)
              Text(
                progress!.message!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    library.busy
                        ? '可切换应用，导入会在通知栏继续；已完成部分持续保存'
                        : switch (progress?.state) {
                            'paused' => '任务已暂停，可继续',
                            'partial' => '部分完成，可查看并重试',
                            'interrupted' => '任务中断，已完成内容保留，可继续',
                            'failed' => '任务失败，原有索引保留',
                            _ => '任务已完成',
                          },
                  ),
                ),
                if (library.busy)
                  TextButton(
                    onPressed: library.pauseImport,
                    child: const Text('暂停'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _recoverTasks(BuildContext context, SubtitleLibraryProvider library) {
    final tasks = library.jobs.where((j) => j['state'] != 'completed').toList();
    return ExpansionTile(
      key: const PageStorageKey('subtitle-recovery-tasks'),
      title: Text('可恢复任务 · ${tasks.length}'),
      children: [
        for (final task in tasks)
          ListTile(
            title: Text(
              '已保存 ${task['imported']} 条 · ${switch (task['state']) {
                'paused' => '已暂停',
                'partial' => '部分完成',
                _ => '待恢复',
              }}',
            ),
            subtitle: Text(
              '${task['detail'] ?? '上次任务中断，已导入部分保留'}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: TextButton(
              onPressed: () => library.resumeJob(task),
              child: const Text('继续'),
            ),
          ),
      ],
    );
  }

  Widget _sectionLabel(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        UiSpacing.medium,
        UiSpacing.large,
        UiSpacing.medium,
        UiSpacing.xSmall,
      ),
      child: Text(text, style: Theme.of(context).textTheme.labelMedium),
    );
  }

  // ---- 条目行 ----

  Widget _entryTile(
    BuildContext context,
    SubtitleLibraryProvider library,
    SubtitleEntry entry, {
    bool showPath = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final selectable = _selectedPaths != null;
    final checked = _selectedPaths?.contains(entry.path) ?? false;
    final fromLibrary = entry.source == SubtitleSource.library;

    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.only(
        left: selectable ? UiSpacing.small : UiSpacing.medium,
      ),
      leading: selectable
          ? Checkbox(
              value: checked,
              onChanged: (v) => _toggleSelect(entry, v ?? false),
            )
          : Icon(
              entry.extension == '.lrc'
                  ? Icons.lyrics_outlined
                  : Icons.subtitles_outlined,
              size: 20,
              color: fromLibrary ? scheme.tertiary : scheme.outline,
            ),
      title: Text(entry.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        _describeWhere(entry, showPath: showPath),
        style: Theme.of(context).textTheme.bodySmall,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: selectable
          ? null
          : IconButton(
              icon: const Icon(Icons.more_vert, size: 20),
              onPressed: () => showEntryMenu(
                context,
                library,
                entry,
                onChanged: () => setState(() {}),
              ),
            ),
      onTap: selectable
          ? () => _toggleSelect(entry, !checked)
          : () => openSubtitlePreview(context, entry),
    );
  }

  void _toggleSelect(SubtitleEntry entry, bool value) {
    setState(() {
      if (value) {
        _selectedPaths?.add(entry.path);
      } else {
        _selectedPaths?.remove(entry.path);
      }
    });
  }

  String _describeWhere(SubtitleEntry entry, {required bool showPath}) {
    final size = _humanSize(entry.sizeBytes);
    if (entry.source == SubtitleSource.sidecar) {
      final dir = entry.directory;
      return '同目录 · ${dir.isEmpty ? '未知位置' : p.basename(dir)} · $size';
    }
    final dir = entry.directory;
    if (dir.isEmpty) return '库根 · $size';
    return showPath ? '$dir · $size' : '${p.basename(dir)} · $size';
  }

  // ---- 多选底栏 ----

  Widget _selectionBar(BuildContext context, SubtitleLibraryProvider library) {
    final targets = library.selectedIn(_selectedPaths ?? const {});
    final deletable = targets
        .where((e) => e.source == SubtitleSource.library)
        .toList();
    final skipped = targets.length - deletable.length;
    return Material(
      elevation: 3,
      child: SafeArea(
        child: Row(
          children: [
            const SizedBox(width: UiSpacing.medium),
            Text(
              '已选 ${targets.length} 条',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const Spacer(),
            TextButton(
              onPressed: () => setState(() => _selectedPaths = null),
              child: const Text('取消'),
            ),
            FilledButton.tonal(
              onPressed: deletable.isEmpty
                  ? null
                  : () => _confirmDelete(
                      library,
                      deletable,
                      notDeletable: skipped,
                    ),
              child: Text('删除 ${deletable.length} 条'),
            ),
            const SizedBox(width: UiSpacing.small),
          ],
        ),
      ),
    );
  }

  /// 用 State.context（不是传进来的 BuildContext）：跨 await 之后
  /// 只有 `mounted` 能证明这页还在，lint 也认这种写法。
  Future<void> _confirmDelete(
    SubtitleLibraryProvider library,
    List<SubtitleEntry> targets, {
    int notDeletable = 0,
  }) async {
    final extra = notDeletable > 0
        ? '\n另有 $notDeletable 条在音轨同目录里，不会被删（那是你音频目录中的真实文件）。'
        : '';
    final ok = await confirmDestructive(
      context,
      title: '删除 ${targets.length} 条字幕',
      body: '真删字幕库目录里的文件，删完不可恢复。$extra',
    );
    if (!ok || !mounted) return;
    final removed = await library.deleteMany(targets);
    if (!mounted) return;
    setState(() => _selectedPaths = null);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('已删除 $removed 条')));
  }
}

String _humanSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}
