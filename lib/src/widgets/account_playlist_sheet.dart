import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/mirror_provider.dart';
import '../utils/playlist_display.dart';

Future<bool> showAccountPlaylistSheet(
  BuildContext context, {
  required String workId,
  required String workTitle,
  int? serverWorkId,
}) async {
  if (!context.read<MirrorProvider>().hasAnyLogin) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('请先在「我的 → 设置 → 服务器与账号」登录')));
    return false;
  }
  return await showModalBottomSheet<bool>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (_) => _PlaylistSheet(workId, workTitle, serverWorkId),
      ) ??
      false;
}

class _PlaylistSheet extends StatefulWidget {
  const _PlaylistSheet(this.workId, this.title, this.serverId);
  final String workId, title;
  final int? serverId;
  @override
  State<_PlaylistSheet> createState() => _PlaylistSheetState();
}

class _PlaylistSheetState extends State<_PlaylistSheet> {
  List<Map<String, dynamic>> _items = [];
  bool _loading = true, _added = false;
  String? _error, _busy;
  final Set<String> _addedIds = {};
  late final MirrorProvider _mirror;
  late final String _owner;
  @override
  void initState() {
    super.initState();
    _mirror = context.read<MirrorProvider>();
    _owner = _mirror.accountKey;
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await _mirror.fetchAccountPlaylists();
      if (!mounted) return;
      if (_owner != _mirror.accountKey) throw StateError('账号已切换，请重新打开');
      setState(
        () => _items = items
            .where((i) => playlistCanEdit(i, _mirror.accountUserName))
            .toList(),
      );
    } catch (_) {
      if (mounted) setState(() => _error = '歌单读取失败，请检查登录与网络后重试');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _add(String id) async {
    if (_busy != null || _owner != _mirror.accountKey) return;
    setState(() {
      _busy = id;
      _error = null;
    });
    try {
      final ok = await _mirror.addWorkToAccountPlaylist(
        id,
        widget.workId,
        serverWorkId: widget.serverId,
      );
      if (!ok) throw StateError('请先登录');
      if (mounted)
        setState(() {
          _added = true;
          _addedIds.add(id);
        });
    } catch (_) {
      if (mounted) setState(() => _error = '未能确认加入成功，请重试；已加入的作品会自动识别，避免重复添加');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _create() async {
    final name = await promptPlaylistName(context);
    if (name == null || !mounted) return;
    setState(() {
      _busy = 'create';
      _error = null;
    });
    String? id;
    try {
      if (_owner != _mirror.accountKey) throw StateError('账号已切换');
      id = await _mirror.createAccountPlaylist(name);
      if (id == null) throw StateError('请先登录');
      await _load();
    } catch (_) {
      if (mounted) setState(() => _error = '新建失败，请刷新确认后重试');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
    if (id != null && mounted) await _add(id);
  }

  @override
  Widget build(BuildContext context) => PopScope<bool>(
    child: SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .7,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '添加到账号歌单',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _busy == null ? _create : null,
                    icon: const Icon(Icons.add),
                    label: const Text('新建'),
                  ),
                  IconButton(
                    tooltip: '完成',
                    onPressed: () => Navigator.pop(context, _added),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                widget.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_loading) const LinearProgressIndicator(),
            Expanded(
              child: _items.isEmpty && !_loading
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error == null ? '暂无可编辑的歌单，创建一个开始收藏' : '无法读取歌单'),
                          TextButton(onPressed: _load, child: const Text('刷新')),
                        ],
                      ),
                    )
                  : ListView.builder(
                      itemCount: _items.length,
                      itemBuilder: (ctx, i) {
                        final item = _items[i], id = playlistId(_items[i]);
                        final added = _addedIds.contains(id);
                        return ListTile(
                          leading: const Icon(Icons.queue_music_rounded),
                          title: Text(
                            playlistDisplayName(item['name'] ?? item['title']),
                          ),
                          subtitle: Text(
                            added ? '已确认加入' : '${playlistCount(item)} 个作品',
                          ),
                          trailing: _busy == id
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Icon(
                                  added
                                      ? Icons.check_circle
                                      : Icons.playlist_add,
                                ),
                          onTap: id == null || added || _busy != null
                              ? null
                              : () => _add(id),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<String?> promptPlaylistName(
  BuildContext context, {
  String initial = '',
}) async {
  var name = initial;
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(initial.isEmpty ? '新建歌单' : '修改歌单名称'),
      content: TextFormField(
        initialValue: initial,
        autofocus: true,
        maxLength: 100,
        onChanged: (v) => name = v,
        decoration: const InputDecoration(labelText: '歌单名称'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (name.trim().isNotEmpty) Navigator.pop(ctx, name.trim());
          },
          child: const Text('保存'),
        ),
      ],
    ),
  );
}
