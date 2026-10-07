import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../models/subtitle_entry.dart';
import '../providers/subtitle_library_provider.dart';
import '../utils/ui_tokens.dart';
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
      padding: const EdgeInsets.fromLTRB(UiSpacing.medium, UiSpacing.small,
          UiSpacing.small, UiSpacing.xSmall),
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
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(UiRadii.control),
                ),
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
              onSelectMode: (on) => setState(() => _selectedPaths = on ? {} : null),
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorBanner(
      BuildContext context, SubtitleLibraryProvider library) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(UiSpacing.medium, UiSpacing.small,
            UiSpacing.xSmall, UiSpacing.small),
        child: Row(
          children: [
            Icon(Icons.error_outline,
                size: 18, color: scheme.onErrorContainer),
            const SizedBox(width: UiSpacing.small),
            Expanded(
              child: Text(
                library.error!,
                style: UiTextStyles.supporting
                    .copyWith(color: scheme.onErrorContainer),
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

  Widget _breadcrumb(
      BuildContext context, SubtitleLibraryProvider library) {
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
                padding: const EdgeInsets.symmetric(horizontal: 8)),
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
                      padding: const EdgeInsets.symmetric(horizontal: 6)),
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
          Center(child: Text('读取中', style: UiTextStyles.supporting)),
        ],
      );
    }
    if (library.isEmpty) return _emptyGuide(context, library);
    if (library.searching) return _searchResults(context, library);
    return _hierarchy(context, library);
  }

  /// 空库时把「怎么往里加字幕」说清楚——只留一句"暂无"等于没指引。
  Widget _emptyGuide(
      BuildContext context, SubtitleLibraryProvider library) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(UiSpacing.xLarge),
      children: [
        const SizedBox(height: 48),
        Icon(Icons.subtitles_outlined, size: 48, color: scheme.onSurfaceVariant),
        const SizedBox(height: UiSpacing.medium),
        Text('字幕库是空的',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: UiSpacing.small),
        Text(
          '点上方「+」导入：单个字幕文件、整个文件夹、ZIP 压缩包，或直接粘贴文本。\n\n'
          '也可以先去系统文件管理器往库目录里丢文件，回来下拉刷新——'
          '手工丢进去的一样收得到。',
          style: UiTextStyles.supporting
              .copyWith(color: scheme.onSurfaceVariant),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: UiSpacing.large),
        Center(
          child: FilledButton.tonalIcon(
            onPressed: () => showImportSheet(context, library),
            icon: const Icon(Icons.add),
            label: const Text('导入字幕'),
          ),
        ),
        Center(
          child: TextButton(
            onPressed: () => showLibraryGuide(context),
            child: const Text('看使用指引'),
          ),
        ),
      ],
    );
  }

  Widget _searchResults(
      BuildContext context, SubtitleLibraryProvider library) {
    final matches = library.visibleEntries;
    if (matches.isEmpty) {
      return ListView(
        children: [
          Padding(
            padding: const EdgeInsets.all(UiSpacing.xLarge),
            child: Text(
              '没有匹配「${library.keyword}」的字幕',
              style: UiTextStyles.supporting
                  .copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      );
    }
    return ListView.builder(
      itemCount: matches.length,
      itemBuilder: (context, index) =>
          _entryTile(context, library, matches[index], showPath: true),
    );
  }

  Widget _hierarchy(
      BuildContext context, SubtitleLibraryProvider library) {
    final folders = library.subFolders;
    final own = library.libraryVisible;
    final sidecar = library.sidecarVisible;
    if (folders.isEmpty && own.isEmpty && sidecar.isEmpty) {
      return ListView(
        children: [
          Padding(
            padding: const EdgeInsets.all(UiSpacing.xLarge),
            child: Text('这一层没有内容',
                style: UiTextStyles.supporting
                    .copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                textAlign: TextAlign.center),
          ),
        ],
      );
    }
    return ListView(
      children: [
        for (final folder in folders)
          ListTile(
            dense: true,
            leading: const Icon(Icons.folder_outlined),
            title: Text(p.basename(folder)),
            subtitle: Text('${library.entriesInFolder(folder).length} 条',
                style: UiTextStyles.supporting),
            trailing: Icon(Icons.chevron_right,
                size: 18, color: Theme.of(context).colorScheme.outline),
            onTap: () => library.enterFolder(folder),
          ),
        for (final entry in own) _entryTile(context, library, entry),
        if (sidecar.isNotEmpty)
          _sectionLabel(context, '音轨同目录（只索引，不改动你的音频目录）'),
        for (final entry in sidecar)
          _entryTile(context, library, entry, showPath: true),
      ],
    );
  }

  Widget _sectionLabel(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(UiSpacing.medium, UiSpacing.large,
          UiSpacing.medium, UiSpacing.xSmall),
      child: Text(
        text,
        style: UiTextStyles.filterChipLabel.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            letterSpacing: 0.5),
      ),
    );
  }

  // ---- 条目行 ----

  Widget _entryTile(BuildContext context, SubtitleLibraryProvider library,
      SubtitleEntry entry, {bool showPath = false}) {
    final scheme = Theme.of(context).colorScheme;
    final selectable = _selectedPaths != null;
    final checked = _selectedPaths?.contains(entry.path) ?? false;
    final fromLibrary = entry.source == SubtitleSource.library;

    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.only(
          left: selectable ? UiSpacing.small : UiSpacing.medium),
      leading: selectable
          ? Checkbox(
              value: checked,
              onChanged: (v) => _toggleSelect(entry, v ?? false),
            )
          : Icon(
              entry.extension == '.lrc' ? Icons.lyrics_outlined : Icons.subtitles_outlined,
              size: 20,
              color: fromLibrary ? scheme.tertiary : scheme.outline,
            ),
      title:
          Text(entry.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(_describeWhere(entry, showPath: showPath),
          style: UiTextStyles.supporting,
          maxLines: 1,
          overflow: TextOverflow.ellipsis),
      trailing: selectable
          ? null
          : IconButton(
              icon: const Icon(Icons.more_vert, size: 20),
              onPressed: () => showEntryMenu(context, library, entry,
                  onChanged: () => setState(() {})),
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

  Widget _selectionBar(
      BuildContext context, SubtitleLibraryProvider library) {
    final targets = library.selectedIn(_selectedPaths ?? const {});
    final deletable =
        targets.where((e) => e.source == SubtitleSource.library).toList();
    final skipped = targets.length - deletable.length;
    return Material(
      elevation: 3,
      child: SafeArea(
        child: Row(
          children: [
            const SizedBox(width: UiSpacing.medium),
            Text('已选 ${targets.length} 条', style: UiTextStyles.supporting),
            const Spacer(),
            TextButton(
              onPressed: () => setState(() => _selectedPaths = null),
              child: const Text('取消'),
            ),
            FilledButton.tonal(
              onPressed: deletable.isEmpty
                  ? null
                  : () => _confirmDelete(library, deletable,
                      notDeletable: skipped),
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
  Future<void> _confirmDelete(SubtitleLibraryProvider library,
      List<SubtitleEntry> targets,
      {int notDeletable = 0}) async {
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
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('已删除 $removed 条')));
  }
}

String _humanSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}
