import 'dart:io';
import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../models/net_meta.dart';
import '../models/online_models.dart';
import '../providers/mirror_provider.dart';
import '../providers/preferences_provider.dart';
import '../models/audio_track.dart';
import '../models/work.dart';
import '../models/subtitle_entry.dart';
import '../services/net_meta_service.dart';
import '../services/app_log.dart';
import '../services/privacy_mode.dart';
import '../services/local_caption_links.dart';
import '../services/subtitle_matcher.dart';
import '../services/preview_kind.dart';
import '../services/translation_service.dart';
import '../services/work_identity.dart';
import '../providers/audio_provider.dart';
import '../providers/library_provider.dart';
import '../providers/subtitle_library_provider.dart';
import '../utils/playback_helpers.dart';
import '../utils/cover_loading.dart';
import '../utils/ui_tokens.dart';
import '../widgets/subtitle_match_panel.dart';
import '../widgets/comment_section.dart';
import '../widgets/work_status_bar.dart';
import '../widgets/translation_toggle_button.dart';
import 'image_preview_screen.dart';
import 'video_preview_screen.dart';
import 'subtitle_preview_screen.dart';
import 'subtitle_library_tab.dart';
import '../widgets/copyable_text.dart';
import '../widgets/enhanced_work_card.dart';
import '../widgets/file_tree_view.dart';
import '../widgets/detail_play_handoff.dart';
import '../widgets/work_detail_cover.dart';
import '../widgets/artwork_image.dart';
import 'audio_player_screen.dart';
import 'online_work_detail_screen.dart';
import 'playlists_screen.dart' show showAddToPlaylistDialog;
import 'tag_filter_screen.dart';

/// 本地作品详情页（PRD §5.5，骨架 = OfflineWorkDetailScreen + WorkDetailScreen
/// 视觉规格；网络参考区 M4 里程碑引入，当前页面 100% 本地信息）。
class WorkDetailScreen extends StatefulWidget {
  const WorkDetailScreen({super.key, required this.work, this.onClose});

  final Work work;
  final VoidCallback? onClose;

  @override
  State<WorkDetailScreen> createState() => _WorkDetailScreenState();
}

class _WorkDetailScreenState extends State<WorkDetailScreen> {
  List<FileNode> _nodes = const [];
  final _scrollController = ScrollController();
  late final _playHandoff = DetailPlayHandoff(_scrollController);
  List<FileNode>? _audioNodes;
  bool _subtitleLookupFailed = false;
  bool _subtitleLookupPending = false;
  String? _subtitleWorkKey;
  (List<FileNode>, List<SubtitleEntry>)? _subtitleCountInputs;
  int _matchedAudio = 0;

  // ---- 标题翻译（实机需求 2026-09-02）----
  String? _titleTranslation;
  bool _titleTranslating = false;

  Future<void> _translateTitle() async {
    if (_titleTranslating) return;
    if (_titleTranslation != null) {
      // 再点切换回原文。
      setState(() => _titleTranslation = null);
      return;
    }
    setState(() => _titleTranslating = true);
    final (tag, payload) = await TranslationService.attemptOne(
      widget.work.title,
    );
    if (!mounted) return;
    setState(() {
      _titleTranslation = tag == TranslationService.okTag ? payload : null;
      _titleTranslating = false;
    });
    _translationFeedback(tag, payload);
  }

  /// 翻译没出译文时要说出来：以前「端点挂了」和「本来就是中文」都显示成
  /// 无变化，端点挂了时用户只看到「点了没反应」（v1.7.3 实机反馈）。
  void _translationFeedback(String tag, String payload) {
    if (tag == TranslationService.okTag) return;
    final message = tag == TranslationService.errorTag
        ? '翻译没成功：$payload'
        : '这句没能译出差异（可能是译名已中文或纯编号），保持原文';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
    );
  }

  /// 批量翻译结果说明：整批不可用→报错；没内容可译→说清楚（不再静默）。
  void _batchFeedback(BatchTranslation batch) {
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

  // ---- CV 名翻译（实机需求 2026-09-02）----
  final Map<String, String> _cvTranslations = {};
  bool _cvTranslating = false;

  Future<void> _translateCvs(List<String> vas) async {
    if (_cvTranslating || vas.isEmpty) return;
    setState(() => _cvTranslating = true);
    final batch = await TranslationService.translateBatchDetailed(vas);
    if (!mounted) return;
    setState(() {
      _cvTranslations
        ..clear()
        ..addAll(batch.map);
      _cvTranslating = false;
    });
    _batchFeedback(batch);
  }

  // ---- 文件树文件名翻译（kikoflu 同款；仅非中文生效）----
  final Map<String, String> _fileTreeTranslations = {};
  bool _fileTreeShowTranslation = false;
  bool _fileTreeTranslating = false;
  String _fileTreeProgress = '';

  Future<void> _toggleFileTreeTranslation() async {
    if (_fileTreeTranslating) return;
    if (_fileTreeTranslations.isNotEmpty) {
      setState(() => _fileTreeShowTranslation = !_fileTreeShowTranslation);
      return;
    }
    if (_nodes.isEmpty) return;
    setState(() {
      _fileTreeTranslating = true;
      _fileTreeShowTranslation = true;
    });
    final names = _nodes
        .map(
          (n) => n.isSubtitleFile || n.isImageFile || n.isVideoFile
              ? n.name
              : n.displayName,
        )
        .where((n) => n.isNotEmpty)
        .toList();
    final batch = await TranslationService.translateBatchDetailed(
      names,
      onProgress: (done, total) {
        if (mounted) setState(() => _fileTreeProgress = '$done/$total');
      },
    );
    if (!mounted) return;
    setState(() {
      _fileTreeTranslations
        ..clear()
        ..addAll(batch.map);
      _fileTreeTranslating = false;
      _fileTreeProgress = '';
    });
    _batchFeedback(batch);
  }

  String _fileTreeDisplayName(String original) =>
      _fileTreeShowTranslation && _fileTreeTranslations.containsKey(original)
      ? _fileTreeTranslations[original]!
      : original;
  NetMeta? _netMeta;
  bool _netMetaLoading = false;

  /// 封面兜底回写后的最新作品对象（覆盖 widget.work 显示）。
  Work? _workOverride;

  /// 网络相关推荐（asmr.one 同社团，M5 用户需求）。
  List<OnlineWork> _onlineRelated = [];

  /// 会话级相关推荐缓存（同一 RJ 5 分钟内不重复拉取，2026-09-04）。
  static final Map<int, (DateTime, List<OnlineWork>)> _relatedCache = {};

  int _localSubtitleRevision = -1;
  int _subtitleRequest = 0;
  List<SubtitleEntry> _localSubtitles = const [];
  String? _diagnosticLayout;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final media = MediaQuery.of(context);
    final layout =
        '${media.size.width}x${media.size.height} dpr=${media.devicePixelRatio} font=${media.textScaler.scale(16) / 16} privacy=${context.watch<PrivacyModeStore>().current.coverShouldBlur}';
    if (layout != _diagnosticLayout) {
      _diagnosticLayout = layout;
      AppLog.instance.context('Detail', 'work=${widget.work.rjCode} $layout');
    }
    final library = context.watch<SubtitleLibraryProvider>();
    _loadSubtitleEntries(library);
  }

  void _loadSubtitleEntries(SubtitleLibraryProvider library) {
    final key = (_workOverride ?? widget.work).rjCode;
    if (library.revision == _localSubtitleRevision && key == _subtitleWorkKey) {
      return;
    }
    _localSubtitleRevision = library.revision;
    if (_subtitleWorkKey != key) _localSubtitles = const [];
    _subtitleWorkKey = key;
    final request = ++_subtitleRequest;
    _subtitleLookupFailed = false;
    _subtitleLookupPending = true;
    unawaited(
      library
          .entriesForWork(key)
          .then((entries) {
            if (!mounted || request != _subtitleRequest) return;
            setState(() {
              _localSubtitles = entries;
              _subtitleLookupFailed = false;
              _subtitleLookupPending = false;
            });
          })
          .catchError((Object e) {
            debugPrint('[Local] 字幕索引暂不可用：$e');
            if (!mounted || request != _subtitleRequest) return;
            setState(() {
              _subtitleLookupFailed = true;
              _subtitleLookupPending = false;
            });
          }),
    );
  }

  @override
  void initState() {
    super.initState();
    AppLog.instance.context(
      'Detail',
      'open work=${widget.work.rjCode} id=${widget.work.id}',
    );
    _loadNodes();
    _loadNetMeta();
  }

  @override
  void dispose() {
    _playHandoff.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadNodes() async {
    final library = context.read<LibraryProvider>();
    final nodes = await library.nodesOf(widget.work);
    // 附加字幕/图片文件节点（预览用，不进播放队列）。
    final extraNodes = _scanPreviewFiles(nodes);
    if (mounted) {
      setState(() {
        _nodes = associateLocalCaptionNodes(
          {
            for (final n in [...nodes, ...extraNodes]) n.relativePath: n,
          }.values.toList(),
        );
        _audioNodes = _nodes
            .where(
              (node) =>
                  !node.isDirectory &&
                  !node.isSubtitleFile &&
                  !node.isImageFile &&
                  !node.isVideoFile &&
                  node.filePath != null,
            )
            .toList();
      });
    }
  }

  /// 扫描作品目录下的字幕（.srt/.vtt/.lrc）与图片文件构造预览节点。
  ///
  /// 图片不含封面文件（封面由详情头图展示）；2026-09-02 用户需求：
  /// 文件树内浏览非封面图片（类似打开歌词）。
  List<FileNode> _scanPreviewFiles(List<FileNode> indexed) {
    final result = <FileNode>[];
    final root = Directory(widget.work.rootPath);
    if (!root.existsSync()) return result;
    // 已作为音轨 sidecar 关联的文件不重复列（树上按节点相对路径去重）。
    final existingPaths = indexed
        .where((n) => !n.isDirectory)
        .map((n) => n.relativePath)
        .toSet();
    // 排除已用作封面的本地文件。
    final coverPath = widget.work.coverPath;
    try {
      final entities = root.listSync(recursive: true);
      for (final entity in entities) {
        if (entity is! File) continue;
        final kind = classifyPreviewFile(entity);
        final isImage = kind.isImage;
        final isSubtitle = kind.isSubtitle;
        final isVideo = kind.isVideo;
        if (isVideo && entity.lengthSync() < 1024) continue; // 空壳跳过
        if (!isImage && !isSubtitle && !isVideo) continue;
        if (coverPath != null &&
            coverPath.isNotEmpty &&
            entity.path == coverPath) {
          continue; // 封面不进文件树。
        }
        final rel = p.relative(entity.path, from: root.path);
        if (existingPaths.contains(rel)) continue;
        final parent = p.dirname(rel) == '.' ? '' : p.dirname(rel);
        result.add(
          FileNode(
            id: -entity.path.hashCode,
            workId: widget.work.id,
            isDirectory: false,
            name: p.basename(entity.path),
            relativePath: rel,
            parentPath: parent,
            filePath: entity.path,
            isSubtitleFile: isSubtitle,
            isImageFile: isImage,
            isVideoFile: isVideo,
          ),
        );
      }
    } catch (_) {
      // 目录不可读时静默。
    }
    return result;
  }

  /// M11 网络参考信息（PRD §5.5：本地信息优先，网络参考只补充显示在下方独立区块）。
  /// 下拉刷新（T-F05 本地版）：网络参考信息与库内记录**并行**重取。
  ///
  /// 说明：这里"文件树"这一源走的是数据库重读（`reloadWork`）——
  /// 按单个作品重新扫描磁盘目录的能力目前项目里没有（只有整库 rescan），
  /// 所以本方法不会重扫文件，只刷新元数据与库内状态。
  Future<void> _refreshAll() async {
    final library = context.read<LibraryProvider>();
    final results = await Future.wait([
      _loadNetMeta(
        forceRefresh: true,
      ).then<Object?>((_) => 'meta').catchError((Object e) => e),
      library
          .reloadWork(widget.work.id)
          .then<Object?>((w) => w)
          .catchError((Object e) => e),
    ]);
    if (!mounted) return;
    final reloaded = results[1];
    if (reloaded is Work) {
      setState(() {
        _workOverride = reloaded;
        _loadSubtitleEntries(context.read<SubtitleLibraryProvider>());
      });
    }
    final metaResult = results[0];
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          metaResult is String ? '已刷新（网络参考信息 + 库内记录）' : '刷新未完成：$metaResult',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _loadNetMeta({bool forceRefresh = false}) async {
    // 优先取补录后的覆盖对象（手动填写 RJ 后 widget.work 仍旧，
    // 实机反馈 2026-09-02：补录后不拉取）。
    final effective = _workOverride ?? widget.work;
    final rjCode = effective.rjCode;
    if (rjCode == null) return; // 未识别 RJ 的作品无参考信息。
    // 偏好开关：网络元数据关闭时不拉取（PRD 验收：关开关后零请求）。
    if (!forceRefresh && !context.read<PreferencesProvider>().metaEnabled) {
      return;
    }
    // 缓存快路径：已有元数据（含 noResult）直接展示，不闪烁/不再请求
    //（2026-09-04 反馈：每次进详情都像在重新拉取）。
    if (!forceRefresh) {
      final db = context.read<LibraryProvider>().database;
      final cached = db == null ? null : await db.queryNetMeta(rjCode);
      if (!mounted) return;
      if (cached != null) {
        setState(() {
          _netMeta = cached.noResult ? null : cached;
          _netMetaLoading = false;
        });
        if (!cached.noResult) await _loadOnlineRelated();
        if (!cached.needsRefresh() && cached.netVas.isNotEmpty) return;
      }
    }
    setState(() => _netMetaLoading = true);
    try {
      final meta = await context.read<NetMetaService>().getMeta(
        rjCode,
        forceRefresh: forceRefresh,
      );
      if (mounted) {
        // 网络封面可能已落盘回写（PRD 封面降级链），重新读作品对象刷新显示。
        final fresh = await context.read<LibraryProvider>().reloadWork(
          widget.work.id,
        );
        if (!mounted) return;
        setState(() {
          _netMeta = meta;
          if (fresh != null) _workOverride = fresh;
        });
      }
      // 网络相关推荐：能拉到元数据的作品 → asmr.one 同社团作品。
      if (meta != null && !meta.noResult) {
        await _loadOnlineRelated();
      }
    } catch (e) {
      // 网络参考 best-effort：失败静默不显示（PRD 决策 4）；但记录原因便于诊断。
      debugPrint('[NetMeta] 详情页拉取失败: $e');
    } finally {
      if (mounted) setState(() => _netMetaLoading = false);
    }
  }

  /// 网络相关推荐（asmr.one 同社团；本地推荐在前、网络补充在后）。
  Future<void> _loadOnlineRelated() async {
    try {
      final mirror = context.read<MirrorProvider>();
      final effective = _workOverride ?? widget.work;
      final numeric = int.tryParse(
        (effective.rjCode ?? '').replaceFirst(
          RegExp('^(RJ|BJ|VJ)', caseSensitive: false),
          '',
        ),
      );
      if (numeric == null) return;
      final cached = _relatedCache[numeric];
      if (cached != null &&
          DateTime.now().difference(cached.$1).inSeconds < 300) {
        if (mounted) setState(() => _onlineRelated = cached.$2);
        return;
      }
      final detail = await mirror.api.getWork(numeric);
      final circleId = detail.circleId;
      if (circleId == null) return;
      final related = await mirror.api.getCircleWorks(circleId, pageSize: 12);
      final filtered = related
          .where((w) => w.id != numeric)
          .toList(growable: false);
      final picked = filtered.take(10).toList(growable: false);
      _relatedCache[numeric] = (DateTime.now(), picked);
      if (mounted) {
        setState(() => _onlineRelated = picked);
      }
    } catch (_) {
      // 网络推荐 best-effort：失败静默（本地推荐仍显示）。
    }
  }

  /// 未识别 RJ 作品：手动填写 RJ 号（触发元数据/封面拉取，2026-09-02）。
  Future<void> _promptSetRj() async {
    final controller = TextEditingController();
    final rj = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('填写 RJ 号'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '如 123456 或 RJ123456（可直接填数字）',
            helperText:
                '文件夹内无 RJ 信息时手动补充；直接填数字即可，'
                '自动补 RJ 前缀',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    debugPrint(
      '[SetRJ] 用户输入: ${rj == null ? 'null' : '[$rj]'} '
      '(workId=${widget.work.id})',
    );
    // 允许直接填数字（自动补 RJ 前缀，2026-09-02 用户需求）。
    String? normalized = rj;
    if (normalized != null) {
      if (RegExp(r'^\d{4,}$').hasMatch(normalized.trim())) {
        normalized = 'RJ${normalized.trim()}';
      }
    }
    if (normalized == null ||
        !RegExp(r'^rj\d{4,}$', caseSensitive: false).hasMatch(normalized)) {
      debugPrint('[SetRJ] 格式校验失败');
      if (rj != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('RJ 号格式应为 RJ + 数字，如 RJ123456')),
        );
      }
      return;
    }
    final library = context.read<LibraryProvider>();
    try {
      await library.setWorkRjCode(widget.work.id, normalized);
      debugPrint('[SetRJ] DB 写入成功 $normalized');
    } catch (e) {
      debugPrint('[SetRJ] DB 写入异常: $e');
    }
    if (!mounted) return;
    final fresh = await context.read<LibraryProvider>().reloadWork(
      widget.work.id,
    );
    if (mounted && fresh != null) {
      setState(() {
        _workOverride = fresh;
        _loadSubtitleEntries(context.read<SubtitleLibraryProvider>());
      });
    }
    // 拉取元数据/封面 + 在线相关推荐；完成后反馈。
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已保存 RJ：$normalized，正在拉取网络信息…'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
    await _loadNetMeta(forceRefresh: true);
    if (!mounted) return;
    final meta = _netMeta;
    if (meta != null && !meta.noResult) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('已拉取网络信息（社团/CV/封面等）'),
          duration: Duration(seconds: 2),
        ),
      );
    } else if (meta != null && meta.noResult) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '该 RJ 在 asmr.one / DLsite 暂未查到网络信息，可稍后在'
            '「网络参考信息」处重试',
          ),
          duration: Duration(seconds: 3),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('网络信息拉取失败（请检查网络/代理后重试）'),
          duration: Duration(seconds: 3),
        ),
      );
    }
    unawaited(_loadOnlineRelated());
    if (!mounted) return;
    final again = await context.read<LibraryProvider>().reloadWork(
      widget.work.id,
    );
    if (mounted && again != null) {
      setState(() => _workOverride = again);
    }
  }

  void _openPlayer(List<AudioTrack> tracks, int initialIndex) {
    final audio = context.read<AudioPlayerProvider>();
    if (AudioPlayerScreen.open(Navigator.of(context), context: context)) {
      unawaited(audio.playTracks(tracks, initialIndex: initialIndex));
    }
  }

  /// 播放全部：整个作品所有音轨，从第一首开始。
  Future<void> _playAll() async {
    final tracks = tracksOf(widget.work, _nodes);
    if (tracks.isEmpty) return;
    _openPlayer(tracks, 0);
  }

  /// 目录播放入口：递归播放该目录下全部音轨（含子目录），从第一首开始。
  Future<void> _playFolder(FileNode folder) async {
    final tracks = tracksUnderDirectoryOf(
      widget.work,
      _nodes,
      folder.relativePath,
    );
    if (tracks.isEmpty) return;
    _openPlayer(tracks, 0);
  }

  /// 按节点精确定位播放（实机 bug 修复：视觉序号 ≠ DB 序号导致点任何
  /// 音轨都播第一个；改为按 track.id 匹配，不依赖顺序）。
  Future<void> _playFromNode(FileNode node) async {
    if (node.isVideoFile) {
      // 视频 → 播放页（2026-09-03，类似图片/歌词预览）。
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              VideoPreviewScreen.local(path: node.filePath!, title: node.name),
        ),
      );
      return;
    }
    if (node.isImageFile) {
      // 图片 → 全屏浏览（实机需求 2026-09-02）。
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ImagePreviewScreen.local(filePath: node.filePath!),
        ),
      );
      return;
    }
    if (node.isSubtitleFile) {
      // 字幕/歌词文件 → 预览（实机需求 2026-09-02）。
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SubtitlePreviewScreen(
            source: SubtitlePreviewSource(
              title: node.name,
              filePath: node.filePath,
            ),
          ),
        ),
      );
      return;
    }
    final tracks = tracksInDirectoryOf(widget.work, _nodes, node.parentPath);
    final index = tracks.indexWhere((t) => t.id == 'node_${node.id}');
    if (index < 0) return;
    if (!mounted) return;
    _openPlayer(tracks, index);
  }

  Future<void> _confirmRemove() async {
    final library = context.read<LibraryProvider>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('移出本地库'),
        content: Text('「${widget.work.title}」将从本地库移除（不删除源文件）。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('移出'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await library.removeWork(widget.work);
    if (mounted) {
      final close = widget.onClose;
      if (close != null) {
        close();
      } else {
        Navigator.of(context).pop();
      }
    }
  }

  String _formatTotalDuration(int seconds) {
    if (seconds < 60) return '$seconds 秒';
    if (seconds < 3600) return '${seconds ~/ 60} 分钟';
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    return m > 0 ? '$h 小时 $m 分钟' : '$h 小时';
  }

  void _manageSubtitles(String? workKey) {
    context.read<SubtitleLibraryProvider>().setKeyword(workKey ?? '');
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('字幕库')),
          body: const SubtitleLibraryTab(),
        ),
      ),
    );
  }

  String? _subtitleStatus(List<FileNode>? audio) {
    if (_subtitleLookupFailed) return '字幕库读取失败 · 管理字幕';
    if (audio == null || _subtitleLookupPending) return '正在确认字幕匹配';
    if (audio.isEmpty) return null;
    final inputs = (audio, _localSubtitles);
    if (_subtitleCountInputs != inputs) {
      _subtitleCountInputs = inputs;
      final paths = audio.map((node) => node.relativePath).toList();
      final matchedIds = <int>{};
      for (final node in audio) {
        final matched =
            node.subtitlePath != null ||
            node.lyricPath != null ||
            (_localSubtitles.isNotEmpty &&
                matchSubtitlePath(
                      node.relativePath,
                      _localSubtitles,
                      pathOf: (entry) => entry.relativePath.isEmpty
                          ? entry.matchingName
                          : entry.relativePath,
                      nameOf: (entry) => entry.matchingName,
                      audioPaths: paths,
                      allowNumberedAlignment: true,
                    ) !=
                    null);
        if (matched) matchedIds.add(node.id);
      }
      _matchedAudio = matchedIds.length;
    }
    // L7：多版本时按版本分别报命中数（与播放共用同一匹配入口）。
    final groups = <String, List<FileNode>>{};
    for (final node in audio) {
      groups.putIfAbsent(versionLabelOf(node), () => []).add(node);
    }
    if (groups.length > 1) {
      final paths = audio.map((node) => node.relativePath).toList();
      final parts = <String>[];
      for (final entry in groups.entries) {
        var hit = 0;
        for (final node in entry.value) {
          final matched =
              node.subtitlePath != null ||
              node.lyricPath != null ||
              (_localSubtitles.isNotEmpty &&
                  matchSubtitlePath(
                        node.relativePath,
                        _localSubtitles,
                        pathOf: (e) => e.relativePath.isEmpty
                            ? e.matchingName
                            : e.relativePath,
                        nameOf: (e) => e.matchingName,
                        audioPaths: paths,
                        allowNumberedAlignment: true,
                      ) !=
                      null);
          if (matched) hit++;
        }
        parts.add('${entry.key} $hit/${entry.value.length}');
      }
      return '字幕 ${parts.join(' · ')}';
    }
    if (_matchedAudio == 0) return '暂无已匹配的字幕或歌词 · 管理字幕';
    return '字幕 $_matchedAudio/${audio.length}${_matchedAudio == audio.length ? '' : ' · 管理字幕'}';
  }

  @override
  Widget build(BuildContext context) {
    _playHandoff.geometryChanged();
    final scheme = Theme.of(context).colorScheme;
    final baseWork = _workOverride ?? widget.work;
    final library = context.watch<LibraryProvider>();
    final meta = library.netMetaOf(baseWork) ?? _netMeta;
    final netTitle = meta?.netTitle;
    final useNetTitle =
        netTitle != null &&
        netTitle.isNotEmpty &&
        isBareWorkTitle(baseWork.title, baseWork.rjCode);
    final work = baseWork.copyWith(
      hasLyric: baseWork.hasLyric || _nodes.any((n) => n.lyricPath != null),
      hasSubtitle:
          baseWork.hasSubtitle || _nodes.any((n) => n.subtitlePath != null),
      title: useNetTitle ? netTitle : baseWork.title,
      circleName: meta?.netCircle ?? baseWork.circleName,
      vasNames: {...baseWork.vasNames, ...?meta?.netVas}.toList(),
    );
    final related = library.relatedWorks(work);
    final audioNodes = _audioNodes;
    final canPlay = audioNodes?.isNotEmpty ?? false;
    final knownDuration =
        audioNodes != null &&
            audioNodes.isNotEmpty &&
            audioNodes.every((node) => (node.durationSeconds ?? 0) > 0)
        ? audioNodes.fold<int>(
            0,
            (total, node) => total + node.durationSeconds!,
          )
        : null;
    final subtitleStatus = _subtitleStatus(audioNodes);
    void playAll() => unawaited(_playAll());

    return Scaffold(
      appBar: AppBar(
        leading: widget.onClose == null
            ? null
            : BackButton(onPressed: widget.onClose),
        title: CopyableText(
          work.rjCode ?? '本地作品',
          selectable: false,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        actions: [
          _playHandoff.appBarSlot(canPlay ? playAll : null),
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'remove') unawaited(_confirmRemove());
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'remove', child: Text('移出本地库')),
            ],
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refreshAll,
        child: NotificationListener<ScrollEndNotification>(
          onNotification: (event) {
            if (event.depth == 0)
              AppLog.instance.context(
                'DetailScroll',
                'work=${work.rjCode} offset=${event.metrics.pixels.round()} extent=${event.metrics.maxScrollExtent.round()} nodes=${_nodes.length}',
              );
            return false;
          },
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (notification) {
              if (notification.depth == 0) _playHandoff.geometryChanged();
              return false;
            },
            child: CustomScrollView(
              key: PageStorageKey('work_detail_${work.id}'),
              controller: _scrollController,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.only(
                    left: UiSpacing.large,
                    right: UiSpacing.large,
                    top: UiSpacing.small,
                    bottom:
                        UiSpacing.large + MediaQuery.paddingOf(context).bottom,
                  ),
                  sliver: SliverMainAxisGroup(
                    slivers: [
                      SliverToBoxAdapter(
                        child: RetainedDetailHeader(
                          child: _playHandoff.watchHeader(
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // ① 封面框（沉浸式：宽至屏宽-32，4:3 实测封面比例零裁切）。
                                WorkDetailCover(
                                  key: ValueKey(work.id),
                                  work: work,
                                ),
                                const SizedBox(height: UiSpacing.large),

                                // ② 标题行：自适应换行完整显示（§4.7 强约束：无 ellipsis）+
                                //    非中文标题翻译（实机需求 2026-09-02）。
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        work.title,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.titleLarge,
                                        maxLines: null,
                                        overflow: TextOverflow.visible,
                                      ),
                                    ),
                                    if (TranslationService.isMostlyChinese(
                                      work.title,
                                    ))
                                      const SizedBox.shrink()
                                    else
                                      _TitleTranslateButton(
                                        translating: _titleTranslating,
                                        translated: _titleTranslation != null,
                                        onPressed: _translateTitle,
                                      ),
                                  ],
                                ),
                                if (_titleTranslation != null) ...[
                                  const SizedBox(height: UiSpacing.xSmall),
                                  Text(
                                    _titleTranslation!,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.primary,
                                        ),
                                    maxLines: null,
                                  ),
                                ],
                                const SizedBox(height: UiSpacing.small),

                                if (canPlay) _playHandoff.inlineButton(playAll),
                                if (work.rjCode == null)
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton.icon(
                                      onPressed: _promptSetRj,
                                      icon: const Icon(Icons.edit_note),
                                      label: const Text('填写 RJ'),
                                    ),
                                  ),
                                // ②+ 作品状态条（想听/在听/听过/评分，2026-09-02）。
                                if (work.rjCode != null)
                                  WorkStatusBar(
                                    serverWorkId: work.onlineWorkId,
                                    workTitle: work.title,
                                    rjCode: work.rjCode!,
                                  ),

                                // ②++ 来源文件夹标签（2026-09-04：扫描根目录名即标签维度）。
                                if (work.rootPath.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(
                                      bottom: UiSpacing.xSmall,
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.folder_outlined,
                                          size: 14,
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.onSurfaceVariant,
                                        ),
                                        const SizedBox(width: 4),
                                        Flexible(
                                          child: Text(
                                            '来源：${context.read<LibraryProvider>().folderLabelOf(work)}',
                                            style: Theme.of(
                                              context,
                                            ).textTheme.bodySmall,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),

                                if (audioNodes != null)
                                  _InfoRow(
                                    label: canPlay
                                        ? '${audioNodes.length} 个音轨${knownDuration == null ? '' : ' · ${_formatTotalDuration(knownDuration)}'}'
                                        : '没有可播放的音轨',
                                    icon: Icons.music_note_outlined,
                                  ),
                                if (subtitleStatus != null)
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton.icon(
                                      onPressed: () => showSubtitleMatchPanel(
                                        context,
                                        work: work,
                                        audioNodes: audioNodes ?? const [],
                                        entries: _localSubtitles,
                                        onManageLibrary: () =>
                                            _manageSubtitles(work.rjCode),
                                      ),
                                      icon: const Icon(
                                        Icons.subtitles_outlined,
                                      ),
                                      label: Text(subtitleStatus),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),

                      SliverList.list(
                        children: [
                          _SectionHeader(
                            title: '文件',
                            trailing: TranslationToggleButton(
                              isTranslated: _fileTreeShowTranslation,
                              isLoading: _fileTreeTranslating,
                              progress: _fileTreeProgress,
                              onPressed: _toggleFileTreeTranslation,
                            ),
                          ),
                          FileTreeView(
                            key: ValueKey('local-tree-${work.id}'),
                            nodes: _nodes,
                            localSubtitles: _localSubtitles,
                            currentFilePath: context
                                .watch<AudioPlayerProvider>()
                                .currentTrack
                                ?.source,
                            playing: context
                                .watch<AudioPlayerProvider>()
                                .isPlaying,
                            onFolderPlay: (node) =>
                                unawaited(_playFolder(node)),
                            onTrackTap: (node) =>
                                unawaited(_playFromNode(node)),
                            onTrackLongPress: (node) {
                              if (node.isVideoFile ||
                                  node.isImageFile ||
                                  node.isSubtitleFile) {
                                return;
                              }
                              showAddToPlaylistDialog(context, work, node);
                            },
                            displayName: _fileTreeDisplayName,
                          ),
                          const SizedBox(height: UiSpacing.xLarge),
                          const _SectionHeader(title: '作品资料'),
                          if (work.vasNames.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  for (final cv in work.vasNames)
                                    ActionChip(
                                      label: Text('CV：$cv'),
                                      onPressed: () =>
                                          Navigator.of(context).push(
                                            MaterialPageRoute<void>(
                                              builder: (_) => TagFilterScreen(
                                                tag: cv,
                                                field: FilterField.vas,
                                              ),
                                            ),
                                          ),
                                    ),
                                ],
                              ),
                            ),
                          const SizedBox(height: UiSpacing.xSmall),
                          ExpansionTile(
                            key: PageStorageKey(
                              'local-file-location-${work.id}',
                            ),
                            tilePadding: EdgeInsets.zero,
                            leading: const Icon(
                              Icons.folder_outlined,
                              size: 18,
                            ),
                            title: Text(
                              '文件位置',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(0, 0, 0, 12),
                                child: SelectableText(
                                  work.rootPath,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ),
                          if (work.circleName != null) ...[
                            const SizedBox(height: UiSpacing.xSmall),
                            _InfoRow(
                              label: work.circleName!,
                              icon: Icons.group_outlined,
                            ),
                          ],

                          // ---- 网络参考信息（M11，PRD §5.5 ④–⑨：独立区块，辅助样式）----
                          if (!_netMetaLoading &&
                              _netMeta != null &&
                              _netMeta!.noResult) ...[
                            const SizedBox(height: UiSpacing.small),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: UiSpacing.xSmall,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.info_outline,
                                    size: 14,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: UiSpacing.xSmall),
                                  Expanded(
                                    child: Text(
                                      '该作品暂无可展示的网络信息（asmr.one / DLsite 均未收录或网络受限）',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.bodySmall,
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.refresh, size: 16),
                                    tooltip: '重试',
                                    onPressed: () =>
                                        _loadNetMeta(forceRefresh: true),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (_netMetaLoading)
                            const Padding(
                              padding: EdgeInsets.symmetric(
                                vertical: UiSpacing.medium,
                              ),
                              child: Center(
                                child: SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              ),
                            )
                          else if (_netMeta != null && !_netMeta!.noResult) ...[
                            const SizedBox(height: UiSpacing.small),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: UiSpacing.small,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '网络参考信息',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleMedium,
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.refresh, size: 18),
                                    tooltip: '刷新参考信息',
                                    onPressed: () =>
                                        _loadNetMeta(forceRefresh: true),
                                  ),
                                ],
                              ),
                            ),
                            // 网络标题：不限行完整显示（实机反馈 2026-09-02 截断）。
                            if (_netMeta!.netTitle != null &&
                                _netMeta!.netTitle != widget.work.title)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 2,
                                ),
                                child: Text(
                                  _netMeta!.netTitle!,
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                  maxLines: null,
                                ),
                              ),
                            // 社团：标签化可点 → 筛选本地所有该社团作品。
                            if (_netMeta!.netCircle != null &&
                                _netMeta!.netCircle != widget.work.circleName)
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: UiSpacing.xSmall,
                                ),
                                child: Wrap(
                                  spacing: UiSpacing.xSmall,
                                  runSpacing: UiSpacing.xSmall,
                                  children: [
                                    _RefChip(
                                      label: '社团：${_netMeta!.netCircle}',
                                      onTap: () => Navigator.of(context).push(
                                        MaterialPageRoute<void>(
                                          builder: (context) => TagFilterScreen(
                                            tag: _netMeta!.netCircle!,
                                            field: FilterField.circle,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            // CV：标签化可点（每个 CV 一个 chip）+ 整组翻译按钮。
                            if (_netMeta!.netVas.isNotEmpty) ...[
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: UiSpacing.xSmall,
                                ),
                                child: Row(
                                  children: [
                                    if (_netMeta!.netVas.any(
                                      (v) =>
                                          !TranslationService.isMostlyChinese(
                                            v,
                                          ),
                                    ))
                                      IconButton(
                                        onPressed: _cvTranslating
                                            ? null
                                            : () => _translateCvs(
                                                _netMeta!.netVas,
                                              ),
                                        icon: _cvTranslating
                                            ? SizedBox(
                                                width: 16,
                                                height: 16,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                      color: Theme.of(
                                                        context,
                                                      ).colorScheme.primary,
                                                    ),
                                              )
                                            : Icon(
                                                Icons.g_translate,
                                                size: 18,
                                                color: _cvTranslations.isEmpty
                                                    ? Theme.of(context)
                                                          .colorScheme
                                                          .onSurfaceVariant
                                                    : Theme.of(
                                                        context,
                                                      ).colorScheme.primary,
                                              ),
                                        tooltip: '翻译 CV 名',
                                      ),
                                  ],
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: UiSpacing.xSmall,
                                ),
                                child: Wrap(
                                  spacing: UiSpacing.xSmall,
                                  runSpacing: UiSpacing.xSmall,
                                  children: [
                                    for (final vas in _netMeta!.netVas)
                                      _RefChip(
                                        label:
                                            _cvTranslations[vas] ?? 'CV：$vas',
                                        onTap: () => Navigator.of(context).push(
                                          MaterialPageRoute<void>(
                                            builder: (context) =>
                                                TagFilterScreen(
                                                  tag: vas,
                                                  field: FilterField.vas,
                                                ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                            if (_netMeta!.netRelease != null)
                              _RefLine(
                                label:
                                    '发行：${_netMeta!.netRelease!.year}-${_netMeta!.netRelease!.month.toString().padLeft(2, '0')}-${_netMeta!.netRelease!.day.toString().padLeft(2, '0')}',
                              ),
                            if ((_netMeta!.netRateAverage ?? 0) > 0)
                              _RefLine(
                                label:
                                    '评分：★${_netMeta!.netRateAverage!.toStringAsFixed(1)}'
                                    '${_netMeta!.netRateCount == null ? '' : '（${_netMeta!.netRateCount} 评价）'}',
                              ),
                            if (_netMeta!.netTags.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: UiSpacing.xSmall,
                                ),
                                child: Wrap(
                                  spacing: UiSpacing.xSmall,
                                  runSpacing: UiSpacing.xSmall,
                                  children: [
                                    for (final tag in _netMeta!.netTags.take(
                                      12,
                                    ))
                                      ActionChip(
                                        label: Text(tag),
                                        visualDensity: VisualDensity.compact,
                                        materialTapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        // 点标签 → 过滤本地库同标签作品（用户需求）。
                                        onPressed: () =>
                                            Navigator.of(context).push(
                                              MaterialPageRoute<void>(
                                                builder: (context) =>
                                                    TagFilterScreen(tag: tag),
                                              ),
                                            ),
                                      ),
                                  ],
                                ),
                              ),
                            if (_netMeta!.netDescription != null &&
                                _netMeta!.netDescription!.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: UiSpacing.small,
                                ),
                                child: Text(
                                  // 不限行完整显示（实机反馈 2026-09-02）。
                                  _netMeta!.netDescription!,
                                  style: Theme.of(context).textTheme.bodySmall,
                                  maxLines: null,
                                ),
                              ),
                          ],

                          const SizedBox(height: UiSpacing.large),

                          // 评论区（DLsite/asmr.one，默认收起）。
                          if (work.rjCode != null) ...[
                            Builder(
                              builder: (context) {
                                final numeric = int.tryParse(
                                  work.rjCode!.replaceAll(
                                    RegExp(r'[^0-9]'),
                                    '',
                                  ),
                                );
                                if (numeric == null)
                                  return const SizedBox.shrink();
                                return CommentSection(
                                  workId: numeric,
                                  rjCode: work.rjCode,
                                );
                              },
                            ),
                            const SizedBox(height: UiSpacing.small),
                          ],

                          // ⑪ 推荐位：本地同社团在前 + asmr.one 同社团网络推荐补充
                          // （用户需求 2026-09-01：有 RJ 且能拉到信息的作品拉网络推荐）。
                          if (related.isNotEmpty ||
                              _onlineRelated.isNotEmpty) ...[
                            _SectionHeader(title: '相关推荐'),
                            SizedBox(
                              height: 190,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount:
                                    related.length + _onlineRelated.length,
                                separatorBuilder: (context, index) =>
                                    const SizedBox(width: UiSpacing.medium),
                                itemBuilder: (context, index) {
                                  if (index < related.length) {
                                    return _RelatedCard(work: related[index]);
                                  }
                                  return _OnlineRelatedCard(
                                    work:
                                        _onlineRelated[index - related.length],
                                  );
                                },
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ), // RefreshIndicator（T-F05 下拉刷新）
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.icon});

  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 22, color: scheme.onSurfaceVariant),
        const SizedBox(width: UiSpacing.small),
        Expanded(
          child: Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.trailing});

  final String title;

  /// 标题行右侧控件（如文件树翻译切换按钮）。
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: UiSpacing.small),
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
        ?trailing,
      ],
    );
  }
}

class _RelatedCard extends StatelessWidget {
  const _RelatedCard({required this.work});

  final Work work;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 120,
      child: InkWell(
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (context) => WorkDetailScreen(work: work),
            ),
          );
        },
        borderRadius: BorderRadius.circular(UiRadii.control),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 与在线推荐卡/详情页头图统一 4:3 横版（实机反馈：本地推荐
            // 封面竖版是遗留比例）。
            AspectRatio(
              aspectRatio: 4 / 3,
              child: WorkCover(work: work),
            ),
            const SizedBox(height: UiSpacing.xSmall),
            Text(
              work.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// 参考区信息行（辅助样式：12sp 次级色，PRD §5.1 信息分层总则）。
class _RefLine extends StatelessWidget {
  const _RefLine({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text(
        label,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

/// 网络相关推荐卡（asmr.one 同社团作品）。
class _OnlineRelatedCard extends StatelessWidget {
  const _OnlineRelatedCard({required this.work});

  final OnlineWork work;

  @override
  Widget build(BuildContext context) {
    final mirror = context.read<MirrorProvider>();
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 120,
      child: InkWell(
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (context) => OnlineWorkDetailScreen(work: work),
            ),
          );
        },
        borderRadius: BorderRadius.circular(UiRadii.control),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 4 / 3,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(UiRadii.cover),
                child: ArtworkImage(
                  identity: work.id,
                  image: ResizeImage(
                    CachedNetworkImageProvider(mirror.api.coverUrl(work.id)),
                    width: coverCacheWidthForColumns(context, columns: 2),
                  ),
                  errorBuilder: (_, _, _) => ColoredBox(
                    color: scheme.surfaceContainerHighest,
                    child: Icon(
                      Icons.album,
                      color: scheme.onSurfaceVariant,
                      size: 24,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: UiSpacing.xSmall),
            Text(
              work.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// 标题翻译小按钮（g 图标 + 译/原切换）。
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

/// 参考信息区可点 chip（社团/CV 标签化筛选入口）。
class _RefChip extends StatelessWidget {
  const _RefChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ActionChip(
      label: Text(label),
      labelStyle: Theme.of(
        context,
      ).textTheme.labelMedium?.copyWith(color: scheme.onSecondaryContainer),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      backgroundColor: scheme.secondaryContainer,
      onPressed: onTap,
    );
  }
}
