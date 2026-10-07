import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart' show LoopMode;
import 'package:dio/dio.dart';
import 'package:provider/provider.dart';

import '../models/audio_track.dart';
import '../models/lyric.dart';
import '../providers/audio_provider.dart';
import '../providers/subtitle_library_provider.dart';
import '../services/scan_rules.dart';
import '../services/subtitle_formats.dart';
import '../services/lyric_translation.dart';
import '../services/subtitle_library_service.dart';
import '../services/subtitle_parser.dart';
import '../services/subtitle_resolver.dart';
import '../providers/preferences_provider.dart';
import '../utils/cover_loading.dart';
import '../utils/ui_tokens.dart';
import '../widgets/player/cover_lyric_line.dart';
import '../widgets/player/lyric_view.dart';
import '../widgets/player/playlist_dialog.dart';
import '../widgets/privacy_cover_blur.dart';
import '../widgets/player/subtitle_offset_sheet.dart';
import '../widgets/work_status_sheet.dart';

/// 全屏播放器（KikoFlu `audio_player_screen.dart` Android 版骨架，PRD §5.6）。
///
/// M1 范围：大封面（0.4 屏高）、进度条（带时间气泡）、基础控制、
/// 歌词视图与 **seek 联动**、沉浸锁定模式。
/// 倍速 / 循环 / 睡眠定时 / 播放队列 / 悬浮字幕随 M5 补齐。
/// 播放页开关信号：initState/dispose 变化时 bump，
/// 供全局迷你条即时重判（2026-09-02：静态 active 无法触发重建）。
final ValueNotifier<int> audioPlayerActiveSignal = ValueNotifier<int>(0);

class AudioPlayerScreen extends StatefulWidget {
  const AudioPlayerScreen({super.key});

  /// 当前是否有播放页实例在栈顶（全局迷你条据此隐藏自身，2026-09-02）。
  static bool active = false;

  @override
  State<AudioPlayerScreen> createState() => _AudioPlayerScreenState();
}

class _AudioPlayerScreenState extends State<AudioPlayerScreen> {
  // 全局歌词控制器（provider 持有，悬浮歌词共用）。
  LyricController get _lyricController => audioProvider.lyricController;
  AudioPlayerProvider get audioProvider =>
      context.read<AudioPlayerProvider>();
  final LyricPreviewThrottle _previewThrottle = LyricPreviewThrottle();
  final List<StreamSubscription<Duration?>> _durationSubs = [];
  StreamSubscription<Duration>? _positionSub;

  bool _showLyrics = false;

  /// 封面↔歌词 PageView 控制器（左右滑动互切）。
  late final PageController _coverLyricPageController = PageController(
      initialPage: _prefSubtitleDefault ? 1 : 0);
  bool _immersive = false;

  /// 偏好：默认显示字幕（打开播放器直接进歌词/字幕视图）。
  bool _prefSubtitleDefault = false;
  bool _isDragging = false;
  double _dragValue = 0.0;
  Duration _position = Duration.zero;
  Duration? _duration;

  /// 字幕/歌词统一解析：按扩展名与内容嗅探（lrc/vtt/srt/ass/sbv/ttml）。
  Lyrics? _parseAnySubtitle(String content, {String? path}) {
    return parseSubtitle(content, filePath: path) ??
        parseVttOrSrt(content) ??
        Lyrics.parse(content);
  }

  @override
  void initState() {
    super.initState();
    AudioPlayerScreen.active = true;
    debugPrint('[PlayerPage] ACTIVE true');
    audioPlayerActiveSignal.value++;
    _prefSubtitleDefault =
        context.read<PreferencesProvider>().subtitleDefault;
    if (_prefSubtitleDefault) _showLyrics = true;
    _loadLyricsForCurrentTrack();
    final audio = context.read<AudioPlayerProvider>();
    _positionSub = audio.positionStream.listen((position) {
      if (mounted && !_isDragging) {
        setState(() => _position = position);
      }
    });
    _durationSubs.add(audio.durationStream.listen((duration) {
      if (mounted && duration != null) {
        setState(() => _duration = duration);
      }
    }));
  }

  @override
  void dispose() {
    debugPrint('[PlayerPage] ACTIVE false (dispose)');
    AudioPlayerScreen.active = false;
    audioPlayerActiveSignal.value++;
    _coverLyricPageController.dispose();

    _positionSub?.cancel();
    for (final sub in _durationSubs) {
      sub.cancel();
    }
    super.dispose();
  }

  /// 用于"换曲/换手动字幕才重载"的判据。
  ///
  /// 只看 track.id 不够：用户在字幕库里点了「加载为字幕」，音轨 id 没变，
  /// 但该用哪份字幕变了。
  String? _subtitleKey;

  static String? _subtitleKeyOf(AudioTrack? track, String? manualPath) =>
      track == null ? null : '${track.id}|${manualPath ?? ''}';

  /// 当前字幕的来源路径（调轴另存时靠它推断作品号与基础名）。
  ///
  /// 在线字幕没有本地路径，退化成用音轨显示名命名——那份字幕要匹配
  /// 的就是这条音轨，用它的名字落盘才是对的。
  String? _subtitleSourcePath;

  /// 当前字幕的显示名（在线字幕没有本地文件名时，另存靠它决定落盘名）。
  String _subtitleSourceName = '';

  /// 当前字幕是否本来就来自字幕库（决定另存按钮要说"覆盖"还是"存入"）。
  bool _subtitleOverwritesLibrary = false;

  /// 匹配用的音轨名。
  ///
  /// 本地取**含扩展**的文件名：三层匹配的第〇层比的正是完整名，
  /// `歌名.mp3.lrc` 这种该站常见命名只有拿 `歌名.mp3` 去比才命中。
  /// 在线音轨的 stream URL 里没有文件名，只能用已去扩展的 title
  /// （此时靠第一/二层命中 `歌名.vtt`、`歌名.lrc`）。
  String _matchNameOf(AudioTrack track) {
    final source = track.source;
    if (!source.startsWith('http') && !source.startsWith('asset:')) {
      final slash = source.lastIndexOf('/');
      final name = slash < 0 ? source : source.substring(slash + 1);
      if (name.contains('.')) return name;
    }
    return track.title;
  }

  /// 取当前音轨该显示的字幕（T-B06 自动加载 / T-B07 手动 / T-B08 优先级）。
  Future<void> _loadLyricsForCurrentTrack() async {
    final audio = context.read<AudioPlayerProvider>();
    final track = audio.currentTrack;
    if (track == null) {
      if (mounted) setState(() => _lyricController.lyrics = null);
      return;
    }
    // 字幕库要参与匹配，所以先保证它已加载：冷启动直接进播放页时没人
    // 打开过字幕库 Tab，不保证的话导入的字幕静默不生效。
    final library = context.read<SubtitleLibraryProvider>();
    await library.ensureLoaded();
    final manualPath = audio.manualSubtitleFor(track.id);
    final resolved = resolveSubtitle(
      manualPath: manualPath,
      audioName: _matchNameOf(track),
      // 只喂中央库那一源：合并列表里也挂着同目录条目，一起交给匹配会让
      // 同目录那份被判成 origin=library，日志与"字幕来自哪里"就误导人。
      libraryEntries: library.libraryEntries,
      // 同目录那份：lrc 优先，其次扫描期关联到的字幕。
      sidecarPath: track.lyricPath ?? track.subtitlePath,
      libraryFirst: library.subtitleLibraryFirst,
      remoteUrl: track.subtitleUrl,
    );
    // 竞态闸门：等字幕库这段时间里用户可能已经切歌，旧结果不能覆盖新曲。
    if (!mounted) return;
    if (_subtitleKeyOf(track, manualPath) !=
        _subtitleKeyOf(audio.currentTrack,
            audio.manualSubtitleFor(audio.currentTrack?.id))) {
      return;
    }
    // 记住来源：调轴另存要靠它推断作品号与基础名（另存的文件必须与
    // 音轨同基础名，否则那份字幕从此匹配不上）。
    _subtitleSourcePath = resolved.path ?? resolved.url;
    _subtitleSourceName = resolved.displayName ?? track.title;
    // 字幕本来就在字幕库里 → 另存会覆盖同一份文件，UI 必须说实话。
    _subtitleOverwritesLibrary = resolved.origin == SubtitleOrigin.library;
    // 字幕来源进日志（设置 → 应用内日志）：「我导入了字幕为什么不显示」
    // 是这一功能最常见的问题，没有这一行只能靠猜。
    debugPrint('[Subtitle] ${track.title} ← ${resolved.origin.name}'
        ' ${resolved.displayName ?? resolved.url ?? '无'}');
    await _applySubtitle(resolved);
  }

  Future<void> _applySubtitle(ResolvedSubtitle resolved) async {
    if (resolved.isNone) {
      setState(() => _lyricController.lyrics = null);
      return;
    }
    if (resolved.isRemote) {
      try {
        final response = await Dio().get<String>(resolved.url!);
        final text = response.data;
        if (!mounted) return;
        setState(() => _lyricController.lyrics =
            text == null ? null : _parseAnySubtitle(text, path: resolved.url));
      } catch (_) {
        if (mounted) setState(() => _lyricController.lyrics = null);
      }
      return;
    }
    final path = resolved.path!;
    try {
      // 编码嗅探：UTF-8 → Shift-JIS → GBK（PRD §5.9.2）。
      final bytes = path.startsWith('asset:')
          ? (await rootBundle.load(path.substring('asset:'.length)))
              .buffer
              .asInt8List()
          : await File(path).readAsBytes();
      final content = decodeTextWithFallback(bytes);
      if (!mounted) return;
      setState(() => _lyricController.lyrics =
          content == null ? null : _parseAnySubtitle(content, path: path));
    } catch (_) {
      if (mounted) setState(() => _lyricController.lyrics = null);
    }
  }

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
      audio.seek(Duration(milliseconds: (fraction * dur.inMilliseconds).round())),
    );
  }

  @override
  Widget build(BuildContext context) {
    final audio = context.watch<AudioPlayerProvider>();
    final track = audio.currentTrack;
    final scheme = Theme.of(context).colorScheme;

    // 换曲、或在字幕库里改了「加载为字幕」时重新决策该显示哪份字幕。
    // 判据含手动字幕：只比 track.id 的话，用户点完「加载为字幕」页面
    // 不动（音轨没变），得退出重进才生效。
    final subtitleKey =
        _subtitleKeyOf(track, audio.manualSubtitleFor(track?.id));
    if (subtitleKey != _subtitleKey) {
      _subtitleKey = subtitleKey;
      unawaited(_loadLyricsForCurrentTrack());
    }

    // 沉浸模式：隐藏全部控件，只留封面；再点按恢复（PRD §4.6）。
    if (_immersive) {
      return Scaffold(
        backgroundColor: scheme.surface,
        body: GestureDetector(
          onTap: () => setState(() => _immersive = false),
          child: Center(child: _buildCover(context, track)),
        ),
      );
    }

    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        actions: [
          // 收起为悬浮球（最小化返回来源页；2026-09-05）。
          IconButton(
            icon: const Icon(Icons.picture_in_picture_alt_outlined),
            tooltip: '收起为悬浮球',
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          // 循环模式（PRD §5.6.3 三态）。
          IconButton(
            icon: _loopModeIcon(audio.loopMode),
            tooltip: _loopModeLabel(audio.loopMode),
            onPressed: () {
              audio.cycleLoopMode();
              setState(() {});
            },
          ),
          // 倍速。
          TextButton(
            onPressed: () => showSpeedSheet(context),
            child: Text('${audio.speed.toStringAsFixed(2)}×',
                style: const TextStyle(fontSize: 14)),
          ),
          // 播放队列（PRD §5.6.5）。
          IconButton(
            icon: const Icon(Icons.queue_music),
            tooltip: '播放队列',
            onPressed: () => showPlaylistDialog(context),
          ),
        ],
      ),
      body: SafeArea(
        child: OrientationBuilder(
          builder: (context, orientation) {
            final isLandscape = orientation == Orientation.landscape;
            if (isLandscape) {
              // 横屏：左右分栏 flex 2:3（左封面 / 右歌词区，PRD §5.6.1）。
              return Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: Center(
                      child: _buildCover(context, track, constrained: false),
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: _buildContentColumn(
                      context,
                      audio,
                      track,
                      compactControls: true,
                    ),
                  ),
                ],
              );
            }
            return _buildContentColumn(context, audio, track);
          },
        ),
      ),
    );
  }

  Widget _buildContentColumn(
    BuildContext context,
    AudioPlayerProvider audio,
    AudioTrack? track, {
    bool compactControls = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: UiSpacing.xLarge),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            // 封面 ↔ 歌词：左右滑动互切 + 页指示点（实机需求 2026-09-02；
            // 此前歌词视图点按无响应导致切不回封面）。
            child: PageView(
              controller: _coverLyricPageController,
              onPageChanged: (page) =>
                  setState(() => _showLyrics = page == 1),
              children: [
                KeyedSubtree(
                  key: const ValueKey('cover'),
                  // 封面页底部挂当前字幕行（T-B04）；只在封面页显示 ——
                  // 歌词页本身就是全屏歌词，再压一行是重复且吃高度。
                  child: Column(
                    children: [
                      Expanded(
                        child: Center(
                          child: _buildCover(
                            context,
                            track,
                            maxHeight: MediaQuery.sizeOf(context).height * 0.4,
                          ),
                        ),
                      ),
                      CoverLyricLine(
                        controller: _lyricController,
                        // AudioTrack.artist 存的就是所属作品标题（见
                        // playback_helpers.tracksOf），所以回落"专辑名"直接可用。
                        albumName: track?.artist,
                      ),
                      const SizedBox(height: UiSpacing.small),
                    ],
                  ),
                ),
                LyricView(
                  key: const ValueKey('lyrics'),
                  controller: _lyricController,
                  positionStream: audio.positionStream,
                  seekEventStream: audio.seekEvents,
                  onSeekTo: (position) => unawaited(audio.seek(position)),
                ),
              ],
            ),
          ),
          // 标题区：本地音轨名自适应换行完整显示（PRD §4.7：无 ellipsis）。
          Text(
            track?.title ?? '未在播放',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
            maxLines: null,
            overflow: TextOverflow.visible,
          ),
          if (track?.artist != null) ...[
            const SizedBox(height: UiSpacing.xSmall),
            Text(
              track!.artist!,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
          const SizedBox(height: UiSpacing.medium),
          _buildProgressBar(context, audio),
          const SizedBox(height: UiSpacing.medium),
          _buildControls(context, audio, compact: compactControls),
          SizedBox(
              height: MediaQuery.paddingOf(context).bottom + UiSpacing.large),
        ],
      ),
    );
  }

  /// 大封面：maxWidth = 屏宽 − 48dp；maxHeight = 屏高 × 0.4；圆角 16dp。
  /// 点按切换歌词视图；长按进入沉浸锁定模式（PRD §4.6）。
  Widget _buildCover(
    BuildContext context,
    AudioTrack? track, {
    double? maxHeight,
    bool constrained = true,
  }) {
    final mediaQuery = MediaQuery.of(context);
    final scheme = Theme.of(context).colorScheme;

    Widget cover = AspectRatio(
      aspectRatio: 1,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(UiRadii.card),
          color: scheme.primaryContainer,
        ),
        child: track?.artworkPath != null
            ? ClipRRect(
                borderRadius: BorderRadius.circular(UiRadii.card),
                child: Image.file(
                  File(track!.artworkPath!),
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => Center(
                    child: Text(
                      track.id,
                      style: TextStyle(color: scheme.onPrimaryContainer),
                    ),
                  ),
                ),
              )
            : track?.artworkUrl != null
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(UiRadii.card),
                    child: CachedNetworkImage(
                      imageUrl: track!.artworkUrl!,
                      fit: BoxFit.cover,
                      memCacheWidth: coverCacheWidthFor(context, 420),
                      placeholder: (context, url) => const SizedBox.shrink(),
                      errorWidget: (context, url, error) => Center(
                        child: Text(
                          track.id,
                          style: TextStyle(color: scheme.onPrimaryContainer),
                        ),
                      ),
                    ),
                  )
                : Center(
                // 占位封面：主题色 primaryContainer 渐变 + 作品号文字（PRD §5.5）。
                child: Text(
                  track?.id ?? '',
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(color: scheme.onPrimaryContainer),
                ),
              ),
      ),
    );

    var constraints = BoxConstraints(
      maxWidth: constrained ? mediaQuery.size.width - 48 : double.infinity,
    );
    if (maxHeight != null) {
      constraints = constraints.copyWith(maxHeight: maxHeight);
    }

    return GestureDetector(
      onTap: () {
        setState(() => _showLyrics = !_showLyrics);
        _coverLyricPageController.animateToPage(
          _showLyrics ? 1 : 0,
          duration: UiMotion.primary,
          curve: Curves.easeOutCubic,
        );
      },
      onLongPress: () => setState(() => _immersive = true),
      child: Hero(
        tag: 'audio_player_artwork_${track?.id ?? 'none'}',
        // 防社死（T-H02）应用内只糊**播放器大封面**这一处：这是手机搁桌上
        // 最容易被瞥见的画面。库里的封面墙不糊（那是用户主动浏览自己的库，
        // 糊掉就不可用了）；标题文字也不替换（用户需要能确认在听什么）。
        child: ConstrainedBox(
          constraints: constraints,
          child: PrivacyCoverBlur(
            borderRadius: UiRadii.card,
            child: cover,
          ),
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
            trackHeight: 4,
            // 圆角轨道（V-E05）+ inactive 收到 0.15：默认 track shape 两端是
            // 方的，4dp 高的进度条上看得到硬边；0.24 的未播段偏灰脏。
            trackShape: const RoundedRectSliderTrackShape(),
            activeTrackColor: scheme.primary,
            inactiveTrackColor:
                scheme.onSurfaceVariant.withValues(alpha: 0.15),
            thumbColor: scheme.primary,
            overlayColor: scheme.primary.withValues(alpha: 0.1),
          ),
          child: Slider(
            value: displayPosition.inMilliseconds.toDouble().clamp(
                  0,
                  (_duration ?? const Duration(seconds: 1))
                      .inMilliseconds
                      .toDouble(),
                ),
            max: (_duration ?? const Duration(seconds: 1))
                .inMilliseconds
                .toDouble(),
            onChanged: (value) {
              setState(() {
                _isDragging = true;
                _dragValue = value;
              });
              // 拖动中歌词实时预览（≤ 50ms/次，PRD §5.6.4）。
              if (_previewThrottle.shouldUpdate()) {
                _lyricController
                    .locateTo(Duration(milliseconds: value.round()));
              }
            },
            onChangeEnd: (value) {
              _seekToFraction(
                value / (_duration?.inMilliseconds ?? 1),
              );
              setState(() => _isDragging = false);
            },
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              _formatDuration(displayPosition),
              style: UiTextStyles.supporting
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
            Text(
              _formatDuration(_duration ?? Duration.zero),
              style: UiTextStyles.supporting
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ],
    );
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
    final iconSize = compact ? UiIconSize.large : 48.0;
    final playButtonSize = compact ? 64.0 : 72.0;

    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              iconSize: iconSize,
              icon: const Icon(Icons.replay_10),
              onPressed: () => _skipBy(audio, const Duration(seconds: -10)),
            ),
            SizedBox(width: UiSpacing.large),
            IconButton(
              iconSize: iconSize,
              icon: const Icon(Icons.skip_previous),
              onPressed: audio.skipToPrevious,
            ),
            SizedBox(width: UiSpacing.large),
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
                  onTap: () => audio.isPlaying ? audio.pause() : audio.play(),
                  child: Icon(
                    audio.isPlaying ? Icons.pause : Icons.play_arrow,
                    size: 32,
                    color: scheme.onPrimary,
                  ),
                ),
              ),
            ),
            SizedBox(width: UiSpacing.large),
            IconButton(
              iconSize: iconSize,
              icon: const Icon(Icons.skip_next),
              onPressed: audio.skipToNext,
            ),
            SizedBox(width: UiSpacing.large),
            IconButton(
              iconSize: iconSize,
              icon: const Icon(Icons.forward_10),
              onPressed: () => _skipBy(audio, const Duration(seconds: 10)),
            ),
          ],
        ),
        // 悬浮字幕开关 / 睡眠定时占位（M5 完整实现）。
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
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
                      ? SizedBox(
                          width: UiIconSize.standard,
                          height: UiIconSize.standard,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              const CircularProgressIndicator(strokeWidth: 2),
                              Text(
                                '${c.translationTotal == 0 ? '' : c.translatedCount}',
                                style: UiTextStyles.filterChipLabel,
                              ),
                            ],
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
                  context, audio.currentTrack),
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
          ],
        ),
      ],
    );
  }

  Widget _loopModeIcon(LoopMode mode) {
    return switch (mode) {
      LoopMode.all => const Icon(Icons.repeat),
      LoopMode.one => const Icon(Icons.repeat_one),
      LoopMode.off => Icon(Icons.repeat,
          color: Theme.of(context).disabledColor),
    };
  }

  String _loopModeLabel(LoopMode mode) => switch (mode) {
        LoopMode.all => '列表循环',
        LoopMode.one => '单曲循环',
        LoopMode.off => '循环关闭',
      };

  /// 悬浮桌面歌词开关（PRD §5.6.7：默认关，首次开启引导授权）。
  Future<void> _toggleFloatingLyric(
      BuildContext context, AudioPlayerProvider audio) async {
    final messenger = ScaffoldMessenger.of(context);
    if (audio.floatingLyric.showing) {
      await audio.floatingLyric.hide();
      messenger.showSnackBar(const SnackBar(
          content: Text('悬浮歌词已关闭'),
          duration: Duration(seconds: 2)));
      return;
    }
    final ok = await audio.floatingLyric.show();
    if (!mounted) return;
    if (ok) {
      // 立即推送当前行。
      unawaited(audio.floatingLyric
          .pushLyric(audio.lyricController.activeText));
      messenger.showSnackBar(const SnackBar(
          content: Text('悬浮歌词已开启（可拖动，点击穿透）'),
          duration: Duration(seconds: 2)));
    } else {
      messenger.showSnackBar(const SnackBar(
          content: Text('需要「显示在其他应用上层」权限，请在系统设置中授予后重试'),
          duration: Duration(seconds: 4)));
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
      _snack(result.error == null
          ? '没有需要翻译的内容（字幕已是中文）'
          : '翻译失败：${result.error}');
      return;
    }
    controller.setTranslation(result.map);
    _snack('已翻译 ${result.translatedCount}/${result.attempted} 句'
        '（未译到的行显示原文）');
    await _maybeSaveBilingual(raw, result.map);
  }

  /// 按偏好把双语字幕存进字幕库。
  ///
  /// 存的是**原文 + 译文两行**，不是只存译文：只存译文会让原文永久丢失，
  /// 播放器里再也切不回原文。
  Future<void> _maybeSaveBilingual(
      Lyrics raw, Map<String, String> map) async {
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
      ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 3)));
  }

  /// 字幕调轴（T-B01）。
  Future<void> _showOffsetSheet() async {
    final controller = _lyricController;
    if (!controller.hasLyrics) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('这条音轨没有字幕可调'),
          duration: Duration(seconds: 2)));
      return;
    }
    final source = _subtitleSourcePath;
    if (source == null) {
      // 走到这里说明字幕解析路径与来源记录脱节了（不可能同时成立），
      // 与其猜一个落盘名，不如说明原因。
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('当前字幕没有可写回的文件名，无法另存'),
          duration: Duration(seconds: 3)));
      return;
    }
    final saved = await SubtitleOffsetSheet.show(
      context,
      controller: controller,
      sourcePath: source,
      sourceName: _subtitleSourceName.isEmpty ? '字幕' : _subtitleSourceName,
      overwritesLibraryEntry: _subtitleOverwritesLibrary,
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('调轴结果已存入字幕库'),
          duration: Duration(seconds: 2)));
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

