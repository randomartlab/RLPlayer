import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:provider/provider.dart';
import '../models/audio_track.dart';
import '../models/online_models.dart';
import '../providers/audio_provider.dart';
import '../providers/library_provider.dart';
import '../providers/mirror_provider.dart';
import '../services/online_playback.dart';
import '../services/work_identity.dart';
import '../utils/playlist_display.dart';
import '../widgets/account_playlist_sheet.dart';
import '../widgets/library_visuals.dart';
import 'audio_player_screen.dart';
import 'playlists_screen.dart';
import 'online_works_screen.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import '../utils/responsive_grid_helper.dart';

class ServerPlaylistsTab extends StatefulWidget {
  const ServerPlaylistsTab({super.key});
  @override
  State<ServerPlaylistsTab> createState() => _ServerPlaylistsTabState();
}

class _ServerPlaylistsTabState extends State<ServerPlaylistsTab> {
  bool _account = true, _loading = true;
  String? _error, _session;
  int _generation = 0;
  List<Map<String, dynamic>> _items = [];
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final mirror = context.watch<MirrorProvider>();
    final key = '${mirror.accountKey}|${mirror.accountRevision}';
    if (_session == key) return;
    if (_session?.split('|').take(2).join('|') !=
        key.split('|').take(2).join('|'))
      _items.clear();
    _generation++;
    _session = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    final mirror = context.read<MirrorProvider>(), generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await mirror.fetchAccountPlaylists();
      if (!mounted || generation != _generation) return;
      setState(() => _items = items);
    } catch (_) {
      if (mounted && generation == _generation)
        setState(() => _error = '账号歌单读取失败，请检查登录与网络');
    } finally {
      if (mounted && generation == _generation)
        setState(() => _loading = false);
    }
  }

  Future<void> _create() async {
    final mirror = context.read<MirrorProvider>();
    final name = await promptPlaylistName(context);
    if (name == null) return;
    try {
      await mirror.createAccountPlaylist(name);
      await _load();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('新建失败，请刷新确认后重试')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final mirror = context.watch<MirrorProvider>();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('账号歌单')),
                    ButtonSegment(value: false, label: Text('本地歌单')),
                  ],
                  selected: {_account},
                  onSelectionChanged: (v) => setState(() => _account = v.first),
                ),
              ),
              if (_account && mirror.hasAnyLogin)
                IconButton(
                  tooltip: '新建歌单',
                  onPressed: _create,
                  icon: const Icon(Icons.add),
                ),
            ],
          ),
        ),
        Expanded(
          child: !_account
              ? const PlaylistsScreen()
              : !mirror.hasAnyLogin
              ? const LibraryEmptyState(
                  icon: Icons.cloud_outlined,
                  title: '你的账号歌单',
                  message: '在「我的 → 设置 → 服务器与账号」登录，\n在作品页点歌单即可收藏作品。',
                )
              : _loading && _items.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.all(12),
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      if (_loading) const LinearProgressIndicator(),
                      if (_error != null)
                        ListTile(
                          title: Text(_error!),
                          trailing: TextButton(
                            onPressed: _load,
                            child: const Text('重试'),
                          ),
                        ),
                      if (_items.isEmpty && !_loading && _error == null)
                        const Padding(
                          padding: EdgeInsets.all(24),
                          child: Text('还没有歌单，点右上角 + 创建。'),
                        ),
                      for (final item in _items)
                        ListTile(
                          leading: const CircleAvatar(
                            child: Icon(Icons.queue_music_rounded),
                          ),
                          title: Text(
                            playlistDisplayName(item['name'] ?? item['title']),
                          ),
                          subtitle: Text(
                            '${playlistCount(item)} 个作品${playlistCanEdit(item, mirror.accountUserName) ? '' : ' · 收藏的歌单'}',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: playlistId(item) == null
                              ? null
                              : () => Navigator.push(
                                  context,
                                  MaterialPageRoute<void>(
                                    builder: (_) =>
                                        AccountPlaylistScreen(playlist: item),
                                  ),
                                ),
                        ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

class AccountPlaylistScreen extends StatefulWidget {
  const AccountPlaylistScreen({super.key, required this.playlist});
  final Map<String, dynamic> playlist;
  @override
  State<AccountPlaylistScreen> createState() => _AccountPlaylistScreenState();
}

class _AccountPlaylistScreenState extends State<AccountPlaylistScreen> {
  late Map<String, dynamic> _playlist;
  late MirrorProvider _mirror;
  late String _owner;
  List<OnlineWork> _works = [];
  bool _loading = true, _busy = false, _preparing = false;
  bool _grid = true;
  int _prepared = 0, _generation = 0;
  String? _error;
  String get _id => playlistId(_playlist)!;
  String get _name => playlistDisplayName(_playlist['name']);
  bool get _owned => playlistCanEdit(_playlist, _mirror.accountUserName);
  bool get _system => isSystemPlaylistName('${_playlist['name']}');
  @override
  void initState() {
    super.initState();
    _playlist = Map.of(widget.playlist);
    _mirror = context.read<MirrorProvider>();
    _owner = _mirror.accountKey;
    SharedPreferences.getInstance().then((prefs) {
      if (mounted)
        setState(() => _grid = prefs.getBool('account_playlist_grid') ?? true);
    });
    _load();
  }

  void _checkOwner() {
    if (_owner != _mirror.accountKey) throw StateError('账号已切换，请重新打开歌单');
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _checkOwner();
      final items = await _mirror.fetchPlaylistWorks(_id);
      _checkOwner();
      final works = items
          .map(
            (i) => i['work'] is Map
                ? Map<String, dynamic>.from(i['work'] as Map)
                : i,
          )
          .map(OnlineWork.fromJson)
          .toList();
      if (mounted && generation == _generation) setState(() => _works = works);
    } catch (_) {
      if (mounted && generation == _generation)
        setState(() => _error = '歌单未能完整读取，请重试或重新打开');
    } finally {
      if (mounted && generation == _generation)
        setState(() => _loading = false);
    }
  }

  Future<void> _mutate(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      _checkOwner();
      await action();
      if (mounted) await _load();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('操作未能确认，请刷新后重试')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit() async {
    var name = '${_playlist['name'] ?? ''}',
        description = '${_playlist['description'] ?? ''}';
    var privacy = int.tryParse('${_playlist['privacy']}') ?? 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: const Text('编辑歌单'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: name,
                maxLength: 100,
                onChanged: (v) => name = v,
                decoration: const InputDecoration(labelText: '名称'),
              ),
              TextFormField(
                initialValue: description,
                maxLength: 2000,
                minLines: 2,
                maxLines: 4,
                onChanged: (v) => description = v,
                decoration: const InputDecoration(labelText: '描述'),
              ),
              DropdownButtonFormField<int>(
                initialValue: privacy,
                decoration: const InputDecoration(labelText: '可见范围'),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('仅自己')),
                  DropdownMenuItem(value: 1, child: Text('持有链接的人')),
                  DropdownMenuItem(value: 2, child: Text('公开')),
                ],
                onChanged: (v) => setDialog(() => privacy = v ?? 0),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                if (name.trim().isNotEmpty) Navigator.pop(ctx, true);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    await _mutate(() async {
      await _mirror.editAccountPlaylist(
        _id,
        name: name.trim(),
        privacy: privacy,
        description: description.trim(),
      );
      _playlist = {
        ..._playlist,
        'name': name.trim(),
        'description': description.trim(),
        'privacy': privacy,
      };
    });
  }

  Future<void> _add() async {
    var code = '';
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('添加作品'),
        content: TextField(
          autofocus: true,
          onChanged: (v) => code = v,
          decoration: const InputDecoration(
            labelText: '作品号',
            hintText: 'RJ、BJ 或 VJ 编号',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final key = canonicalWorkKey(code);
              if (key != null) Navigator.pop(ctx, key);
            },
            child: const Text('添加'),
          ),
        ],
      ),
    );
    if (value == null || !mounted) return;
    await _mutate(() async {
      if (!await _mirror.addWorkToAccountPlaylist(_id, value))
        throw StateError('未登录');
    });
  }

  Future<void> _remove(OnlineWork work) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('移出歌单'),
        content: Text('将「${work.title}」移出当前歌单？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移出'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted)
      await _mutate(() => _mirror.removeAccountPlaylistWork(_id, work.id));
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(_owned ? '删除歌单' : '取消收藏歌单'),
        content: Text('确认${_owned ? '删除' : '取消收藏'}「$_name」？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      _checkOwner();
      await _mirror.deleteAccountPlaylist(_id, owned: _owned);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('删除失败，请刷新确认后重试')));
    }
  }

  Future<void> _playAll() async {
    if (_preparing || _works.isEmpty) return;
    final fromKeyboard = AudioPlayerScreen.keyboardActivation;
    final audio = context.read<AudioPlayerProvider>(),
        library = context.read<LibraryProvider>();
    setState(() {
      _preparing = true;
      _prepared = 0;
    });
    final queue = <AudioTrack>[];
    try {
      for (final work in List<OnlineWork>.of(_works)) {
        if (!mounted || !_preparing) return;
        _checkOwner();
        final tree = await _mirror.api.getTracks(work.id);
        final local = library.works
            .where(
              (w) =>
                  w.onlineWorkId == work.id ||
                  canonicalWorkKey(w.rjCode) == canonicalWorkKey(work.rjCode),
            )
            .firstOrNull;
        queue.addAll(
          await onlinePlaybackTracks(
            work: work,
            tree: tree,
            api: _mirror.api,
            localWork: local,
            localNodes: local == null ? const [] : await library.nodesOf(local),
          ),
        );
        if (!mounted || !_preparing) return;
        setState(() => _prepared++);
      }
      if (queue.isEmpty) throw StateError('没有可播放的音轨');
      if (!mounted || !_preparing) return;
      if (!AudioPlayerScreen.open(
        Navigator.of(context),
        context: context,
        fromKeyboard: fromKeyboard,
      ))
        return;
      unawaited(audio.playTracks(queue));
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('播放队列未能完整准备，请重试或打开单个作品播放')),
        );
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(_name, maxLines: 1, overflow: TextOverflow.ellipsis),
      actions: [
        IconButton(
          tooltip: _grid ? '切换为列表' : '切换为封面',
          icon: Icon(
            _grid ? Icons.view_list_outlined : Icons.grid_view_rounded,
          ),
          onPressed: () async {
            setState(() => _grid = !_grid);
            final prefs = await SharedPreferences.getInstance();
            await prefs.setBool('account_playlist_grid', _grid);
          },
        ),
        if (!_system || !_owned)
          PopupMenuButton<String>(
            onSelected: (v) => v == 'edit' ? _edit() : _delete(),
            itemBuilder: (_) => [
              if (_owned && !_system)
                const PopupMenuItem(value: 'edit', child: Text('编辑名称与可见范围')),
              PopupMenuItem(
                value: 'delete',
                child: Text(_owned ? '删除歌单' : '取消收藏'),
              ),
            ],
          ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: RefreshIndicator(
        onRefresh: _load,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if ('${_playlist['description'] ?? ''}'.isNotEmpty)
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('歌单简介'),
                        children: [Text('${_playlist['description']}')],
                      ),
                    const SizedBox(height: 12),
                    Text(
                      '${_works.length} 个作品',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 12,
                      children: [
                        FilledButton.icon(
                          onPressed: _loading || _preparing || _works.isEmpty
                              ? null
                              : _playAll,
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: const Text('播放全部'),
                        ),
                        if (_owned)
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _add,
                            icon: const Icon(Icons.add),
                            label: const Text('添加作品'),
                          ),
                      ],
                    ),
                    if (_preparing)
                      ListTile(
                        title: Text('准备播放队列 $_prepared / ${_works.length}'),
                        subtitle: const LinearProgressIndicator(),
                        trailing: TextButton(
                          onPressed: () => setState(() => _preparing = false),
                          child: const Text('取消'),
                        ),
                      ),
                    if (_loading || _busy) const LinearProgressIndicator(),
                    if (_error != null)
                      ListTile(
                        title: Text(_error!),
                        trailing: TextButton(
                          onPressed: _load,
                          child: const Text('重试'),
                        ),
                      ),
                    if (!_loading && _works.isEmpty && _error == null)
                      const Padding(
                        padding: EdgeInsets.all(32),
                        child: Text('歌单还没有作品，可以在这里输入作品号，或从作品详情添加。'),
                      ),
                  ],
                ),
              ),
            ),
            if (_grid)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                sliver: SliverMasonryGrid.count(
                  crossAxisCount: ResponsiveGridHelper.of(
                    context,
                  ).largeGridColumns,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childCount: _works.length,
                  itemBuilder: (ctx, i) => Stack(
                    children: [
                      OnlineWorkBrowserCard(work: _works[i]),
                      if (_owned)
                        Positioned(
                          right: 0,
                          top: 48,
                          child: IconButton.filledTonal(
                            tooltip: '移出歌单',
                            onPressed: _busy ? null : () => _remove(_works[i]),
                            icon: const Icon(Icons.playlist_remove),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            if (!_grid)
              SliverList.builder(
                itemCount: _works.length,
                itemBuilder: (ctx, i) {
                  final work = _works[i];
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: OnlineWorkBrowserCard(
                          work: work,
                          mode: CardMode.list,
                        ),
                      ),
                      if (_owned)
                        IconButton(
                          tooltip: '移出歌单',
                          onPressed: _busy ? null : () => _remove(work),
                          icon: const Icon(Icons.playlist_remove),
                        ),
                    ],
                  );
                },
              ),
          ],
        ),
      ),
    ),
  );
}
