import 'dart:io';

import 'package:flutter/material.dart';
import '../widgets/privacy_cover_blur.dart';
import 'package:provider/provider.dart';

import '../models/work.dart';
import '../providers/library_provider.dart';
import '../providers/playlist_provider.dart';
import '../utils/ui_tokens.dart';
import 'audio_player_screen.dart';

String _formatDuration(int seconds) {
  final m = seconds ~/ 60;
  final s = seconds % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// 播放列表管理（M7，PRD §5.8：创建/删除/详情/拖拽排序/整体播放）。
class PlaylistsScreen extends StatefulWidget {
  const PlaylistsScreen({super.key});

  @override
  State<PlaylistsScreen> createState() => _PlaylistsScreenState();
}

class _PlaylistsScreenState extends State<PlaylistsScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<PlaylistProvider>().refresh();
    });
  }

  /// 创建弹窗：双段「新建 / 链接导入」；名称两种模式都要填。
  Future<void> _showCreateDialog() async {
    final messenger = ScaffoldMessenger.of(context);
    final playlist = context.read<PlaylistProvider>();
    final library = context.read<LibraryProvider>();
    await playlist.refresh();
    if (!mounted) return;

    var mode = 0; // 0 新建 / 1 链接导入。
    final nameController = TextEditingController();
    final descController = TextEditingController();
    final linkController = TextEditingController();
    String? errorText;
    var busy = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('新建播放列表'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('新建')),
                  ButtonSegment(value: 1, label: Text('链接导入')),
                ],
                selected: {mode},
                onSelectionChanged: (selection) =>
                    setDialogState(() => mode = selection.first),
              ),
              const SizedBox(height: UiSpacing.medium),
              TextField(
                controller: nameController,
                decoration: InputDecoration(
                  labelText: '名称',
                  counterText: '',
                  errorText: errorText,
                ),
                maxLength: 50,
                onChanged: (_) {
                  if (errorText != null) setDialogState(() => errorText = null);
                },
              ),
              if (mode == 0) ...[
                const SizedBox(height: UiSpacing.medium),
                TextField(
                  controller: descController,
                  decoration: const InputDecoration(
                    labelText: '描述（可选）',
                    counterText: '',
                  ),
                  maxLength: 200,
                ),
              ] else ...[
                const SizedBox(height: UiSpacing.medium),
                TextField(
                  controller: linkController,
                  decoration: const InputDecoration(
                    labelText: '粘贴分享文本',
                    hintText: '支持任意含 RJ 号的文本（自动提取）',
                    counterText: '',
                  ),
                  maxLines: 4,
                  maxLength: 2000,
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final error = playlist.nameError(nameController.text);
                      if (error != null) {
                        setDialogState(() => errorText = error);
                        return;
                      }
                      final name = nameController.text.trim();
                      if (mode == 0) {
                        setDialogState(() => busy = true);
                        final created = await playlist.create(
                          name,
                          description: descController.text,
                        );
                        if (dialogContext.mounted) {
                          Navigator.of(dialogContext).pop();
                        }
                        if (created == null) {
                          messenger.showSnackBar(
                            const SnackBar(content: Text('创建失败：名称不可用')),
                          );
                        }
                        return;
                      }
                      // 链接导入：正则提取 RJ 号 → 匹配本地作品 → 批量加歌。
                      final rjCodes =
                          RegExp(r'(RJ|BJ|VJ)(\d{6,8})', caseSensitive: false)
                              .allMatches(linkController.text)
                              .map(
                                (m) =>
                                    '${m.group(1)!.toUpperCase()}${m.group(2)}',
                              )
                              .toSet();
                      if (rjCodes.isEmpty) {
                        setDialogState(() => errorText = null);
                        messenger.showSnackBar(
                          const SnackBar(
                            content: Text('未从文本中识别到 RJ 号'),
                            duration: Duration(seconds: 2),
                          ),
                        );
                        return;
                      }
                      setDialogState(() => busy = true);
                      final created = await playlist.create(name);
                      if (dialogContext.mounted) {
                        Navigator.of(dialogContext).pop();
                      }
                      if (created == null) {
                        messenger.showSnackBar(
                          const SnackBar(content: Text('创建失败：名称不可用')),
                        );
                        return;
                      }
                      final found = <String>[];
                      final missing = <String>[];
                      var added = 0;
                      var skipped = 0;
                      for (final rj in rjCodes) {
                        final work = library.works
                            .where((w) => w.rjCode == rj)
                            .firstOrNull;
                        if (work == null) {
                          missing.add(rj);
                          continue;
                        }
                        found.add(rj);
                        final nodes = await library.nodesOf(work);
                        for (final node in nodes.where(
                          (n) => !n.isDirectory && n.filePath != null,
                        )) {
                          final ok = await playlist.addTrack(
                            created.id,
                            work,
                            node,
                          );
                          if (ok) {
                            added++;
                          } else {
                            skipped++;
                          }
                        }
                      }
                      messenger.showSnackBar(
                        SnackBar(
                          content: Text(
                            '导入完成：识别 ${rjCodes.length} 个 RJ，本地匹配 ${found.length} 个，'
                            '加入 $added 首，重复跳过 $skipped 首，本地未找到 ${missing.length} 个',
                          ),
                          duration: const Duration(seconds: 4),
                        ),
                      );
                    },
              child: const Text('创建'),
            ),
          ],
        ),
      ),
    );
    nameController.dispose();
    descController.dispose();
    linkController.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playlists = context.watch<PlaylistProvider>().playlists;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('播放列表'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: '新建播放列表',
            onPressed: _showCreateDialog,
          ),
        ],
      ),
      body: playlists.isEmpty
          ? Center(
              child: Text(
                '暂无播放列表\n在作品详情页长按音轨加入',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            )
          : ListView.builder(
              itemCount: playlists.length,
              itemBuilder: (context, index) {
                final playlist = playlists[index];
                return ListTile(
                  leading: Icon(Icons.queue_music, color: scheme.primary),
                  title: Text(playlist.name),
                  subtitle: Text(
                    playlist.description?.isNotEmpty == true
                        ? '${playlist.description} · ${playlist.itemCount} 首'
                        : '${playlist.itemCount} 首',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _confirmDelete(playlist),
                  ),
                  onTap: () async {
                    final provider = context.read<PlaylistProvider>();
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (context) =>
                            PlaylistDetailScreen(playlist: playlist),
                      ),
                    );
                    await provider.refresh();
                  },
                );
              },
            ),
    );
  }

  Future<void> _confirmDelete(PlaylistInfo playlist) async {
    final provider = context.read<PlaylistProvider>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('删除播放列表'),
        content: Text(
          '将删除「${playlist.name}」以及其中的 ${playlist.itemCount} 条记录；'
          '不会删除本地音频文件。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await provider.remove(playlist.id);
    }
  }
}

/// 播放列表详情：音轨列表 / 拖拽排序 / 左滑移除 / 整体播放。
class PlaylistDetailScreen extends StatefulWidget {
  const PlaylistDetailScreen({super.key, required this.playlist});

  final PlaylistInfo playlist;

  @override
  State<PlaylistDetailScreen> createState() => _PlaylistDetailScreenState();
}

class _PlaylistDetailScreenState extends State<PlaylistDetailScreen> {
  List<PlaylistItem> _items = const [];
  bool _loading = true;

  int get _playlistId => widget.playlist.id;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final items = await context.read<PlaylistProvider>().itemsOf(_playlistId);
    if (mounted) {
      setState(() {
        _items = items;
        _loading = false;
      });
    }
  }

  Future<void> _play(int startIndex) async {
    final provider = context.read<PlaylistProvider>();
    final fromKeyboard = AudioPlayerScreen.keyboardActivation;
    final count = await provider.playAll(_playlistId, startIndex: startIndex);
    if (!mounted) return;
    if (count == 0) {
      final broken = _items.where((i) => !i.available).length;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            broken > 0
                ? '列表里没有可播放的音频，$broken 条已失效'
                : '列表里没有可播放的音频',
          ),
        ),
      );
      return;
    }
    if (_items.any((i) => !i.available)) {
      final broken = _items.where((i) => !i.available).length;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已播放 $count 首，跳过 $broken 条失效记录')),
      );
    }
    AudioPlayerScreen.open(
      Navigator.of(context),
      context: context,
      fromKeyboard: fromKeyboard,
    );
  }

  Future<void> _rename() async {
    final provider = context.read<PlaylistProvider>();
    final currentName = provider.playlists
        .where((p) => p.id == _playlistId)
        .map((p) => p.name)
        .firstOrNull;
    final controller = TextEditingController(text: currentName);
    String? errorText;
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('重命名播放列表'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 50,
            decoration: InputDecoration(
              labelText: '名称',
              counterText: '',
              errorText: errorText,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final error = provider.nameError(
                  controller.text,
                  excludeId: _playlistId,
                );
                if (error != null) {
                  setDialogState(() => errorText = error);
                  return;
                }
                Navigator.of(dialogContext).pop(controller.text);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (result == null) return;
    final ok = await provider.rename(_playlistId, result);
    if (!ok && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('重命名失败：名称不可用')));
    }
  }

  Future<void> _deletePlaylist() async {
    final provider = context.read<PlaylistProvider>();
    final name = provider.playlists
        .where((p) => p.id == _playlistId)
        .map((p) => p.name)
        .firstOrNull;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('删除播放列表'),
        content: Text(
          '将删除「${name ?? widget.playlist.name}」以及其中的 ${_items.length} 条记录；'
          '不会删除本地音频文件。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await provider.remove(_playlistId);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _removeWithUndo(PlaylistItem item) async {
    final provider = context.read<PlaylistProvider>();
    final snapshot = await provider.removeItemForUndo(item);
    if (!mounted) return;
    setState(() => _items = _items.where((i) => i.id != item.id).toList());
    await _load();
    if (snapshot == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text('已移除《${item.trackTitle}》'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () async {
            await provider.restoreItem(snapshot);
            await _load();
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final provider = context.watch<PlaylistProvider>();
    final info = provider.playlists
        .where((p) => p.id == _playlistId)
        .firstOrNull;
    final totalSeconds = _items.fold<int>(
      0,
      (sum, i) => sum + (i.durationSeconds ?? 0),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(info?.name ?? widget.playlist.name),
        actions: [
          IconButton(
            icon: const Icon(Icons.play_circle_outline),
            tooltip: '整体播放',
            onPressed: _items.isEmpty ? null : () => _play(0),
          ),
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'rename') _rename();
              if (value == 'delete') _deletePlaylist();
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'rename', child: Text('重命名')),
              PopupMenuItem(value: 'delete', child: Text('删除播放列表')),
            ],
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
          ? Center(
              child: Text(
                '列表为空，在作品详情页长按音轨加入',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: UiSpacing.medium,
                    vertical: UiSpacing.small,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${_items.length} 首 · 共 ${_formatDuration(totalSeconds)}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
                Expanded(
                  child: ReorderableListView.builder(
                    itemCount: _items.length,
                    onReorderItem: (oldIndex, newIndex) async {
                      final items = [..._items];
                      final item = items.removeAt(oldIndex);
                      items.insert(newIndex.clamp(0, items.length), item);
                      setState(() => _items = items);
                      await provider.reorder(_playlistId, items);
                    },
                    itemBuilder: (context, index) {
                      final item = _items[index];
                      final type = Theme.of(context).textTheme.bodySmall;
                      return Dismissible(
                        key: Key('pl_item_${item.id}'),
                        direction: DismissDirection.endToStart,
                        background: Container(
                          color: scheme.errorContainer,
                          alignment: Alignment.centerRight,
                          padding: const EdgeInsets.only(
                            right: UiSpacing.large,
                          ),
                          child: Icon(
                            Icons.delete_outline,
                            color: scheme.onErrorContainer,
                          ),
                        ),
                        onDismissed: (_) => _removeWithUndo(item),
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: UiSpacing.medium,
                          ),
                          enabled: item.available,
                          leading: _cover(item.coverPath),
                          title: Text(
                            item.trackTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: item.available
                                ? null
                                : TextStyle(color: scheme.onSurfaceVariant),
                          ),
                          subtitle: Text(
                            item.available
                                ? (item.workTitle ?? '')
                                : '${item.workTitle ?? ''} · 文件已移除',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type,
                          ),
                          trailing: ReorderableDragStartListener(
                            index: index,
                            child: Icon(
                              Icons.drag_handle,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          onTap: item.available
                              ? () => _play(index)
                              : () {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('文件已移除：${item.trackTitle}'),
                                    ),
                                  );
                                },
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }

  Widget _cover(String? path) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 48,
      height: 48,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(UiRadii.control),
        child: PrivacyCoverBlur(
          child: path != null
              ? Image.file(
                  File(path),
                  width: 48,
                  height: 48,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) =>
                      Icon(Icons.album, color: scheme.onSurfaceVariant),
                )
              : Icon(Icons.album, color: scheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

/// 长按音轨 → 选择播放列表对话框（本地详情页文件树入口）。
///
/// 打开时读出该曲已在哪些列表：已加入的行带对勾与绿色「已加入」，点一下
/// 即可移出；未加入的行点一下即加入，面板不关闭，可以连续操作多个列表。
Future<void> showAddToPlaylistDialog(
  BuildContext context,
  Work work,
  FileNode node,
) async {
  final provider = context.read<PlaylistProvider>();
  final trackKey = 'node_${node.id}';
  await provider.refresh();
  if (!context.mounted) return;

  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => _AddToPlaylistSheet(
      provider: provider,
      work: work,
      node: node,
      trackKey: trackKey,
    ),
  );
  await provider.refresh();
}

class _AddToPlaylistSheet extends StatefulWidget {
  const _AddToPlaylistSheet({
    required this.provider,
    required this.work,
    required this.node,
    required this.trackKey,
  });

  final PlaylistProvider provider;
  final Work work;
  final FileNode node;
  final String trackKey;

  @override
  State<_AddToPlaylistSheet> createState() => _AddToPlaylistSheetState();
}

class _AddToPlaylistSheetState extends State<_AddToPlaylistSheet> {
  Set<int> _memberOf = {};
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadMembership();
  }

  Future<void> _loadMembership() async {
    final ids = await widget.provider.playlistIdsForTrack(widget.trackKey);
    if (!mounted) return;
    setState(() {
      _memberOf = ids;
      _loading = false;
    });
  }

  Future<void> _toggle(PlaylistInfo playlist) async {
    if (_busy) return;
    final messenger = ScaffoldMessenger.of(context);
    final isMember = _memberOf.contains(playlist.id);
    setState(() => _busy = true);
    try {
      if (isMember) {
        await widget.provider.removeTrack(playlist.id, widget.trackKey);
        if (!mounted) return;
        setState(() => _memberOf = {..._memberOf}..remove(playlist.id));
        messenger.showSnackBar(
          SnackBar(
            content: Text('已从「${playlist.name}」移除'),
            duration: const Duration(seconds: 2),
          ),
        );
      } else {
        final added = await widget.provider.addTrack(
          playlist.id,
          widget.work,
          widget.node,
        );
        if (!mounted) return;
        setState(() => _memberOf = {..._memberOf, playlist.id});
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              added ? '已加入「${playlist.name}」' : '已在「${playlist.name}」中',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createAndAdd() async {
    final provider = widget.provider;
    final controller = TextEditingController();
    String? errorText;
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('新建播放列表'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 50,
            decoration: InputDecoration(
              labelText: '名称',
              counterText: '',
              errorText: errorText,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final error = provider.nameError(controller.text);
                if (error != null) {
                  setDialogState(() => errorText = error);
                  return;
                }
                Navigator.of(dialogContext).pop(controller.text);
              },
              child: const Text('创建并加入'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (name == null || !mounted) return;
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final created = await provider.create(name);
      if (created == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('创建失败：名称不可用')),
          );
        }
        return;
      }
      await provider.addTrack(created.id, widget.work, widget.node);
      if (!mounted) return;
      setState(() => _memberOf = {..._memberOf, created.id});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已创建并加入「${created.name}」'),
          duration: const Duration(seconds: 2),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.only(bottom: UiSpacing.medium),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: UiSpacing.large,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '加入播放列表',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _loading
                              ? '正在读取…'
                              : _memberOf.isEmpty
                              ? '尚未加入任何列表'
                              : '已加入 ${_memberOf.length} 个列表',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('完成'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: UiSpacing.small),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(UiSpacing.large),
                child: CircularProgressIndicator(),
              )
            else if (widget.provider.playlists.isEmpty)
              Padding(
                padding: const EdgeInsets.all(UiSpacing.large),
                child: Text(
                  '还没有播放列表，点下方「新建播放列表」创建',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: widget.provider.playlists.length,
                  itemBuilder: (context, index) {
                    final playlist = widget.provider.playlists[index];
                    final joined = _memberOf.contains(playlist.id);
                    return ListTile(
                      leading: Icon(
                        joined
                            ? Icons.check_circle
                            : Icons.playlist_add_circle_outlined,
                        color: joined ? Colors.green : scheme.primary,
                      ),
                      title: Text(playlist.name),
                      subtitle: Text('${playlist.itemCount} 首'),
                      trailing: joined
                          ? Text(
                              '已加入',
                              style: TextStyle(
                                color: Colors.green,
                                fontWeight: FontWeight.w600,
                              ),
                            )
                          : Text('加入', style: TextStyle(color: scheme.primary)),
                      onTap: _busy ? null : () => _toggle(playlist),
                    );
                  },
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: UiSpacing.large,
              ),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('新建播放列表'),
                  onPressed: _busy ? null : _createAndAdd,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
