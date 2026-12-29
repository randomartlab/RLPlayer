import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/online_models.dart';
import '../models/work.dart';
import '../models/subtitle_entry.dart';
import '../providers/audio_provider.dart';
import '../providers/download_provider.dart';
import '../providers/library_provider.dart';
import '../providers/mirror_provider.dart';
import '../providers/online_provider.dart';
import '../services/kikoeru_api_service.dart';
import '../services/subtitle_matcher.dart';
import '../services/online_file_paths.dart';
import '../services/online_playback.dart';
import '../services/work_identity.dart';
import '../widgets/file_tree_controls.dart';
import '../services/work_editions.dart';
import '../widgets/artwork_image.dart';
import '../widgets/subtitle_badges.dart';
import '../widgets/work_file_row.dart';
import '../services/scan_rules.dart'
    show FileClass, classifyFile, imageExtensions;
import 'image_preview_screen.dart';
import '../providers/subtitle_library_provider.dart';
import 'subtitle_library_tab.dart';
import '../utils/cover_loading.dart';
import '../utils/ui_tokens.dart';
import '../widgets/comment_section.dart';
import '../widgets/copyable_text.dart';
import '../widgets/detail_play_handoff.dart';
import '../widgets/translation_toggle_button.dart';
import '../widgets/work_status_bar.dart';
import 'audio_player_screen.dart';
import 'package:kiko_local/src/services/translation_service.dart';
import 'online_works_screen.dart';
import 'subtitle_preview_screen.dart';
import 'video_preview_screen.dart';
import 'tag_filter_screen.dart';
import 'work_detail_screen.dart';

/// 在线作品详情页（M12，沿用原版 work_detail_screen 布局骨架）：
/// 封面/标题/社团/标签/CV/简介/评分 + 文件树（流播/下载）。
/// 已下载 → 本地版详情（下载即入库互通，验收 #16）。
class OnlineWorkDetailScreen extends StatefulWidget {
  const OnlineWorkDetailScreen({
    super.key,
    required this.work,
    this.onClose,
    this.onOpenLocal,
  });

  final OnlineWork work;
  final VoidCallback? onClose;
  final ValueChanged<Work>? onOpenLocal;

  @override
  State<OnlineWorkDetailScreen> createState() => _OnlineWorkDetailScreenState();
}

class _OnlineWorkDetailScreenState extends State<OnlineWorkDetailScreen> {
  OnlineWork? _detail;
  List<OnlineFileNode>? _tracks;
  final ScrollController _scrollController = ScrollController();
  late final _playHandoff = DetailPlayHandoff(_scrollController);
  List<OnlineFileNode> _audioNodes = const [];
  bool _subtitleLookupFailed = false;
  bool _subtitleLookupPending = false;
  int _loadGeneration = 0;

  Map<OnlineFileNode, OnlineAudioSource> _audioSources = const {};
  Set<String> _downloadedPreviews = const {};
  int _playRequest = 0;

  /// 字幕/歌词文件数（用户反馈：是否带字幕应明确标注）。
  int _subtitleCount = 0;
  int _lyricCount = 0;
  List<SubtitleEntry> _localSubtitles = const [];
  int _localSubtitleRevision = -1;
  int _subtitleRequest = 0;
  int _localFileRequest = 0;
  int _workGeneration = 0;
  String? _localRootsSignature;
  Map<OnlineFileNode, String> _onlinePaths = {};
  List<AvailableEdition> _availableEditions = [];
  int _editionGeneration = 0;
  (String, String?)? _browseSession;
  Future<void> _checkEditions(OnlineWork work, {bool force = false}) async {
    final generation = ++_editionGeneration;
    final api = context.read<MirrorProvider>().api;
    final owner = (api.host, api.token);
    final editions = await availableWorkEditions(work, api, force: force);
    if (mounted &&
        generation == _editionGeneration &&
        owner == (api.host, api.token)) {
      setState(() => _availableEditions = editions);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final mirror = context.watch<MirrorProvider>();
    final session = (mirror.api.host, mirror.api.token);
    if (_browseSession != null && _browseSession != session) {
      _availableEditions = [];
      _editionGeneration++;
      _loadGeneration++;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _browseSession == session) _loadDetail(force: true);
      });
    }
    _browseSession = session;
    final localLibrary = context.watch<LibraryProvider>();
    final signature = localLibrary.works
        .map((w) => '${w.id}:${w.trackCount}')
        .join('|');
    if (_localRootsSignature != signature) {
      _localRootsSignature = signature;
      unawaited(_refreshLocalFiles());
    }
    final library = context.watch<SubtitleLibraryProvider>();
    _loadSubtitleEntries(library);
  }

  void _loadSubtitleEntries(SubtitleLibraryProvider library) {
    if (_localSubtitleRevision == library.revision) return;
    _localSubtitleRevision = library.revision;
    final request = ++_subtitleRequest;
    _subtitleLookupPending = true;
    unawaited(
      library
          .entriesForWork(widget.work.sourceId ?? widget.work.rjCode)
          .then((entries) {
            if (!mounted || request != _subtitleRequest) return;
            setState(() {
              _localSubtitles = entries;
              _subtitleLookupPending = false;
              _subtitleLookupFailed = false;
            });
          })
          .catchError((Object e) {
            debugPrint('[Online] 本地字幕查询暂不可用：$e');
            if (!mounted || request != _subtitleRequest) return;
            setState(() {
              _subtitleLookupPending = false;
              _subtitleLookupFailed = true;
            });
          }),
    );
  }

  @override
  void didUpdateWidget(covariant OnlineWorkDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.work.id == widget.work.id &&
        oldWidget.work.sourceId == widget.work.sourceId) {
      return;
    }
    _workGeneration++;
    _detail = null;
    _tracks = null;
    _tracksLoading = _loading = true;
    _error = null;
    _onlinePaths = {};
    _audioNodes = const [];
    _audioSources = const {};
    _downloadedPreviews = const {};
    _localSubtitles = const [];
    _subtitleCount = _lyricCount = 0;
    _localSubtitleRevision = -1;
    _subtitleLookupFailed = false;
    _localFileRequest++;
    _availableEditions = [];
    _editionGeneration++;
    _loadGeneration++;
    _titleTranslation = null;
    _translating = false;
    _fileTreeTranslations.clear();
    _fileTreeShowTranslation = false;
    _fileTreeTranslating = false;
    _fileTreeProgress = '';
    _loadSubtitleEntries(context.read<SubtitleLibraryProvider>());
    _loadDetail();
  }

  Future<void> _openEdition(AvailableEdition available) async {
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => OnlineWorkDetailScreen(work: available.work),
      ),
    );
  }

  Widget _editions(OnlineWork work) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('其他版本', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final edition in _availableEditions)
              ActionChip(
                avatar: const Icon(Icons.translate_rounded, size: 16),
                label: Text(edition.edition.label),
                onPressed: () => _openEdition(edition),
              ),
          ],
        ),
      ],
    ),
  );

  void _manageSubtitles() {
    context.read<SubtitleLibraryProvider>().setKeyword(
      widget.work.sourceId ?? widget.work.rjCode,
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('字幕库')),
          body: const SubtitleLibraryTab(),
        ),
      ),
    );
  }

  Widget _localSubtitlePanel(int? matched) {
    final total = _audioNodes.length;
    final complete = total > 0 && matched == total;
    return ExpansionTile(
      key: PageStorageKey('online-subtitles-${widget.work.id}'),
      tilePadding: const EdgeInsets.symmetric(horizontal: 14),
      collapsedShape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(UiRadii.list)),
      ),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(UiRadii.list)),
      ),
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      collapsedBackgroundColor: Theme.of(
        context,
      ).colorScheme.surfaceContainerLow,
      leading: const Icon(Icons.subtitles_outlined),
      title: Text(
        complete ? '字幕与歌词已就绪' : '已收录字幕与歌词',
        style: Theme.of(context).textTheme.titleSmall,
      ),
      subtitle: Text(
        complete
            ? '匹配 $matched / $total 个音轨 · 自动加载'
            : _subtitleLookupFailed
            ? '字幕库读取失败'
            : _subtitleLookupPending ||
                  context.read<SubtitleLibraryProvider>().repairingMatches
            ? '正在确认字幕匹配'
            : matched == null
            ? '尚未确认匹配'
            : '字幕库匹配 $matched / $total 个音轨',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      children: [
        for (final entry in _localSubtitles.take(20))
          ListTile(
            leading: Icon(
              entry.extension == '.lrc'
                  ? Icons.lyrics_outlined
                  : Icons.subtitles_outlined,
            ),
            title: Text(entry.name),
            subtitle: Text(entry.workKey ?? '待关联'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SubtitlePreviewScreen(
                  source: SubtitlePreviewSource(
                    filePath: entry.path,
                    title: entry.name,
                  ),
                ),
              ),
            ),
          ),
        TextButton.icon(
          onPressed: _manageSubtitles,
          icon: const Icon(Icons.library_books_outlined),
          label: const Text('管理字幕与导入'),
        ),
      ],
    );
  }

  /// 标题译文（Google gtx，失败保持 null）。
  String? _titleTranslation;
  bool _translating = false;

  // ---- 文件树文件名翻译（状态提升到本层，树组件只读展示）----
  final Map<String, String> _fileTreeTranslations = {};
  bool _fileTreeShowTranslation = false;
  bool _fileTreeTranslating = false;
  String _fileTreeProgress = '';

  bool get _fileTreeTranslationVisible => _fileTreeShowTranslation;

  Future<void> _toggleFileTreeTranslation() async {
    if (_fileTreeTranslating) return;
    if (_fileTreeTranslations.isNotEmpty) {
      // kikoflu 同款：已有译文 → 原文/译文切换。
      setState(() => _fileTreeShowTranslation = !_fileTreeShowTranslation);
      return;
    }
    if (_tracks == null || _tracks!.isEmpty) return;
    setState(() {
      _fileTreeTranslating = true;
      _fileTreeShowTranslation = true;
    });
    // 收集键与显示键严格一致（音频行显示去扩展名——此前批量翻译用
    // 完整名作键导致查询永远 miss，实机反馈 2026-09-02「拿到数据
    // 不显示」根因）。
    final names = <String>[];
    void collect(List<OnlineFileNode> nodes) {
      for (final n in nodes) {
        if (n.isFolder) {
          names.add(n.title);
        } else if (n.isAudio) {
          names.add(_stripExtension(n.title));
        } else {
          names.add(n.title);
        }
        if (n.children.isNotEmpty) collect(n.children);
      }
    }

    collect(_tracks!);
    final generation = _workGeneration;
    final batch = await TranslationService.translateBatchDetailed(
      names,
      onProgress: (done, total) {
        if (mounted && generation == _workGeneration) {
          setState(() => _fileTreeProgress = '$done/$total');
        }
      },
    );
    if (!mounted || generation != _workGeneration) return;
    setState(() {
      _fileTreeTranslations
        ..clear()
        ..addAll(batch.map);
      _fileTreeTranslating = false;
      _fileTreeProgress = '';
    });
    if (batch.unavailable) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('翻译没成功：${batch.firstError ?? batch.userMessage}'),
          duration: const Duration(seconds: 4),
        ),
      );
    } else if (batch.isEmpty && batch.attempted > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('这些条目没有可译内容（保持原文）'),
          duration: Duration(seconds: 3),
        ),
      );
    } else if (batch.truncated) {
      // 超上限未送译要说出来，不然用户以为整棵试都译过了。
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '只译了前 ${batch.attempted} 条（出译文 ${batch.translatedCount} 条），'
            '其余保持原文：免费端点高频请求会被限流',
          ),
          duration: const Duration(seconds: 4),
        ),
      );
    }
  }

  /// 文件树行显示名（译文优先；仅非中文条目会有译文）。
  String _fileTreeDisplayName(String original) =>
      _fileTreeShowTranslation && _fileTreeTranslations.containsKey(original)
      ? _fileTreeTranslations[original]!
      : original;

  Future<void> _translateTitle() async {
    if (_translating) return;
    setState(() => _translating = true);
    final generation = _workGeneration;
    final (tag, payload) = await TranslationService.attemptOne(
      widget.work.title,
    );
    if (mounted && generation == _workGeneration) {
      setState(() {
        _titleTranslation = tag == TranslationService.okTag ? payload : null;
        _translating = false;
      });
      if (tag == TranslationService.errorTag) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('翻译没成功：$payload'),
            duration: const Duration(seconds: 4),
          ),
        );
      } else if (tag == TranslationService.skipTag) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('这个标题没能译出差异，保持原文'),
            duration: Duration(seconds: 3),
          ),
        );
      }
    }
  }

  bool _loading = true;
  bool _tracksLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadDetail();
  }

  @override
  void dispose() {
    _loadGeneration++;
    _editionGeneration++;
    _playHandoff.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// DLsite 外链：展示可复制链接（避免引入 url_launcher 依赖）。
  void launchDlsite(BuildContext context, int workId) {
    final url =
        'https://www.dlsite.com/maniax/work/=/product_id/RJ${workId.toString().padLeft(6, '0')}.html';
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('DLsite 作品页'),
        content: SelectableText(url),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 下拉刷新（T-F05 在线版）：绕开详情缓存，元数据与文件树并行重取。
  Future<void> _refreshAll() async {
    final pending = _loadDetail(force: true);
    final generation = _loadGeneration;
    await pending;
    if (!mounted || generation != _loadGeneration) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(_error == null ? '已刷新（详情 + 文件树）' : '刷新未完成：$_error'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _loadDetail({bool force = false}) async {
    // 先取依赖（await 前取 context，避免 async gap lint）。
    final online = context.read<OnlineProvider>();
    final library = context.read<LibraryProvider>();
    final api = context.read<MirrorProvider>().api;
    final work = widget.work;
    final owner = (api.host, api.token);
    final generation = ++_loadGeneration;
    _editionGeneration++;

    setState(() {
      // Keep the current ListView and its tree mounted during a refresh or a
      // mirror failover. Replacing it with a spinner destroys expansion state.
      _loading = _detail == null && _tracks == null;
      _tracksLoading = _tracks == null;
      _error = null;
    });

    // 元数据与文件树**并行**拉（对齐 kikoflu T-F05：旧实现串行，
    // 详情页可交互时间约等于两次网络往返之和）。
    // force = true 时绕开 24h 详情缓存（下拉刷新/手动重试的语义）。
    final results = await Future.wait([
      online
          .getWorkDetail(work.id, force: force)
          .then<Object?>((work) => work)
          .catchError((Object e) => e),
      api
          .getTracks(work.id, force: force)
          .then<Object?>((t) => t)
          .catchError((Object e) => e),
    ]);

    if (!mounted ||
        generation != _loadGeneration ||
        owner != (api.host, api.token))
      return;
    final detailOrError = results[0];
    final tracksOrError = results[1];
    final hasTree = tracksOrError is List<OnlineFileNode>;
    final paths = hasTree
        ? onlineFilePaths(tracksOrError, skipUnavailable: true)
        : _onlinePaths;
    final audio = hasTree
        ? orderedOnlineAudio(tracksOrError).where(paths.containsKey).toList()
        : _audioNodes;
    final metadata = detailOrError is OnlineWork ? detailOrError : _detail;
    final availability = await _readAvailability(
      metadata ?? work,
      library,
      api,
      audio,
      paths,
    );
    if (!mounted ||
        generation != _loadGeneration ||
        owner != (api.host, api.token)) {
      return;
    }
    final errors = [
      if (detailOrError is! OnlineWork) '作品资料加载失败：$detailOrError',
      if (!hasTree) '文件树加载失败：$tracksOrError',
    ];
    setState(() {
      _detail = metadata;
      _error = errors.isEmpty ? null : errors.join('；');
      if (hasTree) {
        _tracks = tracksOrError;
        _onlinePaths = paths;
        _audioNodes = audio;
        _subtitleCount = _countByExt(tracksOrError, const {
          '.srt',
          '.vtt',
          '.ass',
          '.sbv',
          '.ttml',
        });
        _lyricCount = _countByExt(tracksOrError, const {'.lrc'});
      }
      _audioSources = availability.sources;
      _downloadedPreviews = availability.previews;
      _tracksLoading = _loading = false;
    });
    if (detailOrError is OnlineWork) {
      unawaited(_checkEditions(detailOrError, force: force));
    }
  }

  int _countByExt(List<OnlineFileNode> nodes, Set<String> exts) {
    var count = 0;
    void walk(List<OnlineFileNode> list) {
      for (final n in list) {
        if (n.isFolder) {
          walk(n.children);
        } else if (n.title.contains('.') &&
            exts.contains(
              n.title.substring(n.title.lastIndexOf('.')).toLowerCase(),
            )) {
          count++;
        }
      }
    }

    walk(nodes);
    return count;
  }

  /// 流媒体播放：整作品队列（与本地播放共用内核，PRD §5.12）。
  /// 音轨自动匹配在线字幕（KikoFlu SubtitleMatcher 规则：字幕名去字幕
  /// 扩展 + 音频扩展后与音频基础名相同即命中）。
  Future<void> _playFrom([OnlineFileNode? selected]) async {
    final fromKeyboard = AudioPlayerScreen.keyboardActivation;
    final mirror = context.read<MirrorProvider>();
    final audio = context.read<AudioPlayerProvider>();
    final work = _detail ?? widget.work;
    final tree = _tracks;
    final paths = _onlinePaths;
    final selectedPath = paths[selected];
    if (tree == null || (selected != null && selectedPath == null)) {
      _showPlaybackUnavailable(selected);
      return;
    }
    final api = mirror.api;
    final owner = (api.host, api.token);
    final generation = _workGeneration;
    final request = ++_playRequest;
    final library = context.read<LibraryProvider>();
    final local = _matchingLocalWork(library, work);
    bool isCurrent() =>
        generation == _workGeneration &&
        request == _playRequest &&
        owner == (mirror.api.host, mirror.api.token);

    bool canFinish() {
      if (!isCurrent()) return false;
      if (identical(_onlinePaths, paths)) return true;
      _showPlaybackUnavailable(selected, treeChanged: true);
      return false;
    }

    final localNodes = await _readLocalNodes(library, local);
    if (!mounted || !canFinish()) return;
    final tracks = await onlinePlaybackTracks(
      work: work,
      tree: tree,
      resourcePaths: paths,
      api: api,
      localWork: local,
      localNodes: localNodes,
    );
    if (!mounted || !canFinish()) return;
    final index = selected == null
        ? 0
        : tracks.indexWhere((track) => track.relativePath == selectedPath);
    if (tracks.isEmpty || index < 0) {
      _showPlaybackUnavailable(selected);
      unawaited(_refreshLocalFiles());
      return;
    }
    // 单击即播：先跳转播放器，加载在后台进行（避免网络加载阻塞导航）。
    if (!AudioPlayerScreen.open(
      Navigator.of(context),
      context: context,
      fromKeyboard: fromKeyboard,
    )) {
      return;
    }
    unawaited(audio.playTracks(tracks, initialIndex: index));
  }

  void _showPlaybackUnavailable(
    OnlineFileNode? selected, {
    bool treeChanged = false,
  }) {
    final message = treeChanged
        ? '文件树已更新，请重试播放'
        : selected == null
        ? '没有可播放的音轨，请刷新文件树后重试'
        : '所选音轨已不可播放：${selected.title}，请刷新文件树后重试';
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Work? _matchingLocalWork(LibraryProvider library, OnlineWork work) {
    final key = canonicalWorkKey(work.sourceId ?? work.rjCode);
    return library.works
        .where(
          (w) => w.onlineWorkId == work.id || canonicalWorkKey(w.rjCode) == key,
        )
        .firstOrNull;
  }

  Future<List<FileNode>> _readLocalNodes(
    LibraryProvider library,
    Work? local,
  ) async {
    if (local == null) return const [];
    try {
      return await library.nodesOf(local);
    } catch (error) {
      debugPrint('[Online] 本地音源查询失败：$error');
      return const [];
    }
  }

  Future<
    ({Map<OnlineFileNode, OnlineAudioSource> sources, Set<String> previews})
  >
  _readAvailability(
    OnlineWork work,
    LibraryProvider library,
    KikoeruApiService api,
    List<OnlineFileNode> audio,
    Map<OnlineFileNode, String> paths,
  ) async {
    final nodes = paths.isEmpty
        ? const <FileNode>[]
        : await _readLocalNodes(library, _matchingLocalWork(library, work));
    final sources = await resolveOnlineAudioSources(
      audio: audio,
      paths: paths,
      api: api,
      localNodes: nodes,
    );
    if (nodes.isEmpty) return (sources: sources, previews: const <String>{});
    final previews = paths.entries
        .where((entry) => !entry.key.isAudio && !entry.key.isFolder)
        .map((entry) => entry.value)
        .toSet();
    final downloaded = <String>{};
    for (final node in nodes) {
      final file = node.filePath;
      if (previews.contains(node.relativePath) &&
          file != null &&
          await File(file).exists()) {
        downloaded.add(node.relativePath);
      }
    }
    return (sources: sources, previews: downloaded);
  }

  Future<void> _refreshLocalFiles() async {
    if (_tracks == null) return;
    final request = ++_localFileRequest;
    final library = context.read<LibraryProvider>();
    final api = context.read<MirrorProvider>().api;
    final owner = (api.host, api.token);
    final paths = _onlinePaths;
    final availability = await _readAvailability(
      _detail ?? widget.work,
      library,
      api,
      _audioNodes,
      paths,
    );
    if (mounted &&
        request == _localFileRequest &&
        identical(_onlinePaths, paths) &&
        owner == (api.host, api.token)) {
      setState(() {
        _audioSources = availability.sources;
        _downloadedPreviews = availability.previews;
      });
    }
  }

  String _stripExtension(String name) {
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  Future<void> _downloadAll() async {
    final mirror = context.read<MirrorProvider>();
    final service = context.read<DownloadProvider>().service;
    final detail = _detail;
    if (detail == null || _tracks == null) return;
    try {
      await service.enqueueWork(
        detail,
        _tracks!,
        mirror.api.nodeDownloadUrl,
        coverUrl: mirror.api.coverUrl(detail.id),
        headersOf: mirror.api.mediaHeadersFor,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已加入整部作品下载，音频、字幕与封面全部完成后自动进入本地库')),
      );
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('加入下载失败，请检查网络或文件路径后重试')));
    }
  }

  ({int? library, int? total})? _captionMatches;
  Object? _captionInput;

  ({int? library, int? total}) _subtitleMatches() {
    final input = (
      _onlinePaths,
      _localSubtitles,
      _subtitleLookupPending,
      _subtitleLookupFailed,
    );
    if (input == _captionInput) return _captionMatches!;
    _captionInput = input;
    if (_audioNodes.isEmpty ||
        _subtitleLookupPending ||
        _subtitleLookupFailed) {
      return _captionMatches = (library: null, total: null);
    }
    final audioPaths = _audioNodes.map((n) => _onlinePaths[n]!).toList();
    final remote = _onlinePaths.entries
        .where(
          (entry) =>
              !entry.key.isFolder &&
              isSubtitleFileName(entry.key.title) &&
              (entry.key.hash?.isNotEmpty == true ||
                  entry.key.mediaStreamUrl?.isNotEmpty == true),
        )
        .map((entry) => entry.value)
        .toList();
    var library = 0;
    var total = 0;
    for (final path in audioPaths) {
      final match =
          _localSubtitles.isNotEmpty &&
          matchSubtitlePath(
                path,
                _localSubtitles,
                pathOf: (entry) => entry.relativePath.isEmpty
                    ? entry.matchingName
                    : entry.relativePath,
                nameOf: (entry) => entry.matchingName,
                audioPaths: audioPaths,
                allowNumberedAlignment: true,
              ) !=
              null;
      if (match) library++;
      if (match ||
          (remote.isNotEmpty &&
              matchSubtitlePath(
                    path,
                    remote,
                    pathOf: (entry) => entry,
                    audioPaths: audioPaths,
                  ) !=
                  null)) {
        total++;
      }
    }
    if (_localSubtitles.isNotEmpty) {
      context.read<SubtitleLibraryProvider>().recordWorkMatch(
        widget.work.sourceId ?? widget.work.rjCode,
        library > 0,
      );
    }
    return _captionMatches = (library: library, total: total);
  }

  @override
  Widget build(BuildContext context) {
    _playHandoff.geometryChanged();
    final scheme = Theme.of(context).colorScheme;
    final mirror = context.read<MirrorProvider>();
    final localLibrary = context.watch<LibraryProvider>();
    final downloaded = localLibrary.works.any(
      (w) =>
          w.onlineWorkId == widget.work.id ||
          canonicalWorkKey(w.rjCode) ==
              canonicalWorkKey(widget.work.sourceId ?? widget.work.rjCode),
    );
    final work = _detail ?? widget.work;
    final canPlay = _audioSources.isNotEmpty;
    final matches = _subtitleMatches();
    final matched = matches.total;
    final subtitleStatus = _subtitleLookupFailed
        ? '字幕库读取失败 · 管理字幕'
        : _tracksLoading || _subtitleLookupPending
        ? '正在确认字幕匹配'
        : matched == null
        ? '尚未确认字幕匹配 · 管理字幕'
        : matched > 0
        ? '字幕 $matched/${_audioNodes.length}${matched == _audioNodes.length ? '' : ' · 管理字幕'}'
        : '暂无已匹配的字幕或歌词 · 管理字幕';
    void playAll() => unawaited(_playFrom());

    return Scaffold(
      appBar: AppBar(
        leading: widget.onClose == null
            ? null
            : BackButton(onPressed: widget.onClose),
        title: CopyableText(
          work.rjCode,
          selectable: false,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        actions: [
          // 账号收藏已在下方操作条（想听=账号书签，2026-09-03 服务器无
          // /api/favourites，收藏统一为 review marked）。
          // 外部链接（DLsite 作品页，#7）。
          IconButton(
            icon: const Icon(Icons.open_in_new),
            tooltip: 'DLsite 作品页',
            onPressed: () => launchDlsite(context, work.id),
          ),
          _playHandoff.appBarSlot(canPlay ? playAll : null),
        ],
      ),
      body: Column(
        children: [
          if (!_loading &&
              _error != null &&
              (_detail != null || _tracks != null))
            TextButton.icon(
              onPressed: () => _loadDetail(force: true),
              icon: const Icon(Icons.refresh),
              label: const Text('更新失败，保留当前内容 · 点击重试'),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refreshAll,
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null && _detail == null && _tracks == null
                  ? _buildError(context)
                  : NotificationListener<ScrollMetricsNotification>(
                      onNotification: (notification) {
                        if (notification.depth == 0) {
                          _playHandoff.geometryChanged();
                        }
                        return false;
                      },
                      child: CustomScrollView(
                        key: PageStorageKey('online-detail-${widget.work.id}'),
                        controller: _scrollController,
                        slivers: [
                          SliverPadding(
                            padding: EdgeInsets.only(
                              left: UiSpacing.large,
                              top: UiSpacing.small,
                              right: UiSpacing.large,
                              bottom:
                                  UiSpacing.large +
                                  MediaQuery.paddingOf(context).bottom,
                            ),
                            sliver: SliverMainAxisGroup(
                              slivers: [
                                SliverToBoxAdapter(
                                  child: RetainedDetailHeader(
                                    child: _playHandoff.watchHeader(
                                      Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          // 沉浸式封面：宽至屏宽-32，4:3 实测比例零裁切。
                                          Center(
                                            child: LayoutBuilder(
                                              builder: (context, constraints) => SizedBox(
                                                width:
                                                    (constraints.maxWidth *
                                                            0.82)
                                                        .clamp(0, 430),
                                                child: AspectRatio(
                                                  aspectRatio: 4 / 3,
                                                  child: ClipRRect(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          UiRadii.cover,
                                                        ),
                                                    child: ArtworkImage(
                                                      identity: work.id,
                                                      image: ResizeImage(
                                                        CachedNetworkImageProvider(
                                                          mirror.api.coverUrl(
                                                            work.id,
                                                          ),
                                                        ),
                                                        width:
                                                            coverCacheWidthFor(
                                                              context,
                                                              constraints
                                                                  .maxWidth
                                                                  .clamp(0, 480)
                                                                  .toDouble(),
                                                            ),
                                                      ),
                                                      errorBuilder: (_, _, _) =>
                                                          ColoredBox(
                                                            color: scheme
                                                                .surfaceContainerHighest,
                                                            child: Icon(
                                                              Icons.album,
                                                              color: scheme
                                                                  .onSurfaceVariant,
                                                              size: 48,
                                                            ),
                                                          ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(
                                            height: UiSpacing.large,
                                          ),
                                          // 标题 + 免费翻译按钮（无官方译名时；实机需求 2026-09-02）。
                                          Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  work.title,
                                                  style: Theme.of(
                                                    context,
                                                  ).textTheme.titleLarge,
                                                  maxLines: null,
                                                  overflow:
                                                      TextOverflow.visible,
                                                ),
                                              ),
                                              if (!TranslationService.isMostlyChinese(
                                                work.title,
                                              ))
                                                _TitleTranslateButton(
                                                  translating: _translating,
                                                  translated:
                                                      _titleTranslation != null,
                                                  onPressed: _translateTitle,
                                                ),
                                            ],
                                          ),
                                          if (work.titleTranslation != null &&
                                              work
                                                  .titleTranslation!
                                                  .isNotEmpty) ...[
                                            const SizedBox(
                                              height: UiSpacing.xSmall,
                                            ),
                                            Text(
                                              work.titleTranslation!,
                                              style: TextStyle(
                                                fontSize: 13,
                                                color: scheme.onSurfaceVariant,
                                              ),
                                            ),
                                          ] else if (_titleTranslation !=
                                              null) ...[
                                            const SizedBox(
                                              height: UiSpacing.xSmall,
                                            ),
                                            Text(
                                              _titleTranslation!,
                                              style: TextStyle(
                                                fontSize: 14,
                                                color: scheme.primary,
                                              ),
                                            ),
                                          ],
                                          const SizedBox(
                                            height: UiSpacing.small,
                                          ),
                                          if (canPlay)
                                            _playHandoff.inlineButton(playAll),
                                          if ((work.sourceId ?? work.rjCode)
                                              .isNotEmpty)
                                            WorkStatusBar(
                                              serverWorkId: work.id,
                                              rjCode:
                                                  work.sourceId ?? work.rjCode,
                                              workTitle: work.title,
                                            ),
                                          Wrap(
                                            spacing: UiSpacing.small,
                                            children: [
                                              if (downloaded)
                                                TextButton.icon(
                                                  onPressed: _openLocalDetail,
                                                  icon: const Icon(
                                                    Icons.download_done,
                                                  ),
                                                  label: const Text('打开本地版'),
                                                ),
                                              if (_detail != null &&
                                                  !_tracksLoading &&
                                                  (_tracks?.isNotEmpty ??
                                                      false))
                                                TextButton.icon(
                                                  onPressed: _downloadAll,
                                                  icon: const Icon(
                                                    Icons.download_outlined,
                                                  ),
                                                  label: const Text('下载全部'),
                                                ),
                                            ],
                                          ),
                                          if (_tracks != null)
                                            _InfoLine(
                                              icon: Icons.music_note_outlined,
                                              text: _audioNodes.isEmpty
                                                  ? '没有音轨'
                                                  : '${_audioNodes.length} 个音轨',
                                            ),
                                          if (_audioNodes.isNotEmpty &&
                                              !canPlay)
                                            _InfoLine(
                                              icon: Icons.cloud_off,
                                              text: '音轨暂无可用来源 · 点击重试',
                                              onTap: () =>
                                                  _loadDetail(force: true),
                                            ),
                                          if (_audioNodes.isNotEmpty ||
                                              _subtitleLookupFailed)
                                            Align(
                                              alignment: Alignment.centerLeft,
                                              child: TextButton.icon(
                                                onPressed: _manageSubtitles,
                                                icon: const Icon(
                                                  Icons.subtitles_outlined,
                                                ),
                                                label: Text(subtitleStatus),
                                              ),
                                            ),
                                          if (work.siteCaptionLabel != null)
                                            SubtitleBadges(work: work),
                                          if (_localSubtitles.isNotEmpty)
                                            _localSubtitlePanel(
                                              matches.library,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                SliverList.list(
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            '文件',
                                            style: Theme.of(
                                              context,
                                            ).textTheme.titleMedium,
                                          ),
                                        ),
                                        TranslationToggleButton(
                                          isTranslated:
                                              _fileTreeTranslationVisible,
                                          isLoading: _fileTreeTranslating,
                                          progress: _fileTreeProgress,
                                          onPressed: _toggleFileTreeTranslation,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: UiSpacing.xSmall),
                                    if (_tracksLoading)
                                      const Padding(
                                        padding: EdgeInsets.all(
                                          UiSpacing.medium,
                                        ),
                                        child: Center(
                                          child: CircularProgressIndicator(),
                                        ),
                                      )
                                    else if (_tracks != null)
                                      _OnlineFileTree(
                                        key: ValueKey((
                                          widget.work.id,
                                          widget.work.sourceId,
                                        )),
                                        nodes: _tracks!,
                                        workKey: work.sourceId ?? work.rjCode,
                                        localSubtitles: _localSubtitles,
                                        flatAudioNodes: _audioNodes,
                                        onTrackTap: (node) =>
                                            unawaited(_playFrom(node)),
                                        displayName: _fileTreeDisplayName,
                                        audioSources: _audioSources,
                                        downloadedPreviews: _downloadedPreviews,
                                        filePaths: _onlinePaths,
                                      ),
                                    const SizedBox(height: UiSpacing.xLarge),
                                    Text(
                                      '作品资料',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleMedium,
                                    ),
                                    // 社团名可点 → 该社团全部作品（实机需求 2026-09-02）。
                                    _InfoLine(
                                      icon: Icons.group_outlined,
                                      text: work.circleName ?? '未知社团',
                                      onTap: work.circleId != null
                                          ? () => Navigator.of(context).push(
                                              MaterialPageRoute<void>(
                                                builder: (_) => Scaffold(
                                                  appBar: AppBar(
                                                    title: Text(
                                                      work.circleName ?? '社团作品',
                                                    ),
                                                  ),
                                                  body: OnlineWorksScreen(
                                                    circleId: work.circleId,
                                                    circleTitle:
                                                        work.circleName,
                                                  ),
                                                ),
                                              ),
                                            )
                                          : null,
                                    ),
                                    if (work.vas.isNotEmpty)
                                      _InfoLine(
                                        icon: Icons.mic_outlined,
                                        text: 'CV：${work.vas.join(' / ')}',
                                      ),
                                    if ((work.averageRating ?? 0) > 0 ||
                                        work.ratingCount != null ||
                                        work.dlCount != null ||
                                        work.reviewCount != null)
                                      _InfoLine(
                                        icon: Icons.star_outline,
                                        text: [
                                          if (work.averageRating
                                              case final double rating
                                              when rating > 0)
                                            '★${rating.toStringAsFixed(1)}',
                                          if (work.ratingCount
                                              case final int count)
                                            '$count 评价',
                                          if (work.dlCount case final int count)
                                            '$count 销量',
                                          if (work.reviewCount
                                              case final int count)
                                            '$count 评论',
                                        ].join(' · '),
                                      ),
                                    if (work.release != null)
                                      _InfoLine(
                                        icon: Icons.calendar_today_outlined,
                                        text:
                                            '发行：${work.release!.year}-${work.release!.month.toString().padLeft(2, '0')}-${work.release!.day.toString().padLeft(2, '0')}',
                                      ),
                                    if (_availableEditions.isNotEmpty)
                                      _editions(work),
                                    if (_subtitleCount > 0)
                                      _InfoLine(
                                        icon: Icons.subtitles_outlined,
                                        text: '含字幕（$_subtitleCount 个字幕文件）',
                                      ),
                                    if (_lyricCount > 0)
                                      _InfoLine(
                                        icon: Icons.lyrics_outlined,
                                        text: '含歌词',
                                      ),
                                    if (work.tags.isNotEmpty) ...[
                                      const SizedBox(height: UiSpacing.medium),
                                      Wrap(
                                        spacing: UiSpacing.xSmall,
                                        runSpacing: UiSpacing.xSmall,
                                        children: [
                                          for (final tag in work.tags.take(12))
                                            ActionChip(
                                              label: Text(
                                                tag,
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                ),
                                              ),
                                              visualDensity:
                                                  VisualDensity.compact,
                                              materialTapTargetSize:
                                                  MaterialTapTargetSize
                                                      .shrinkWrap,
                                              // 点标签 → asmr.one 标签搜索（用户需求）。
                                              onPressed: () =>
                                                  Navigator.of(context).push(
                                                    MaterialPageRoute<void>(
                                                      builder: (context) =>
                                                          TagFilterScreen(
                                                            tag: tag,
                                                            online: true,
                                                          ),
                                                    ),
                                                  ),
                                            ),
                                        ],
                                      ),
                                    ],
                                    if (work.description != null &&
                                        work.description!.isNotEmpty) ...[
                                      const SizedBox(height: UiSpacing.medium),
                                      Text(
                                        work.description!,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                    ],
                                    const SizedBox(height: UiSpacing.large),
                                    // 评论区（默认收起；实机需求 2026-09-02）。
                                    CommentSection(
                                      workId: work.id,
                                      rjCode: work.sourceId,
                                    ),
                                    const SizedBox(height: UiSpacing.small),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  void _openLocalDetail() {
    final library = context.read<LibraryProvider>();
    final local = library.works
        .where(
          (w) =>
              w.onlineWorkId == widget.work.id ||
              canonicalWorkKey(w.rjCode) ==
                  canonicalWorkKey(widget.work.sourceId ?? widget.work.rjCode),
        )
        .firstOrNull;
    if (local == null) return;
    final openLocal = widget.onOpenLocal;
    if (openLocal != null) {
      openLocal(local);
      return;
    }
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (context) => WorkDetailScreen(work: local),
      ),
    );
  }

  Widget _buildError(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(UiSpacing.xLarge),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.cloud_off, size: 64, color: scheme.onSurfaceVariant),
            const SizedBox(height: UiSpacing.medium),
            Text('详情加载失败', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: UiSpacing.large),
            FilledButton.icon(
              onPressed: () => _loadDetail(force: true),
              icon: const Icon(Icons.refresh),
              label: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoLine extends StatelessWidget {
  const _InfoLine({required this.icon, required this.text, this.onTap});

  final IconData icon;
  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: UiSpacing.xSmall),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(UiRadii.list),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              size: UiIconSize.standard,
              color: onTap != null ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: UiSpacing.small),
            Expanded(
              child: Text(
                text,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: onTap != null
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (onTap != null)
              Icon(
                Icons.chevron_right,
                size: UiIconSize.standard,
                color: scheme.primary,
              ),
          ],
        ),
      ),
    );
  }
}

/// 在线文件树（目录可折叠；展开内容紧跟所属文件夹，音轨行点按流播）。
class _OnlineFileTree extends StatefulWidget {
  const _OnlineFileTree({
    super.key,
    required this.nodes,
    required this.onTrackTap,
    this.workKey,
    this.localSubtitles = const [],
    required this.flatAudioNodes,
    this.displayName,
    required this.audioSources,
    required this.downloadedPreviews,
    this.filePaths = const {},
  });

  final List<OnlineFileNode> nodes;

  final Map<OnlineFileNode, OnlineAudioSource> audioSources;
  final Set<String> downloadedPreviews;
  final Map<OnlineFileNode, String> filePaths;
  final ValueChanged<OnlineFileNode> onTrackTap;

  final String? workKey;
  final List<SubtitleEntry> localSubtitles;

  /// 整棵树扁平化后的音轨列表（根实例计算，逐层透传；序号与播放队列一致）。
  final List<OnlineFileNode> flatAudioNodes;

  /// 文件名显示函数（外层注入译文切换逻辑；null = 原文）。
  final String Function(String original)? displayName;

  @override
  State<_OnlineFileTree> createState() => _OnlineFileTreeState();
}

class _OnlineFileTreeState extends State<_OnlineFileTree>
    with AutomaticKeepAliveClientMixin {
  final _expanded = <Object>{};
  Object? _animated;
  List<Object> _crumbs = const [];
  bool _pickedMode = false;
  late FileTreeMode _mode;
  late List<_OnlineBrowserEntry> _roots;
  final _entries = <Object, _OnlineBrowserEntry>{};
  int _subtitleFiles = 0;

  @override
  void initState() {
    super.initState();
    _indexTree();
  }

  @override
  void didUpdateWidget(covariant _OnlineFileTree oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.nodes, widget.nodes)) _indexTree();
  }

  void _indexTree() {
    _entries.clear();
    _animated = null;
    _subtitleFiles = 0;
    var maxDepth = 0;
    List<_OnlineBrowserEntry> wrap(
      List<OnlineFileNode> nodes,
      Object? parent,
      int depth,
    ) {
      final duplicates = <(String, String), int>{};
      return [
        for (final node in sortedOnlineFiles(nodes))
          () {
            if (depth > maxDepth) maxDepth = depth;
            if (!node.isFolder && _isPreviewable(node.title)) _subtitleFiles++;
            final path = widget.filePaths[node];
            final signature = (node.type, node.title);
            // A display key is never passed to matchers, download, or playback.
            final Object key =
                path ??
                (
                  parent,
                  signature,
                  duplicates.update(signature, (n) => n + 1, ifAbsent: () => 0),
                );
            final children = node.isFolder
                ? wrap(node.children, key, depth + 1)
                : const <_OnlineBrowserEntry>[];
            final entry = _OnlineBrowserEntry(
              node,
              key,
              parent,
              depth,
              children,
            );
            _entries[key] = entry;
            return entry;
          }(),
      ];
    }

    _roots = wrap(widget.nodes, null, 0);
    if (!_pickedMode) {
      _mode = maxDepth >= 4 ? FileTreeMode.browse : FileTreeMode.tree;
    }
    _expanded.retainWhere(_entries.containsKey);
    Object? parent;
    for (var i = 0; i < _crumbs.length; i++) {
      final entry = _entries[_crumbs[i]];
      if (entry == null || !entry.node.isFolder || entry.parent != parent) {
        _crumbs = _crumbs.take(i).toList();
        break;
      }
      parent = entry.key;
    }
  }

  @override
  bool get wantKeepAlive => true;

  /// 可预览的字幕/歌词扩展名。
  static bool _isPreviewable(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.srt') ||
        lower.endsWith('.vtt') ||
        lower.endsWith('.lrc') ||
        lower.endsWith('.ass') ||
        lower.endsWith('.ssa') ||
        lower.endsWith('.sbv') ||
        lower.endsWith('.ttml') ||
        lower.endsWith('.lyric');
  }

  /// 在线视频预览：用流播 URL 交给 VideoPreviewScreen。
  Future<void> _previewVideo(BuildContext context, OnlineFileNode node) async {
    final mirror = context.read<MirrorProvider>();
    final url = mirror.api.nodeStreamUrl(node);
    if (!context.mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VideoPreviewScreen.network(url: url, title: node.title),
      ),
    );
  }

  /// 在线字幕预览：拉取文件文本后进预览页。
  Future<void> _previewSubtitle(
    BuildContext context,
    OnlineFileNode node,
  ) async {
    final mirror = context.read<MirrorProvider>();
    final url = mirror.api.nodeStreamUrl(node);
    try {
      final response = await Dio().get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: mirror.api.mediaHeadersFor(url),
          receiveTimeout: const Duration(seconds: 25),
        ),
      );
      if (!context.mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SubtitlePreviewScreen(
            source: SubtitlePreviewSource(
              title: node.title,
              textContent: response.data,
            ),
          ),
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('字幕加载失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final treeMode = _mode == FileTreeMode.tree;
    final here = _crumbs.isEmpty ? null : _entries[_crumbs.last];
    final visible = here?.children ?? _roots;
    final audioPaths = widget.flatAudioNodes
        .map((n) => widget.filePaths[n]!)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FileTreeToolbar(
          summary: '${widget.flatAudioNodes.length} 音轨 · $_subtitleFiles 字幕/歌词',
          mode: _mode,
          onMode: (mode) => setState(() {
            _mode = mode;
            _pickedMode = true;
            _animated = null;
          }),
          onExpandAll: () => setState(() {
            _expanded.addAll(
              _entries.values
                  .where((entry) => entry.node.isFolder)
                  .map((entry) => entry.key),
            );
            _animated = null;
          }),
          onCollapseAll: () => setState(() {
            _expanded.clear();
            _animated = null;
          }),
          onUp: _crumbs.isEmpty
              ? null
              : () => setState(
                  () => _crumbs = _crumbs.take(_crumbs.length - 1).toList(),
                ),
        ),
        if (!treeMode)
          FileTreeBreadcrumbs(
            labels: [
              '根目录',
              for (final key in _crumbs) _label(_entries[key]!.node.title),
            ],
            onSelect: (index) =>
                setState(() => _crumbs = _crumbs.take(index).toList()),
          ),
        if (visible.isEmpty && !treeMode || _roots.isEmpty)
          fileTreeEmptyDirectory(context)
        else
          ..._rows(
            treeMode ? _roots : visible,
            treeMode: treeMode,
            audioPaths: audioPaths,
          ),
      ],
    );
  }

  String _label(String name) => widget.displayName?.call(name) ?? name;

  Iterable<Widget> _rows(
    List<_OnlineBrowserEntry> entries, {
    required bool treeMode,
    required List<String> audioPaths,
  }) sync* {
    for (final entry in entries) {
      final node = entry.node;
      if (node.isFolder) {
        final expanded = treeMode && _expanded.contains(entry.key);
        yield FileTreeDirectoryRow(
          key: ValueKey(entry.key),
          identity: entry.key,
          title: _label(node.title),
          original: node.title,
          statText: entry.audioCount > 0
              ? '${entry.audioCount} 轨'
              : '${entry.children.length} 项',
          depth: entry.depth,
          treeMode: treeMode,
          expanded: expanded,
          animate: _animated == entry.key,
          onOpen: (pointer) => setState(() {
            if (treeMode) {
              if (!_expanded.add(entry.key)) _expanded.remove(entry.key);
              _animated = pointer ? entry.key : null;
            } else {
              _crumbs = [..._crumbs, entry.key];
              _animated = null;
            }
          }),
        );
        if (expanded) {
          yield* _rows(entry.children, treeMode: true, audioPaths: audioPaths);
        }
        continue;
      }
      final filePath = widget.filePaths[node];
      final hasRemote =
          node.hash?.isNotEmpty == true ||
          node.mediaStreamUrl?.isNotEmpty == true;
      final source = widget.audioSources[node];
      final remoteAction = filePath != null && hasRemote;
      final depth = treeMode ? entry.depth : 0;
      final isVideo = classifyFile(node.title) == FileClass.video;
      yield FileTreeDepthGuides(
        key: ValueKey(entry.key),
        count: fileTreeGuideCount(depth),
        child: _SubtitleBadgeTile(
          node: node,
          workKey: widget.workKey,
          hasLocalSubtitle:
              node.isAudio &&
              filePath != null &&
              widget.localSubtitles.isNotEmpty &&
              matchSubtitlePath(
                    filePath,
                    widget.localSubtitles,
                    pathOf: (e) => e.relativePath.isEmpty
                        ? e.matchingName
                        : e.relativePath,
                    nameOf: (e) => e.matchingName,
                    audioPaths: audioPaths,
                    allowNumberedAlignment: true,
                  ) !=
                  null,
          filePath: filePath,
          indent: fileTreeIndent(depth) + UiSpacing.xLarge,
          depthLabel: depth > 6 ? 'L${depth + 1}' : null,
          displayName: widget.displayName,
          isPreviewable: _isPreviewable(node.title),
          isVideo: isVideo,
          downloaded:
              source?.local != null ||
              widget.downloadedPreviews.contains(filePath),
          onPreview: remoteAction
              ? () => _previewSubtitle(context, node)
              : null,
          onImagePreview: remoteAction ? () => _previewImage(node) : null,
          onVideoPreview: remoteAction && isVideo
              ? () => _previewVideo(context, node)
              : null,
          onPlay: source == null ? null : () => widget.onTrackTap(node),
          stripExt: _stripExt,
        ),
      );
    }
  }

  void _previewImage(OnlineFileNode node) {
    final api = context.read<MirrorProvider>().api;
    final url = api.nodeStreamUrl(node);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImagePreviewScreen.network(
          url: url,
          title: node.title,
          headers: api.mediaHeadersFor(url),
        ),
      ),
    );
  }

  String _stripExt(String name) {
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  /// 非音频文件类型徽章（颜色区分，用户建议）。
}

class _OnlineBrowserEntry {
  _OnlineBrowserEntry(
    this.node,
    this.key,
    this.parent,
    this.depth,
    this.children,
  ) : audioCount = node.isAudio
          ? 1
          : children.fold(0, (sum, child) => sum + child.audioCount);
  final OnlineFileNode node;
  final Object key;
  final Object? parent;
  final int depth, audioCount;
  final List<_OnlineBrowserEntry> children;
}

/// 标题翻译小按钮（在线详情页）。
class _TitleTranslateButton extends StatelessWidget {
  const _TitleTranslateButton({
    required this.translating,
    required this.translated,
    required this.onPressed,
  });

  final bool translating;
  final bool translated;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      onPressed: translating ? null : onPressed,
      icon: translating
          ? SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: scheme.primary,
              ),
            )
          : Icon(
              Icons.g_translate,
              size: 22,
              color: translated ? scheme.primary : scheme.onSurfaceVariant,
            ),
      tooltip: translated ? '显示原文' : '翻译标题',
    );
  }
}

/// The same restrained file vocabulary as the local tree.
class _SubtitleBadgeTile extends StatelessWidget {
  const _SubtitleBadgeTile({
    required this.node,
    this.workKey,
    this.filePath,
    this.hasLocalSubtitle = false,
    required this.indent,
    this.depthLabel,
    required this.displayName,
    required this.isPreviewable,
    required this.isVideo,
    this.downloaded = false,
    required this.onPreview,
    required this.onVideoPreview,
    required this.onPlay,
    required this.stripExt,
    required this.onImagePreview,
  });
  final OnlineFileNode node;
  final String? workKey, filePath;
  final bool hasLocalSubtitle, isPreviewable, isVideo, downloaded;
  final double indent;
  final String? depthLabel;
  final String Function(String)? displayName;
  final VoidCallback? onPreview, onImagePreview, onVideoPreview, onPlay;
  final String Function(String) stripExt;
  @override
  Widget build(BuildContext context) {
    final ext = '.${node.title.split('.').last.toLowerCase()}';
    final kind = isVideo
        ? WorkFileKind.video
        : node.isAudio
        ? WorkFileKind.audio
        : isPreviewable
        ? (ext == '.lrc' || ext == '.lyric'
              ? WorkFileKind.lyric
              : WorkFileKind.subtitle)
        : imageExtensions.contains(ext) || node.type == 'image'
        ? WorkFileKind.image
        : WorkFileKind.other;
    final player = context.watch<AudioPlayerProvider>();
    final track = player.currentTrack;
    final current =
        kind == WorkFileKind.audio &&
        track != null &&
        canonicalWorkKey(track.rjCode) == canonicalWorkKey(workKey) &&
        filePath != null &&
        track.relativePath == filePath;
    final name = kind == WorkFileKind.audio ? stripExt(node.title) : node.title;
    return WorkFileRow(
      dense: true,
      name: displayName?.call(name) ?? name,
      kind: kind,
      indent: indent,
      current: current,
      playing: player.isPlaying,
      metadata: [
        ?depthLabel,
        if (node.size case final int bytes)
          bytes >= 1024 * 1024
              ? '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB'
              : '${(bytes / 1024).toStringAsFixed(0)} KB',
        if (downloaded) '已下载',
        if (kind == WorkFileKind.audio && onPlay == null) '不可播放 · 请刷新文件树',
        if (kind == WorkFileKind.audio && hasLocalSubtitle) '字幕库已匹配',
      ],
      onTap: switch (kind) {
        WorkFileKind.audio => onPlay,
        WorkFileKind.video => onVideoPreview,
        WorkFileKind.lyric || WorkFileKind.subtitle => onPreview,
        WorkFileKind.image => onImagePreview,
        WorkFileKind.other => null,
      },
    );
  }
}
