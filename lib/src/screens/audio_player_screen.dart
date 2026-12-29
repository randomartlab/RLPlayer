import 'dart:async';
import '../services/bookmark_store.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart' show LoopMode;
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../models/audio_track.dart';
import '../models/lyric.dart';
import '../providers/audio_provider.dart';
import '../providers/subtitle_library_provider.dart';
import '../services/lyric_translation.dart';
import '../services/subtitle_library_service.dart';
import '../services/subtitle_resolver.dart';
import '../providers/library_provider.dart';
import '../providers/preferences_provider.dart';
import '../models/work.dart';
import '../utils/artwork_pages.dart';
import '../utils/theme.dart';
import '../utils/ui_tokens.dart';
import '../widgets/player/artwork_stage.dart';
import '../widgets/player/lyric_view.dart';
import '../widgets/player/playlist_dialog.dart';
import '../widgets/playback_action_icon.dart';
import '../services/privacy_mode.dart';
import '../widgets/mini_player_visibility.dart';
import '../widgets/player/subtitle_offset_sheet.dart';
import '../widgets/work_status_sheet.dart';

/// 全屏播放器（KikoFlu `audio_player_screen.dart` Android 版骨架，PRD §5.6）。
///
/// M1 范围：大封面（0.4 屏高）、进度条（带时间气泡）、基础控制、
/// 歌词视图与 **seek 联动**、沉浸锁定模式。
/// 倍速 / 循环 / 睡眠定时 / 播放队列 / 悬浮字幕随 M5 补齐。
class AudioPlayerScreen extends StatefulWidget {
  const AudioPlayerScreen({super.key});

  /// Capture at activation time, before asynchronous queue preparation.
  static bool get keyboardActivation {
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    return keys.contains(LogicalKeyboardKey.enter) ||
        keys.contains(LogicalKeyboardKey.numpadEnter) ||
        keys.contains(LogicalKeyboardKey.space);
  }

  /// Return false only when this navigator already owns a player route.
  /// Callers with push-then-play ordering can skip the duplicate queue action.
  static bool open(
    NavigatorState navigator, {
    required BuildContext context,
    bool? fromKeyboard,
  }) {
    if (MiniPlayerController.hasPlayerRoute(navigator)) return false;
    final platform = Theme.of(context).platform;
    final route = switch (platform) {
      // Keep the framework detectors mounted, including before a gesture starts.
      TargetPlatform.android || TargetPlatform.iOS => MaterialPageRoute<void>(
        settings: const RouteSettings(
          name: MiniPlayerController.playerRouteName,
        ),
        builder: (_) => const AudioPlayerScreen(),
      ),
      _ => _DesktopPlayerRoute(
        instant:
            (fromKeyboard ?? keyboardActivation) ||
            MediaQuery.disableAnimationsOf(context),
      ),
    };
    MiniPlayerController.trackPlayerRoute(navigator, route);
    try {
      navigator.push(route);
    } catch (_) {
      MiniPlayerController.forgetPlayerRoute(navigator, route);
      rethrow;
    }
    return true;
  }

  @override
  State<AudioPlayerScreen> createState() => _AudioPlayerScreenState();
}

class _DesktopPlayerRoute extends MaterialPageRoute<void> {
  _DesktopPlayerRoute({required this.instant})
    : super(
        settings: const RouteSettings(
          name: MiniPlayerController.playerRouteName,
        ),
        builder: (_) => const AudioPlayerScreen(),
      );

  final bool instant;

  @override
  Duration get transitionDuration =>
      instant ? Duration.zero : UiMotion.playerRoute;

  @override
  Duration get reverseTransitionDuration =>
      instant ? Duration.zero : UiMotion.primary;

  // The incoming player supplies the only transition, with no parallax or
  // additional delegated motion on the route underneath it.
  @override
  DelegatedTransitionBuilder? get delegatedTransition => null;

  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) => false;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (instant || MediaQuery.disableAnimationsOf(context)) return child;
    final opacity = animation.drive(CurveTween(curve: UiMotion.entryCurve));
    return FadeTransition(
      opacity: opacity,
      child: AnimatedBuilder(
        animation: opacity,
        child: child,
        builder: (context, child) => Transform.translate(
          offset: Offset(0, UiSpacing.small * (1 - opacity.value)),
          child: child,
        ),
      ),
    );
  }
}

class _AudioPlayerScreenState extends State<AudioPlayerScreen>
    with SingleTickerProviderStateMixin {
  // 全局歌词控制器（provider 持有，悬浮歌词共用）。
  LyricController get _lyricController => audioProvider.lyricController;
  AudioPlayerProvider get audioProvider => context.read<AudioPlayerProvider>();
  final LyricPreviewThrottle _previewThrottle = LyricPreviewThrottle();
  final List<StreamSubscription<Duration?>> _durationSubs = [];
  StreamSubscription<Duration>? _positionSub;

  bool _showLyrics = false;

  /// 封面↔歌词 PageView 控制器（左右滑动互切）。
  late final PageController _coverLyricPageController = PageController(
    initialPage: _prefSubtitleDefault ? 1 : 0,
  );
  bool _immersive = false;
  final _coverSlot = GlobalKey();
  final _lyricSlot = GlobalKey();
  final _controlsFocus = FocusScopeNode(debugLabel: 'player controls');
  final _immersiveExitFocus = FocusNode(debugLabel: 'exit immersive');
  late final _controlsOpacity = AnimationController(
    vsync: this,
    value: 1,
    duration: UiMotion.primary,
  );
  bool _reduceMotion = false;
  bool _restoreControlFocus = false;

  /// 偏好：默认显示字幕（打开播放器直接进歌词/字幕视图）。
  bool _prefSubtitleDefault = false;

  /// 画面舞台：当前作品的所有可切换画面页（封面第一，随后是作品目录里的图片）。
  List<ArtworkPage> _artworkPages = const [];
  int _artworkIndex = 0;

  /// 作品身份键（本地作品 id，缺失时回退到音轨 source）；变了才重建画面列表。
  Object? _galleryKey;
  bool _galleryResolved = false;

  /// 每次换作品自增：作为 [ArtworkStage] 的 key，让内层翻页从第 0 页重来。
  int _galleryGeneration = 0;

  /// 异步取节点列表的令牌；换作品后迟到的结果据此丢弃。
  int _galleryLoadToken = 0;
  LibraryProvider? _artworkLibrary;
  bool _isDragging = false;
  double _dragValue = 0.0;
  Duration _position = Duration.zero;
  Duration? _duration;

  @override
  void initState() {
    super.initState();
    _prefSubtitleDefault = context.read<PreferencesProvider>().subtitleDefault;
    if (_prefSubtitleDefault) _showLyrics = true;
    final audio = context.read<AudioPlayerProvider>();
    _audioRef = audio;
    _duration = audio.duration;
    _position = audio.handler.player.position;
    _positionSub = audio.positionStream.listen((position) {
      if (mounted && !_isDragging) {
        setState(() => _position = position);
      }
    });
    _durationSubs.add(
      audio.durationStream.listen((duration) {
        if (mounted && duration != null) {
          setState(() => _duration = duration);
        }
      }),
    );
    _lastTtsNotice = audio.ttsNotice;
    audio.addListener(_onTtsNoticeChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShowResumePrompt());
  }

  String? _lastTtsNotice;
  AudioPlayerProvider? _audioRef;

  /// 配音失败时弹一条提示（原声已由 provider 恢复）。
  void _onTtsNoticeChanged() {
    if (!mounted) return;
    final audio = context.read<AudioPlayerProvider>();
    final notice = audio.ttsNotice;
    if (notice == null || notice == _lastTtsNotice) return;
    _lastTtsNotice = notice;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(notice), duration: const Duration(seconds: 3)),
    );
  }

  /// 冷启动恢复会话后询问「继续播放 / 从头播放」。
  Future<void> _maybeShowResumePrompt() async {
    if (!mounted) return;
    final audio = context.read<AudioPlayerProvider>();
    if (!audio.resumePromptPending) return;
    final position = audio.resumePromptPosition;
    final title = audio.currentTrack?.title ?? '上次的音频';
    final minutes = position.inMinutes;
    final seconds = position.inSeconds % 60;
    final where = '$minutes:${seconds.toString().padLeft(2, '0')}';
    final chose = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('继续上次播放？'),
        content: Text('「$title」上次听到 $where。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('restart'),
            child: const Text('从头播放'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('continue'),
            child: const Text('继续听'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (chose == 'restart') {
      await audio.restartFromBeginning();
    } else {
      audio.acceptResumePrompt();
    }
  }

  /// 声音书签：在当前位置打点 / 跳到已有点 / 删除。
  void _openBookmarks(AudioTrack? track) {
    final audio = context.read<AudioPlayerProvider>();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _BookmarkSheet(
        track: track,
        position: _position,
        onSeek: (pos) => audio.seek(pos),
      ),
    );
  }

  Future<void> _handleAbLoopTap(AudioPlayerProvider audio) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (audio.abLoopActive) {
      audio.clearABLoop();
      messenger?.showSnackBar(
        const SnackBar(content: Text('已清除 A–B 循环'), duration: Duration(seconds: 2)),
      );
      return;
    }
    if (audio.abLoopPendingStart == null) {
      audio.markABStart();
      final a = audio.abLoopPendingStart ?? Duration.zero;
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            'A 点已设在 ${_fmtDuration(a)}，播到想要的位置再点一次设 B 点',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }
    audio.markABEnd();
    if (audio.abLoopActive) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            'A–B 循环：${_fmtDuration(audio.abLoopStart!)} → ${_fmtDuration(audio.abLoopEnd!)}',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    } else {
      messenger?.showSnackBar(
        const SnackBar(
          content: Text('B 点离 A 点太近（至少 0.5 秒），换个位置再点'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  static String _fmtDuration(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced && !_reduceMotion) _controlsOpacity.value = _immersive ? 0 : 1;
    _reduceMotion = reduced;
    final library = _maybeLibrary();
    if (!identical(library, _artworkLibrary)) {
      _artworkLibrary?.removeListener(_onArtworkLibraryChanged);
      _artworkLibrary = library;
      library?.addListener(_onArtworkLibraryChanged);
    }
    _syncArtworkGallery();
  }

  LibraryProvider? _maybeLibrary() {
    try {
      return Provider.of<LibraryProvider>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  /// 音轨所属的本地作品：优先用 track.workId；旧会话没有该字段，或库重建后
  /// id 失效时，按作品根路径是否包含音轨文件来回找。
  int? _resolveWorkId(AudioTrack? track, LibraryProvider? library) {
    if (track == null || library == null) return null;
    final id = track.workId;
    if (id != null && library.works.any((w) => w.id == id)) return id;
    final source = track.source;
    if (source.isEmpty || source.startsWith('http') || source.startsWith('asset:')) {
      return null;
    }
    final src = p.normalize(source);
    for (final work in library.works) {
      final root = p.normalize(work.rootPath);
      if (src == root || p.isWithin(root, src)) return work.id;
    }
    return null;
  }

  Work? _workById(LibraryProvider library, int id) {
    for (final work in library.works) {
      if (work.id == id) return work;
    }
    return null;
  }

  /// 作品变了才重置画面列表；同一作品换音轨（不同版本音频）保留当前插画页。
  void _syncArtworkGallery() {
    final track = audioProvider.currentTrack;
    final library = _maybeLibrary();
    final workId = _resolveWorkId(track, library);
    final Object key = workId ?? track?.source ?? '';
    if (_galleryResolved && key == _galleryKey) return;
    _galleryResolved = true;
    _galleryKey = key;
    _galleryGeneration++;
    _artworkIndex = 0;
    final token = ++_galleryLoadToken;
    // 首帧先给封面（或网络封面 / 占位），目录图片等节点查询回来再补上。
    _artworkPages = buildArtworkPages(
      coverPath: track?.artworkPath,
      coverUrl: track?.artworkUrl,
      nodes: const [],
    );
    final work = workId == null ? null : _workById(library!, workId);
    if (work != null) unawaited(_loadWorkImages(work, token));
  }

  Future<void> _loadWorkImages(Work work, int token) async {
    final library = _maybeLibrary();
    if (library == null) return;
    List<FileNode> nodes;
    try {
      nodes = await library.nodesOf(work);
    } catch (_) {
      // 读节点失败时保留封面一页，不打断播放。
      return;
    }
    if (!mounted || token != _galleryLoadToken) return;
    final track = audioProvider.currentTrack;
    setState(() {
      _artworkPages = buildArtworkPages(
        coverPath: (work.coverPath?.isNotEmpty ?? false)
            ? work.coverPath
            : track?.artworkPath,
        coverUrl: track?.artworkUrl,
        nodes: nodes,
      );
    });
  }

  /// 库刷新（重扫到新插画、换封面）后重新取当前作品的图片；
  /// 作品没变，所以不重置已选中的画面页。
  void _onArtworkLibraryChanged() {
    if (!mounted) return;
    final track = audioProvider.currentTrack;
    final library = _maybeLibrary();
    final workId = _resolveWorkId(track, library);
    if (workId == null || library == null) return;
    final work = _workById(library, workId);
    if (work == null) return;
    unawaited(_loadWorkImages(work, ++_galleryLoadToken));
  }

  void _setImmersive(bool value) {
    if (value == _immersive) return;
    if (value) _restoreControlFocus = _controlsFocus.hasFocus;
    setState(() => _immersive = value);
    final target = value ? 0.0 : 1.0;
    if (_reduceMotion) {
      _controlsOpacity.value = target;
    } else {
      unawaited(
        _controlsOpacity.animateTo(
          target,
          duration: value ? UiMotion.exit : UiMotion.primary,
          curve: UiMotion.entryCurve,
        ),
      );
    }
    if (_restoreControlFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _immersive != value) return;
        if (value) {
          _immersiveExitFocus.requestFocus();
        } else {
          _controlsFocus.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _audioRef?.removeListener(_onTtsNoticeChanged);
    _controlsOpacity.dispose();
    _controlsFocus.dispose();
    _immersiveExitFocus.dispose();
    _coverLyricPageController.dispose();

    _positionSub?.cancel();
    for (final sub in _durationSubs) {
      sub.cancel();
    }
    _artworkLibrary?.removeListener(_onArtworkLibraryChanged);
    super.dispose();
  }

  String? get _subtitleSourcePath =>
      audioProvider.subtitleSource.path ?? audioProvider.subtitleSource.url;
  String get _subtitleSourceName =>
      audioProvider.subtitleSource.displayName ??
      audioProvider.currentTrack?.matchingName ??
      '字幕';
  bool get _subtitleOverwritesLibrary =>
      audioProvider.subtitleSource.origin == SubtitleOrigin.library;

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  void _seekToFraction(double fraction) {
    final audio = context.read<AudioPlayerProvider>();
    final dur = _duration;
    if (dur == null || dur.inMilliseconds <= 0) return;
    unawaited(
      audio.seek(
        Duration(milliseconds: (fraction * dur.inMilliseconds).round()),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final audio = context.watch<AudioPlayerProvider>();
    final track = audio.currentTrack;
    final scheme = Theme.of(context).colorScheme;

    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final cover = _buildCover(context, track, landscape: landscape);
    final lyrics = KeyedSubtree(
      key: _lyricSlot,
      child: LyricView(
        controller: _lyricController,
        trackIdentity: track == null ? null : (track.id, track.source),
        positionStream: audio.positionStream,
        seekEventStream: audio.seekEvents,
        onSeekTo: (position) => unawaited(audio.seek(position)),
      ),
    );
    final page = Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: landscape,
          child: ExcludeFocus(
            excluding: landscape,
            child: TickerMode(
              enabled: !landscape,
              child: _buildPages(
                cover: cover,
                lyrics: lyrics,
                landscape: landscape,
              ),
            ),
          ),
        ),
        if (landscape) lyrics,
      ],
    );
    final controls = _buildContentColumn(
      context,
      audio,
      track,
      compactControls: landscape,
      page: page,
    );
    return PopScope<void>(
      canPop: !_immersive,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _immersive) _setImmersive(false);
      },
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: Stack(
          fit: StackFit.expand,
          children: [
            _controlLayer(
              child: FocusScope(
                node: _controlsFocus,
                child: Column(
                  children: [
                    _buildAppBar(context, audio, track),
                    Expanded(
                      child: SafeArea(
                        top: false,
                        child: LayoutBuilder(
                          builder: (context, bounds) {
                            final split = landscape
                                ? bounds.maxWidth * .4
                                : 0.0;
                            return Stack(
                              children: [
                                Positioned(
                                  left: 0,
                                  top: 0,
                                  bottom: 0,
                                  width: split,
                                  child: landscape && !_immersive
                                      ? Center(child: cover)
                                      : const SizedBox.shrink(),
                                ),
                                Positioned(
                                  left: split,
                                  top: 0,
                                  bottom: 0,
                                  right: 0,
                                  child: controls,
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // 沉浸层：退出的点按手势是画面舞台的祖先而不是盖在上面的兄弟。
            // 盖在上面会把 pointer 全吃掉，舞台里的横向翻页就收不到拖动了；
            // 作为祖先时纯点按归退出，一旦拖动则 PageView 在手势竞技场里胜出。
            Positioned.fill(
              child: _immersive
                  ? FocusableActionDetector(
                      focusNode: _immersiveExitFocus,
                      actions: {
                        ActivateIntent: CallbackAction<ActivateIntent>(
                          onInvoke: (_) => _setImmersive(false),
                        ),
                        ButtonActivateIntent:
                            CallbackAction<ButtonActivateIntent>(
                              onInvoke: (_) => _setImmersive(false),
                            ),
                      },
                      child: Semantics(
                        label: '退出沉浸模式',
                        button: true,
                        onTap: () => _setImmersive(false),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          excludeFromSemantics: true,
                          onTap: () => _setImmersive(false),
                          child: SafeArea(
                            child: Center(
                              child: ExcludeSemantics(child: cover),
                            ),
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controlLayer({required Widget child}) => ExcludeFocus(
    excluding: _immersive,
    child: ExcludeSemantics(
      excluding: _immersive,
      child: IgnorePointer(
        ignoring: _immersive,
        child: TooltipVisibility(
          visible: !_immersive,
          child: FadeTransition(opacity: _controlsOpacity, child: child),
        ),
      ),
    ),
  );

  Widget _buildAppBar(
    BuildContext context,
    AudioPlayerProvider audio,
    AudioTrack? track,
  ) {
    final theme = Theme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = theme.textTheme.labelLarge!;
    final subtitleStyle = theme.textTheme.bodySmall!;
    final titleHeight =
        scaler.scale(titleStyle.fontSize!) * (titleStyle.height ?? 1);
    final subtitleHeight =
        scaler.scale(subtitleStyle.fontSize!) * (subtitleStyle.height ?? 1);
    final labelsHeight = titleHeight + subtitleHeight + 3;
    final toolbarHeight = theme.appBarTheme.toolbarHeight ?? kToolbarHeight;
    final appBar = AppBar(
      toolbarHeight: labelsHeight > toolbarHeight
          ? labelsHeight
          : toolbarHeight,
      leading: IconButton(
        tooltip: '收起播放器',
        icon: const Icon(Icons.keyboard_arrow_down_rounded),
        onPressed: () => Navigator.of(context).maybePop(),
      ),
      systemOverlayStyle: Theme.of(context).brightness == Brightness.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      centerTitle: true,
      title: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '正在聆听',
            style: titleStyle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 3),
          Text(
            audio.subtitleLoading
                ? '正在匹配字幕'
                : switch (audio.subtitleSource.origin) {
                    SubtitleOrigin.library => '字幕库',
                    SubtitleOrigin.sidecar => '同目录字幕',
                    SubtitleOrigin.remoteUrl => '在线字幕',
                    SubtitleOrigin.manual => '手动字幕',
                    SubtitleOrigin.none =>
                      track?.source.startsWith('http') == true
                          ? '在线音频'
                          : '本地音频',
                  },
            style: subtitleStyle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
      actions: [
        IconButton(
          tooltip: '重新匹配字幕与歌词',
          icon: const Icon(Icons.subtitles_outlined),
          onPressed: audio.subtitleLoading ? null : audio.retrySubtitleMatch,
        ),
        TextButton(
          onPressed: () => showSpeedSheet(context),
          child: Text(
            '${audio.speed.toStringAsFixed(2)}×',
            style: AppTypography.of(
              context,
            ).timeSmall.copyWith(color: Theme.of(context).colorScheme.primary),
          ),
        ),
        IconButton(
          tooltip: '进入沉浸模式',
          icon: const Icon(Icons.fullscreen),
          onPressed: () => _setImmersive(true),
        ),
        IconButton(
          tooltip: '声音书签（打点）',
          icon: const Icon(Icons.bookmark_add_outlined),
          onPressed: () => _openBookmarks(track),
        ),
        IconButton(
          tooltip: '播放队列',
          icon: const Icon(Icons.queue_music_rounded),
          onPressed: () => showPlaylistDialog(context),
        ),
      ],
    );
    // Scaffold would normally impose this height; maintain the same status
    // bar and toolbar geometry while presenting the bar in the control layer.
    return SizedBox(
      height:
          AppBar.preferredHeightFor(context, appBar.preferredSize) +
          MediaQuery.paddingOf(context).top,
      child: appBar,
    );
  }

  Widget _buildPages({
    required Widget cover,
    required Widget lyrics,
    required bool landscape,
  }) => PageView(
    key: const ValueKey('player_mode_pages'),
    controller: _coverLyricPageController,
    allowImplicitScrolling: true,
    // 停在封面（画面）页时外层不让手势：画面舞台里还有一层横向翻页，
    // 水平滑动全部归它，滑到末张也不切模式。切到歌词页只走页签 / 点画面；
    // 到了歌词页才放开外层，右滑回画面。横屏与沉浸两栏同屏，不需要翻页。
    physics: landscape || _immersive || !_showLyrics
        ? const NeverScrollableScrollPhysics()
        : null,
    onPageChanged: (page) {
      if (!landscape && !_immersive) setState(() => _showLyrics = page == 1);
    },
    children: [
      _PlayerPage(
        child: ExcludeFocus(
          excluding: _showLyrics,
          child: !_immersive && !landscape
              ? Center(child: cover)
              : const SizedBox.shrink(),
        ),
      ),
      _PlayerPage(
        child: landscape
            ? const SizedBox.shrink()
            : ExcludeFocus(excluding: !_showLyrics, child: lyrics),
      ),
    ],
  );

  Widget _buildContentColumn(
    BuildContext context,
    AudioPlayerProvider audio,
    AudioTrack? track, {
    required bool compactControls,
    required Widget page,
  }) {
    final small = MediaQuery.sizeOf(context).height < 740;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compactControls ? 12 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: page),
          if (!compactControls)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (final (index, label) in const [(0, '封面'), (1, '歌词')])
                  TextButton(
                    onPressed: () => _showCoverLyricPage(index),
                    style: TextButton.styleFrom(
                      foregroundColor: (_showLyrics ? 1 : 0) == index
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: (_showLyrics ? 1 : 0) == index
                            ? FontWeight.w700
                            : FontWeight.w400,
                      ),
                    ),
                  ),
              ],
            ),
          const SizedBox(height: 8),
          // 标题区：本地音轨名自适应换行完整显示（PRD §4.7：无 ellipsis）。
          Text(
            context.watch<PrivacyModeStore>().current.titleOverride() ??
                track?.title ??
                '未在播放',
            style: Theme.of(context).textTheme.titleLarge,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (track?.artist != null &&
              !context.watch<PrivacyModeStore>().current.hidesArtist) ...[
            const SizedBox(height: UiSpacing.xSmall),
            Text(
              track!.artist!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          SizedBox(height: small || compactControls ? 4 : 12),
          _buildProgressBar(context, audio),
          SizedBox(height: small || compactControls ? 4 : 12),
          _buildControls(context, audio, compact: compactControls || small),
          SizedBox(height: compactControls ? 8 : 16),
        ],
      ),
    );
  }

  /// 画面舞台：maxWidth = 屏宽 − 24dp；maxHeight = 屏高 × 0.48；圆角 16dp。
  /// 竖屏封面模式（非沉浸）把画面放大到约占屏高四成，两侧只留 16dp。
  /// 封面与作品目录里的图片可横向切换；点按切到歌词视图；长按进入沉浸模式
  /// （PRD §4.6）。横屏左栏与沉浸层复用同一个舞台，三种位置互斥，因此同一时刻
  /// 只有一个 PageView 挂在这个舞台上。
  Widget _buildCover(
    BuildContext context,
    AudioTrack? track, {
    required bool landscape,
  }) {
    final mediaQuery = MediaQuery.of(context);
    final constraints = BoxConstraints(
      maxWidth: landscape && !_immersive
          ? double.infinity
          : mediaQuery.size.width - 24,
      maxHeight: _immersive || landscape
          ? double.infinity
          : mediaQuery.size.height * .48,
    );

    return KeyedSubtree(
      key: _coverSlot,
      child: ConstrainedBox(
        constraints: constraints,
        child: ArtworkStage(
          // key 只跟作品（generation）走：换作品时整个舞台重建、翻页归零；
          // 换布局（竖屏 / 横屏左栏 / 沉浸）不换 key，靠外层 _coverSlot 的
          // GlobalKey 把同一棵子树搬过去，图片元素与解码结果不重建。
          key: ValueKey('artwork_stage_$_galleryGeneration'),
          pages: _artworkPages,
          lyricController: _lyricController,
          initialPage: _artworkIndex,
          heroTag: 'audio_player_artwork_${track?.id ?? 'none'}',
          fallbackLabel: _immersive ? null : track?.rjCode ?? track?.artist,
          onPageChanged: (index) => _artworkIndex = index,
          onTap: _immersive || landscape
              ? null
              : () => _showCoverLyricPage(_showLyrics ? 0 : 1),
          onLongPress: _immersive || landscape
              ? null
              : () => _setImmersive(true),
          playing: audioProvider.isPlaying,
        ),
      ),
    );
  }

  /// 进度条：可拖拽 seek，带时间气泡；拖动中歌词实时预览（节流 50ms）。
  Widget _buildProgressBar(BuildContext context, AudioPlayerProvider audio) {
    final scheme = Theme.of(context).colorScheme;
    final displayPosition = _dragPosition();

    return Column(
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            // 圆角轨道（V-E05）+ inactive 收到 0.15：默认 track shape 两端是
            // 方的，4dp 高的进度条上看得到硬边；0.24 的未播段偏灰脏。
            trackShape: const RoundedRectSliderTrackShape(),
            activeTrackColor: scheme.primary,
            inactiveTrackColor: scheme.onSurfaceVariant.withValues(alpha: 0.15),
            thumbColor: scheme.primary,
            overlayColor: scheme.primary.withValues(alpha: 0.1),
          ),
          child: Slider(
            value: displayPosition.inMilliseconds.toDouble().clamp(
              0,
              (_duration ?? const Duration(seconds: 1)).inMilliseconds
                  .toDouble(),
            ),
            max: (_duration ?? const Duration(seconds: 1)).inMilliseconds
                .toDouble(),
            onChanged: (value) {
              setState(() {
                _isDragging = true;
                _dragValue = value;
              });
              // 拖动中歌词实时预览（≤ 50ms/次，PRD §5.6.4）。
              if (_previewThrottle.shouldUpdate()) {
                _lyricController.locateTo(
                  Duration(milliseconds: value.round()),
                );
              }
            },
            onChangeEnd: (value) {
              _seekToFraction(value / (_duration?.inMilliseconds ?? 1));
              setState(() => _isDragging = false);
            },
          ),
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                _formatDuration(displayPosition),
                style: AppTypography.of(context).timeSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Expanded(
              child: Text(
                _formatDuration(_duration ?? Duration.zero),
                style: AppTypography.of(context).timeSmall,
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// 封面/歌词翻页：页签与封面点击共用入口。
  ///
  /// Keep the portrait selection while landscape temporarily shows lyrics.
  void _showCoverLyricPage(int page) {
    if (_immersive || !_coverLyricPageController.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _coverLyricPageController.jumpToPage(page);
    } else {
      _coverLyricPageController.animateToPage(
        page,
        duration: UiMotion.primary,
        curve: UiMotion.entryCurve,
      );
    }
  }

  Duration _dragPosition() {
    final dur = _duration;
    if (!_isDragging || dur == null || dur.inMilliseconds <= 0) {
      return _position;
    }
    return Duration(milliseconds: _dragValue.round());
  }

  Widget _buildControls(
    BuildContext context,
    AudioPlayerProvider audio, {
    bool compact = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final iconSize = compact ? 26.0 : 30.0;
    final playButtonSize = compact ? 56.0 : 72.0;

    final backward = SizedBox.square(
      dimension: UiControlSize.standard,
      child: IconButton(
        iconSize: 24,
        tooltip: '后退10秒',
        icon: const Icon(Icons.replay_10),
        onPressed: () => _skipBy(audio, const Duration(seconds: -10)),
      ),
    );
    final forward = SizedBox.square(
      dimension: UiControlSize.standard,
      child: IconButton(
        iconSize: 24,
        tooltip: '前进10秒',
        icon: const Icon(Icons.forward_10),
        onPressed: () => _skipBy(audio, const Duration(seconds: 10)),
      ),
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final separateSeek =
            bounds.maxWidth < 4 * UiControlSize.standard + playButtonSize;
        return Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (!separateSeek) backward,
                SizedBox.square(
                  dimension: UiControlSize.standard,
                  child: IconButton(
                    iconSize: iconSize,
                    tooltip: '上一首',
                    icon: const Icon(Icons.skip_previous),
                    onPressed: audio.skipToPrevious,
                  ),
                ),
                // 播放主按钮：纯 Material 圆（实机反馈 FAB 呈现水印痕迹，
                // 改用无阴影无高亮层的自定义圆形按钮）。
                SizedBox(
                  width: playButtonSize,
                  height: playButtonSize,
                  child: Material(
                    color: scheme.primary,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      // 014：真实 provider 驱动，不乐观切换；一次点击一次回调。
                      onTap: () =>
                          audio.isPlaying ? audio.pause() : audio.play(),
                      child: Semantics(
                        button: true,
                        // 语义始终是下一动作；内部形变图标不再单独播报。
                        label: audio.isPlaying ? '暂停' : '播放',
                        // 内部图标不重复播报：读屏聚合到按钮单一标签。
                        excludeSemantics: true,
                        child: PlaybackActionIcon(
                          playing: audio.isPlaying,
                          size: 32,
                          color: scheme.onPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox.square(
                  dimension: UiControlSize.standard,
                  child: IconButton(
                    iconSize: iconSize,
                    tooltip: '下一首',
                    icon: const Icon(Icons.skip_next),
                    onPressed: audio.skipToNext,
                  ),
                ),
                if (!separateSeek) forward,
              ],
            ),
            // 悬浮字幕开关 / 睡眠定时占位（M5 完整实现）。
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  if (separateSeek) ...[backward, forward],
                  IconButton(
                    tooltip: _loopModeLabel(audio.loopMode),
                    icon: _loopModeIcon(audio.loopMode),
                    onPressed: () => audio.cycleLoopMode(),
                  ),
                  // 播放页不监听歌词控制器（换行是高频事件，整页重建代价太大），
                  // 所以只把这一个按钮包进 ListenableBuilder：偏移值变了就刷新
                  // 图标与 tooltip，其余部分不受影响。
                  ListenableBuilder(
                    listenable: _lyricController,
                    builder: (context, _) {
                      final offsetMs = _lyricController.offset.inMilliseconds;
                      return IconButton(
                        icon: Icon(
                          offsetMs == 0
                              ? Icons.align_horizontal_left_outlined
                              : Icons.align_horizontal_center,
                          color: offsetMs == 0
                              ? null
                              : Theme.of(context).colorScheme.primary,
                        ),
                        iconSize: UiIconSize.standard,
                        tooltip: offsetMs == 0
                            ? '字幕调轴'
                            : '字幕调轴（已偏移 $offsetMs ms）',
                        onPressed: _showOffsetSheet,
                      );
                    },
                  ),
                  // 整篇翻译 / 原译切换（T-B02）。
                  ListenableBuilder(
                    listenable: _lyricController,
                    builder: (context, _) {
                      final c = _lyricController;
                      return IconButton(
                        icon: c.translating
                            ? SizedBox.square(
                                dimension: UiIconSize.standard,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  value: c.translationTotal == 0
                                      ? null
                                      : c.translatedCount / c.translationTotal,
                                ),
                              )
                            : Icon(
                                c.showTranslated
                                    ? Icons.translate
                                    : Icons.text_fields_outlined,
                                color: c.hasTranslation
                                    ? Theme.of(context).colorScheme.primary
                                    : null,
                              ),
                        iconSize: UiIconSize.standard,
                        tooltip: c.translating
                            ? '翻译中 ${c.translatedCount}/${c.translationTotal}'
                            : c.hasTranslation
                            ? (c.showTranslated ? '显示原文' : '显示译文')
                            : '翻译整篇字幕',
                        onPressed: c.translating ? null : _translateOrToggle,
                      );
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.bookmark_border),
                    iconSize: UiIconSize.standard,
                    tooltip: '标记进度与评分',
                    onPressed: () => showWorkStatusSheetForTrack(
                      context,
                      audio.currentTrack,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.lyrics_outlined),
                    iconSize: UiIconSize.standard,
                    tooltip: '悬浮桌面歌词',
                    onPressed: () => _toggleFloatingLyric(context, audio),
                  ),
                  IconButton(
                    icon: Icon(
                      audio.sleepAt != null
                          ? Icons.bedtime
                          : Icons.bedtime_outlined,
                      color: audio.sleepAt != null
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                    iconSize: UiIconSize.standard,
                    tooltip: '睡眠定时',
                    onPressed: () => showSleepTimerSheet(context),
                  ),
                  // 中文配音总开关（v1.16）：开启后逐句朗读该行译文（无译文用原文）。
                  IconButton(
                    icon: Icon(
                      audio.ttsSpeaking
                          ? Icons.graphic_eq
                          : Icons.record_voice_over_outlined,
                      color: audio.ttsEnabled
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                    iconSize: UiIconSize.standard,
                    tooltip: audio.ttsEnabled ? '关闭中文配音' : '开启中文配音',
                    onPressed: () => audio.toggleTts(),
                  ),
                  // A–B 片段循环：第一次点设 A，第二次点设 B，再点清除。
                  IconButton(
                    icon: Icon(
                      Icons.sync,
                      color: audio.abLoopActive
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                    iconSize: UiIconSize.standard,
                    tooltip: audio.abLoopActive
                        ? '清除 A–B 循环'
                        : (audio.abLoopPendingStart != null ? '设 B 点' : '设 A 点（A–B 循环）'),
                    onPressed: () => _handleAbLoopTap(audio),
                    onLongPress: audio.abLoopActive ? audio.clearABLoop : null,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _loopModeIcon(LoopMode mode) {
    return switch (mode) {
      LoopMode.all => const Icon(Icons.repeat),
      LoopMode.one => const Icon(Icons.repeat_one),
      LoopMode.off => Icon(
        Icons.repeat,
        color: Theme.of(context).disabledColor,
      ),
    };
  }

  String _loopModeLabel(LoopMode mode) => switch (mode) {
    LoopMode.all => '列表循环',
    LoopMode.one => '单曲循环',
    LoopMode.off => '循环关闭',
  };

  /// 悬浮桌面歌词开关（PRD §5.6.7：默认关，首次开启引导授权）。
  Future<void> _toggleFloatingLyric(
    BuildContext context,
    AudioPlayerProvider audio,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    if (audio.floatingLyric.showing) {
      await audio.floatingLyric.hide();
      messenger.showSnackBar(
        const SnackBar(
          content: Text('悬浮歌词已关闭'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    final ok = await audio.floatingLyric.show();
    if (!mounted) return;
    if (ok) {
      // 立即推送当前行。
      unawaited(
        audio.floatingLyric.pushLyric(audio.lyricController.activeText),
      );
      messenger.showSnackBar(
        const SnackBar(
          content: Text('悬浮歌词已开启（可拖动，点击穿透）'),
          duration: Duration(seconds: 2),
        ),
      );
    } else {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('需要「显示在其他应用上层」权限，请在系统设置中授予后重试'),
          duration: Duration(seconds: 4),
        ),
      );
    }
  }

  /// 整篇翻译的请求序号：用户在翻译途中切歌时，旧结果必须丢弃，
  /// 否则 B 曲会显示 A 曲的译文（同一份按文本查表的映射，看着还挺像成功）。
  int _translationRequest = 0;

  /// 翻译按钮（T-B02）：已有译文就地切换，没有就整篇翻译。
  Future<void> _translateOrToggle() async {
    final controller = _lyricController;
    if (!controller.hasLyrics) {
      _snack('这条音轨没有字幕可翻译');
      return;
    }
    if (controller.toggleTranslation()) return;

    final audio = context.read<AudioPlayerProvider>();
    final trackId = audio.currentTrack?.id;
    final raw = controller.rawLyrics;
    if (raw == null || raw.isEmpty) return;

    final requestId = ++_translationRequest;
    controller.reportTranslation(running: true, done: 0, total: 0);
    final result = await translateLyrics(
      raw,
      batch: defaultBatch,
      onProgress: (done, total) {
        if (requestId == _translationRequest) {
          controller.reportTranslation(done: done, total: total);
        }
      },
    );
    if (!mounted) return;
    // 切歌或又发起了新翻译：这份结果已经不该显示了。
    if (requestId != _translationRequest ||
        context.read<AudioPlayerProvider>().currentTrack?.id != trackId) {
      return;
    }
    controller.reportTranslation(running: false);
    if (result.isEmpty) {
      _snack(
        result.error == null ? '没有需要翻译的内容（字幕已是中文）' : '翻译失败：${result.error}',
      );
      return;
    }
    controller.setTranslation(result.map);
    _snack(
      '已翻译 ${result.translatedCount}/${result.attempted} 句'
      '（未译到的行显示原文）',
    );
    await _maybeSaveBilingual(raw, result.map);
  }

  /// 按偏好把双语字幕存进字幕库。
  ///
  /// 存的是**原文 + 译文两行**，不是只存译文：只存译文会让原文永久丢失，
  /// 播放器里再也切不回原文。
  Future<void> _maybeSaveBilingual(Lyrics raw, Map<String, String> map) async {
    if (!context.read<PreferencesProvider>().autoSaveTranslation) return;
    final source = _subtitleSourcePath;
    if (source == null) {
      _snack('当前字幕没有可写回的文件，未存入字幕库');
      return;
    }
    try {
      final library = context.read<SubtitleLibraryProvider>();
      final entry = await saveAdjustedLyrics(
        lrcContent: raw.toBilingualLrc(map),
        sourcePath: source,
        sourceName: _subtitleSourceName.isEmpty ? '字幕' : _subtitleSourceName,
        db: library.dbProvider(),
      );
      await library.refresh();
      if (!mounted) return;
      _snack('双语字幕已存入字幕库：${entry.relativePath}');
    } on SubtitleLibraryException catch (e) {
      if (mounted) _snack('存入字幕库失败：${e.message}');
    } catch (e) {
      if (mounted) _snack('存入字幕库失败：$e');
    }
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 3)),
      );
  }

  /// 字幕调轴（T-B01）。
  Future<void> _showOffsetSheet() async {
    final controller = _lyricController;
    if (!controller.hasLyrics) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('这条音轨没有字幕可调'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    final source = _subtitleSourcePath;
    if (source == null) {
      // 走到这里说明字幕解析路径与来源记录脱节了（不可能同时成立），
      // 与其猜一个落盘名，不如说明原因。
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('当前字幕没有可写回的文件名，无法另存'),
          duration: Duration(seconds: 3),
        ),
      );
      return;
    }
    final saved = await SubtitleOffsetSheet.show(
      context,
      controller: controller,
      sourcePath: source,
      sourceName: _subtitleSourceName.isEmpty ? '字幕' : _subtitleSourceName,
      overwritesLibraryEntry: _subtitleOverwritesLibrary,
      persistOffset: context.read<AudioPlayerProvider>().persistSubtitleOffset,
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('调轴结果已存入字幕库'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  /// 快退 / 快进固定 10 秒（PRD §5.6.3）；走 seek 统一入口联动歌词。
  void _skipBy(AudioPlayerProvider audio, Duration delta) {
    var targetMs = _position.inMilliseconds + delta.inMilliseconds;
    final maxMs = _duration?.inMilliseconds ?? 0;
    if (targetMs < 0) targetMs = 0;
    if (targetMs > maxMs) targetMs = maxMs;
    unawaited(audio.seek(Duration(milliseconds: targetMs)));
  }
}

class _PlayerPage extends StatefulWidget {
  const _PlayerPage({required this.child});
  final Widget child;

  @override
  State<_PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<_PlayerPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}


/// 声音书签底部弹窗（v1.17）。
class _BookmarkSheet extends StatefulWidget {
  const _BookmarkSheet({
    required this.track,
    required this.position,
    required this.onSeek,
  });

  final AudioTrack? track;
  final Duration position;
  final Future<void> Function(Duration position) onSeek;

  @override
  State<_BookmarkSheet> createState() => _BookmarkSheetState();
}

class _BookmarkSheetState extends State<_BookmarkSheet> {
  final BookmarkStore _store = BookmarkStore.instance;
  final TextEditingController _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    _store.ensureLoaded().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final track = widget.track;
    if (track == null) return;
    final added = await _store.add(track, widget.position, note: _note.text);
    _note.clear();
    if (!mounted) return;
    setState(() {});
    if (added == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('书签已满（最多 500 条）'), duration: Duration(seconds: 2)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    final theme = Theme.of(context);
    final list = track == null ? const <SoundBookmark>[] : _store.forTrack(track.id);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 12,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('声音书签', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              track == null
                  ? '当前没有正在播放的音轨'
                  : '${track.title} · 当前位置 ${_fmt(widget.position)}',
              style: theme.textTheme.bodySmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _note,
                    enabled: track != null,
                    maxLength: 80,
                    decoration: const InputDecoration(
                      labelText: '备注（可选）',
                      hintText: '如「这里开始进入正题」',
                      isDense: true,
                      border: OutlineInputBorder(),
                      counterText: '',
                    ),
                    onSubmitted: (_) => _add(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: track == null ? null : _add,
                  icon: const Icon(Icons.add_location_alt_outlined),
                  label: const Text('打点'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (track != null && list.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text('这条音轨还没有书签。', style: theme.textTheme.bodySmall),
              ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.35,
              ),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final b in list)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.bookmark),
                      title: Text(
                        b.note.isEmpty ? '书签 ${_fmt(b.position)}' : b.note,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(_fmt(b.position)),
                      onTap: () {
                        Navigator.of(context).pop();
                        widget.onSeek(b.position);
                      },
                      trailing: IconButton(
                        tooltip: '删除书签',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          await _store.remove(b.id);
                          if (mounted) setState(() {});
                        },
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}
