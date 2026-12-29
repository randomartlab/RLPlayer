import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';

import '../../providers/player_lyric_settings.dart';
import '../../providers/ui_settings_provider.dart';

import '../../models/lyric.dart';
import '../../utils/ui_tokens.dart';

/// 歌词视图控制器：seek 事件与播放 tick 事件走同一条
/// "定位到时刻 t"的统一入口（PRD §5.6.4 实现提示）。
class LyricController extends ChangeNotifier {
  /// 未调轴的原始字幕（重置与"丢了几行"的对照基准）。
  Lyrics? _raw;

  /// 实际参与定位的字幕 = 原始 + [offset]。
  Lyrics? _lyrics;

  Duration _offset = Duration.zero;
  int activeIndex = -1;

  /// 译文按**原文文本**索引，不按行号。
  ///
  /// 行号对齐在这里是个陷阱：显示用的是平移后的 [_lyrics]，而负偏移会丢掉
  /// 开头几行（见 [Lyrics.shiftedBy]），按 raw 行号存的译文数组会整体错位，
  /// 表现成"切了译文但每行都是别句的翻译"。按文本查表则天然免疫偏移与丢行。
  Map<String, String>? _translated;

  /// 当前是否显示译文（T-B02 原/译切换）。
  bool showTranslated = false;

  /// 整篇翻译进行中（用于按钮态与进度显示）。
  bool translating = false;
  int translatedCount = 0;
  int translationTotal = 0;

  Lyrics? get lyrics => _lyrics;

  /// 是否已有译文可切换。
  bool get hasTranslation => _translated?.isNotEmpty ?? false;

  /// 一行该显示什么文本：开了译文且有该句译文就用译文，否则原文。
  ///
  /// 全屏歌词、迷你条当前行、封面下那一行、悬浮歌词**都走这里**：
  /// 少接一处就会出现"全屏是译文、迷你条还是原文"的两套显示。
  /// 未译成的行回落原文，而不是留空——整篇切换后出现空白行更难解释。
  String displayText(String original) {
    final map = _translated;
    if (!showTranslated || map == null) return original;
    // 收集待译行时做过 trim，所以这里也要按 trim 兜一次：只查原样的话，
    // 行首带空格的字幕永远查不到译文，表现成"切了译文只有部分行变了"。
    return map[original] ?? map[original.trim()] ?? original;
  }

  /// 原始字幕（未平移）。另存时若要保留原样可用它。
  Lyrics? get rawLyrics => _raw;

  bool get hasLyrics => _lyrics != null && _lyrics!.lines.isNotEmpty;

  /// 当前时间轴偏移（T-B01 调轴）。
  Duration get offset => _offset;

  /// 偏移导致被丢掉的行数（早于 0 时刻的字幕行）。
  int get droppedLines => _raw == null ? 0 : _raw!.droppedByShift(_offset);

  /// 当前活动行文本（迷你播放条、封面下那一行、悬浮歌词同源）。
  ///
  /// 走 [displayText]：否则切了译文只有全屏歌词跟着变，迷你条与封面下
  /// 那行还是原文，同屏两套文本。
  String? get activeText {
    if (!hasLyrics || activeIndex < 0) return null;
    return displayText(_lyrics!.lines[activeIndex].text);
  }

  set lyrics(Lyrics? value) {
    _raw = value;
    // 换字幕必须清掉上一次的偏移：控制器是全局共享的（播放器 + 悬浮歌词
    // 同一实例），不清的话给 A 曲调的 +2s 会跟着带到 B 曲，表现为
    // "换了一首歌字幕又对不上了"。译文同理——留着会让 B 曲显示 A 曲的字。
    _offset = Duration.zero;
    _translated = null;
    showTranslated = false;
    translating = false;
    translatedCount = 0;
    translationTotal = 0;
    _rebuild();
    activeIndex = -1;
    notifyListeners();
  }

  /// 写入整篇译文（[map] 键 = 原文文本）。空 map 视为"没译出任何东西"，
  /// 清掉状态并留在原文；传 null 是显式清除。
  void setTranslation(Map<String, String>? map) {
    if (map == null || map.isEmpty) {
      _translated = null;
      showTranslated = false;
    } else {
      _translated = Map.of(map);
      showTranslated = true;
    }
    notifyListeners();
  }

  /// 原/译切换：已有译文就来回切，没有就返回 false 让调用方发起翻译。
  bool toggleTranslation() {
    if (!hasTranslation) return false;
    showTranslated = !showTranslated;
    notifyListeners();
    return true;
  }

  /// 翻译状态回调（进度、开始、结束）。
  void reportTranslation({int? done, int? total, bool? running}) {
    if (done != null) translatedCount = done;
    if (total != null) translationTotal = total;
    if (running != null) translating = running;
    notifyListeners();
  }

  /// 译文表快照（另存双语字幕用）。未翻译过返回 null。
  Map<String, String>? get translationMap => _translated;

  /// 设置时间轴偏移：平移整条字幕时间轴。
  ///
  /// 不重置 activeIndex：调轴是"边听边微调"的动作，闪回未定位状态会让人
  /// 以为字幕丢了。行被丢掉时按下标越界收敛（否则会 RangeError 崩播放页）。
  void setOffset(Duration offset) {
    if (offset == _offset) return;
    _offset = offset;
    _rebuild();
    final count = _lyrics?.lines.length ?? 0;
    if (activeIndex >= count) activeIndex = count - 1;
    notifyListeners();
  }

  void resetOffset() => setOffset(Duration.zero);

  void _rebuild() {
    final raw = _raw;
    _lyrics = raw == null ? null : raw.shiftedBy(_offset);
  }

  /// 定位到时刻 [t]：二分查找时间戳 ≤ t 的最后一行作为目标活动行。
  ///
  /// 拖动中连续调用时直接覆盖目标行（不排队、不抖动），滚动动画由
  /// 视图层在收到通知后立即发起，新的 animateTo 会取消未完成的动画。
  void locateTo(Duration t) {
    final lyrics = _lyrics;
    if (lyrics == null || lyrics.isEmpty) {
      debugPrint('[Lyric] locateTo 跳过：无歌词 t=${t.inSeconds}s');
      return;
    }

    final index = lyrics.lineIndexAt(t);
    if (index != activeIndex) {
      activeIndex = index;
      notifyListeners();
    }
  }
}

/// Uses the user's full lyric type scale and centers the active row after
/// layout. Only the previous/current row colors animate, not row metrics.
class LyricView extends StatefulWidget {
  const LyricView({
    super.key,
    required this.controller,
    required this.positionStream,
    required this.seekEventStream,
    this.trackIdentity,
    this.onActiveTextChanged,
    this.onSeekTo,
  });

  final LyricController controller;

  /// Stable for one track, including subtitle reloads and translation changes.
  final Object? trackIdentity;

  /// 播放位置流（自然推进换行）。
  final Stream<Duration> positionStream;

  /// seek 事件流（进度条拖动 / 快进快退 / 通知栏 seek，立即定位）。
  final Stream<Duration> seekEventStream;

  final ValueChanged<String?>? onActiveTextChanged;

  /// 点击歌词行 → seek 到该行时间戳（零延迟跳转）。
  final ValueChanged<Duration>? onSeekTo;

  @override
  State<LyricView> createState() => _LyricViewState();
}

class _LyricViewState extends State<LyricView>
    with SingleTickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  final _rows = <int, _LyricRowState>{};
  final _extentRevision = ValueNotifier(0);
  _LyricExtentIndex? _extents;
  static const _lazyThreshold = 100;
  static const _cacheExtent = 250.0;
  static const _shortListPadding = 96.0;
  StreamSubscription<Duration>? _positionSubscription, _seekSubscription;
  late final _highlight = AnimationController(
    vsync: this,
    duration: UiMotion.feedback,
    value: 1,
  );
  late _LyricPalette _palette;
  bool _reduceMotion = false;
  // A drag or wheel scroll pauses following until a seek or a new track.
  bool _following = true;
  bool _centerScheduled = false;
  bool _jumpPending = false;
  bool _centerAnimating = false;
  int _centerGeneration = 0;
  double? _centerTarget;
  ColorScheme? _scheme;
  Lyrics? _displayedLyrics;
  Map<String, String>? _displayedTranslation;
  bool _showTranslated = false;
  int _active = -1;
  int? _previous;
  _LyricPaint? _incomingFrom, _outgoingFrom;
  Size? _viewportSize;
  double _indexedEdgePadding = 0;
  TextScaler? _textScaler;
  PlayerLyricSettings? _style;
  double? _fontScale;

  @override
  void initState() {
    super.initState();
    _readController();
    widget.controller.addListener(_onControllerChanged);
    _listenPosition();
    _listenSeek();
    _announceAfterBuild();
    _scheduleCenter(jump: true);
  }

  void _readController() {
    final controller = widget.controller;
    _displayedLyrics = controller.lyrics;
    _displayedTranslation = controller.translationMap;
    _showTranslated = controller.showTranslated;
    _active = controller.activeIndex;
  }

  void _listenPosition() {
    _positionSubscription = widget.positionStream.listen((position) {
      widget.controller.locateTo(position);
    });
  }

  void _listenSeek() {
    _seekSubscription = widget.seekEventStream.listen((position) {
      _following = true;
      widget.controller.locateTo(position);
      // AudioPlayerProvider may have already applied this seek. Same-row
      // explicit seeks must still resume following and recenter.
      _scheduleCenter();
    });
  }

  void _announceAfterBuild() {
    if (widget.onActiveTextChanged == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.onActiveTextChanged?.call(widget.controller.activeText);
      }
    });
  }

  @override
  void didUpdateWidget(covariant LyricView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _readController();
      _extents = null;
      _announceAfterBuild();
    }
    if (widget.controller != oldWidget.controller ||
        widget.trackIdentity != oldWidget.trackIdentity) {
      _following = true;
      _centerTarget = null;
      _centerGeneration++;
      _resetHighlight();
      _scheduleCenter(jump: true);
    }
    if (widget.positionStream != oldWidget.positionStream) {
      unawaited(_positionSubscription?.cancel());
      _listenPosition();
    }
    if (widget.seekEventStream != oldWidget.seekEventStream) {
      unawaited(_seekSubscription?.cancel());
      _listenSeek();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scheme = Theme.of(context).colorScheme;
    if (scheme != _scheme) {
      _scheme = scheme;
      _palette = _LyricPalette(scheme);
      _resetHighlight();
    }
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (reduceMotion != _reduceMotion) {
      _reduceMotion = reduceMotion;
      if (reduceMotion) {
        _resetHighlight();
        _scheduleCenter(jump: true);
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    unawaited(_positionSubscription?.cancel());
    unawaited(_seekSubscription?.cancel());
    _highlight.dispose();
    _extentRevision.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _resetHighlight() {
    _previous = null;
    _incomingFrom = _outgoingFrom = null;
    _highlight.value = 1;
  }

  void _onControllerChanged() {
    final controller = widget.controller;
    final lyricsChanged = !identical(_displayedLyrics, controller.lyrics);
    final translationChanged =
        _showTranslated != controller.showTranslated ||
        (controller.showTranslated &&
            !identical(_displayedTranslation, controller.translationMap));
    final next = controller.activeIndex;
    final lineChanged = next != _active;
    // Progress notifications from the translator don't change any rows.
    if (!lyricsChanged && !translationChanged && !lineChanged) return;
    final previous = _active;
    final animate =
        lineChanged && !lyricsChanged && !_reduceMotion && next >= 0;
    final outgoing = animate && previous >= 0 ? _paintAt(previous) : null;
    final incoming = animate ? _paintAt(next) : null;
    _readController();
    if (lyricsChanged || _reduceMotion || next < 0) {
      _resetHighlight();
    } else if (lineChanged) {
      _previous = previous < 0 ? null : previous;
      _outgoingFrom = outgoing;
      _incomingFrom = incoming;
      _highlight.forward(from: 0);
    }
    if (lyricsChanged || translationChanged) {
      setState(() {});
    } else {
      final extents = _extents;
      if (lineChanged && extents != null && _matchesText(extents)) {
        extents.setActive(_active);
        _extentRevision.value++;
      }
      for (final row in _rows.values) {
        row.refreshRole();
      }
    }
    widget.onActiveTextChanged?.call(controller.activeText);
    _scheduleCenter(jump: lyricsChanged && _reduceMotion);
  }

  (int, bool) _roleOf(int index) =>
      (index.compareTo(_active), index == _active || index == _previous);

  _LyricPaint _restingPaint(int index) => index == _active
      ? _palette.active
      : index < _active
      ? _palette.played
      : _palette.upcoming;

  _LyricPaint _paintAt(int index) {
    final to = _restingPaint(index);
    final from = index == _active
        ? _incomingFrom
        : index == _previous
        ? _outgoingFrom
        : null;
    if (from == null || _highlight.value == 1) return to;
    return _palette.interpolate(
      from,
      to,
      UiMotion.entryCurve.transform(_highlight.value),
    );
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if ((notification is ScrollStartNotification &&
            notification.dragDetails != null) ||
        (notification is ScrollUpdateNotification &&
            notification.dragDetails != null) ||
        (notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle &&
            !_centerAnimating)) {
      _following = false;
      _centerTarget = null;
      _centerAnimating = false;
      _centerGeneration++;
    }
    return false;
  }

  void _scheduleCenter({bool jump = false}) {
    if (!_following) return;
    _jumpPending |= jump;
    if (_centerScheduled) return;
    _centerScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _centerScheduled = false;
      final jump = _jumpPending;
      _jumpPending = false;
      if (_following) _scrollToActiveLine(jump: jump);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _scrollToActiveLine({required bool jump}) {
    if (!_scrollController.hasClients) {
      _centerAnimating = false;
      return;
    }
    final position = _scrollController.position;
    if (_active < 0) {
      // A new track may not have a timed line yet. Stop any previous auto-scroll.
      if (jump && _centerAnimating) {
        _centerAnimating = false;
        position.jumpTo(position.pixels);
      }
      return;
    }
    if (!position.hasContentDimensions) return;
    final extents = _extents;
    final double offset;
    if (extents != null) {
      if (!_matchesText(extents) || _active >= extents.count) return;
      if (extents.measureAround(
        _active,
        position.viewportDimension / 2 + _cacheExtent,
      )) {
        _extentRevision.value++;
      }
      offset =
          _indexedEdgePadding +
          extents.center(_active) -
          position.viewportDimension / 2;
    } else {
      final row = _rows[_active]?.context.findRenderObject();
      if (row is! RenderBox || !row.attached || !row.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(row);
      if (viewport == null) return;
      offset = viewport.getOffsetToReveal(row, .5).offset;
    }
    final maxExtent = extents == null
        ? position.maxScrollExtent
        : extents.offset(extents.count);
    final target = offset.clamp(position.minScrollExtent, maxExtent).toDouble();
    // Don't lay out every intermediate window on a long seek.
    final immediate =
        jump ||
        _reduceMotion ||
        (extents != null &&
            (target - position.pixels).abs() > position.viewportDimension * 2);
    if (!immediate && _centerAnimating && target == _centerTarget) return;
    if (!_centerAnimating && (target - position.pixels).abs() < .5) return;
    final generation = ++_centerGeneration;
    _centerTarget = target;
    if (immediate) {
      _centerAnimating = false;
      _scrollController.jumpTo(target);
      _correctIndexedCenter(generation);
      return;
    }
    _centerAnimating = true;
    unawaited(
      _scrollController
          .animateTo(
            target,
            duration: UiMotion.lyricScroll,
            curve: UiMotion.lyricScrollCurve,
          )
          .whenComplete(() {
            if (mounted && generation == _centerGeneration) {
              _centerAnimating = false;
              _correctIndexedCenter(generation);
            }
          }),
    );
  }

  void _correctIndexedCenter(int generation) {
    final extents = _extents;
    if (extents == null) return;
    final index = _active;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_following ||
          _centerScheduled ||
          _extents != extents ||
          _active != index ||
          generation != _centerGeneration ||
          !_scrollController.hasClients) {
        return;
      }
      final row = _rows[index]?.context.findRenderObject();
      if (row is! RenderBox || !row.attached || !row.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(row);
      if (viewport == null) return;
      final position = _scrollController.position;
      final actual = viewport
          .getOffsetToReveal(row, .5)
          .offset
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if ((actual - position.pixels).abs() >= .5) {
        _scrollController.jumpTo(actual);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _matchesText(_LyricExtentIndex index) =>
      identical(index.lyrics, _displayedLyrics) &&
      identical(
        index.translation,
        _showTranslated ? _displayedTranslation : null,
      );

  void _layoutIndex(
    BuildContext context,
    Lyrics lyrics,
    PlayerLyricSettings style,
    double scale,
    Size viewport,
  ) {
    if (lyrics.lines.length <= _lazyThreshold) {
      _extents = null;
      return;
    }
    final metrics = _lyricMetrics(context, style, scale, viewport.width);
    final old = _extents;
    if (old != null && _matchesText(old) && old.metrics == metrics) return;
    final extents = _extents = _LyricExtentIndex(
      lyrics,
      _showTranslated ? _displayedTranslation : null,
      metrics,
    );
    extents.setActive(_active);
    if (_following) {
      _scheduleCenter(jump: true);
    } else if (old != null && _scrollController.hasClients) {
      // Padding is half a viewport, so scroll pixels locate the reading center.
      final pixels = _scrollController.position.pixels;
      final previousRow = old.rowAt(pixels);
      final fraction =
          ((pixels - old.offset(previousRow)) /
                  (old.offset(previousRow + 1) - old.offset(previousRow)))
              .clamp(0.0, 1.0);
      final index = math.min(previousRow, extents.count - 1);
      extents.measureAround(index, viewport.height / 2 + _cacheExtent);
      final generation = _centerGeneration;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            _following ||
            !identical(_extents, extents) ||
            generation != _centerGeneration ||
            !_scrollController.hasClients) {
          return;
        }
        final top = extents.offset(index);
        final offset = top + fraction * (extents.offset(index + 1) - top);
        _scrollController.jumpTo(offset);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final lyrics = _displayedLyrics;
    if (lyrics == null || lyrics.isEmpty) {
      return Center(
        child: Text(
          '无歌词',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final style = context.select((PlayerLyricSettingsProvider p) => p.settings);
    final fontScale = context.select(
      (UiSettingsProvider p) => p.lyricFontScale,
    );
    final scaler = MediaQuery.textScalerOf(context);
    if (_style != style || _fontScale != fontScale || _textScaler != scaler) {
      _style = style;
      _fontScale = fontScale;
      _textScaler = scaler;
      _scheduleCenter();
    }
    return ColoredBox(
      color: _palette.surface,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewportSize = constraints.biggest;
          if (_viewportSize != viewportSize) {
            _viewportSize = viewportSize;
            _scheduleCenter();
          }
          if (viewportSize.isFinite) {
            _layoutIndex(context, lyrics, style, fontScale, viewportSize);
          } else {
            _extents = null;
          }
          final extents = _extents;
          final edgePadding = constraints.hasBoundedHeight
              ? viewportSize.height / 2
              : _shortListPadding;
          Widget row(int index) => _LyricRow(
            key: ValueKey(index),
            owner: this,
            line: lyrics.lines[index],
            index: index,
            style: style,
            scale: fontScale,
            indexed: extents != null,
          );
          final Widget scrollView;
          if (extents != null) {
            final delegate = SliverChildBuilderDelegate(
              (_, index) => row(index),
              childCount: lyrics.lines.length,
              addAutomaticKeepAlives: false,
            );
            // Scroll slack lets the first and last variable-height lines center.
            _indexedEdgePadding = edgePadding;
            scrollView = CustomScrollView(
              controller: _scrollController,
              semanticChildCount: lyrics.lines.length,
              scrollCacheExtent: const ScrollCacheExtent.pixels(_cacheExtent),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.symmetric(vertical: _indexedEdgePadding),
                  sliver: ValueListenableBuilder<int>(
                    valueListenable: _extentRevision,
                    builder: (_, revision, _) => SliverGrid(
                      gridDelegate: _LyricSliverDelegate(extents, revision),
                      delegate: delegate,
                    ),
                  ),
                ),
              ],
            );
          } else {
            scrollView = SingleChildScrollView(
              controller: _scrollController,
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: edgePadding),
                child: Column(
                  children: [
                    for (var i = 0; i < lyrics.lines.length; i++) row(i),
                  ],
                ),
              ),
            );
          }
          return NotificationListener<ScrollMetricsNotification>(
            onNotification: (notification) {
              if (notification.depth == 0) _scheduleCenter();
              return false;
            },
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: scrollView,
            ),
          );
        },
      ),
    );
  }

  void _tapLine(LyricLine line, int index) {
    _following = true;
    widget.onSeekTo!(line.timestamp);
    if (_active == index) _scheduleCenter();
  }
}

class _LyricRow extends StatefulWidget {
  const _LyricRow({
    super.key,
    required this.owner,
    required this.line,
    required this.index,
    required this.style,
    required this.scale,
    required this.indexed,
  });
  final _LyricViewState owner;
  final LyricLine line;
  final int index;
  final PlayerLyricSettings style;
  final double scale;
  final bool indexed;

  @override
  State<_LyricRow> createState() => _LyricRowState();
}

class _LyricRowState extends State<_LyricRow> {
  late (int, bool) _role;

  @override
  void initState() {
    super.initState();
    widget.owner._rows[widget.index] = this;
  }

  @override
  void dispose() {
    if (identical(widget.owner._rows[widget.index], this)) {
      widget.owner._rows.remove(widget.index);
    }
    super.dispose();
  }

  void refreshRole() {
    if (widget.owner._roleOf(widget.index) != _role) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final owner = widget.owner;
    final index = widget.index;
    final line = widget.line;
    final style = widget.style;
    final scale = widget.scale;
    _role = owner._roleOf(index);
    final active = _role.$1 == 0;
    final text = owner.widget.controller.displayText(line.text);
    final textStyle = _lyricRowStyle(style, scale, active: active);
    Widget painted(_LyricPaint paint) => DecoratedBox(
      decoration: BoxDecoration(
        color: paint.background,
        borderRadius: BorderRadius.circular(UiRadii.control),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: UiSpacing.medium,
          vertical: UiSpacing.small,
        ),
        child: Text(
          text,
          softWrap: true,
          textAlign: TextAlign.center,
          style: textStyle.copyWith(color: paint.foreground),
        ),
      ),
    );
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: UiSpacing.xSmall),
      child: GestureDetector(
        onTap: owner.widget.onSeekTo == null
            ? null
            : () => owner._tapLine(line, index),
        child: _role.$2
            ? AnimatedBuilder(
                animation: owner._highlight,
                builder: (_, _) => painted(owner._paintAt(index)),
              )
            : painted(owner._restingPaint(index)),
      ),
    );
    return widget.indexed ? Center(child: content) : content;
  }
}

TextStyle _lyricRowStyle(
  PlayerLyricSettings style,
  double scale, {
  required bool active,
}) => TextStyle(
  fontSize:
      (active ? style.fullActiveFontSize : style.fullInactiveFontSize) * scale,
  fontWeight: active ? FontWeight.bold : FontWeight.w400,
  height: style.fullLineHeight,
);

typedef _LyricMetrics = ({
  double textWidth,
  TextStyle normal,
  TextStyle active,
  TextScaler scaler,
  TextDirection direction,
  Locale? locale,
  TextWidthBasis widthBasis,
  TextHeightBehavior? heightBehavior,
  int? maxLines,
  String? ellipsis,
});

extension on _LyricMetrics {
  TextPainter painter() => TextPainter(
    textAlign: TextAlign.center,
    textDirection: direction,
    locale: locale,
    textScaler: scaler,
    textWidthBasis: widthBasis,
    textHeightBehavior: heightBehavior,
    maxLines: maxLines,
    ellipsis: ellipsis,
  );

  double extent(TextPainter painter, String text, {required bool active}) {
    painter.text = TextSpan(text: text, style: active ? this.active : normal);
    painter.layout(maxWidth: textWidth);
    return painter.height + 2 * (UiSpacing.small + UiSpacing.xSmall);
  }
}

_LyricMetrics _lyricMetrics(
  BuildContext context,
  PlayerLyricSettings settings,
  double scale,
  double width,
) {
  final inherited = DefaultTextStyle.of(context);
  final media = MediaQuery.of(context);
  TextStyle measureStyle(bool active) => inherited.style
      .merge(_lyricRowStyle(settings, scale, active: active))
      .copyWith(
        fontWeight: media.boldText ? FontWeight.bold : null,
        height: media.lineHeightScaleFactorOverride,
        letterSpacing: media.letterSpacingOverride,
        wordSpacing: media.wordSpacingOverride,
      );
  return (
    textWidth: math.max(0, width - 2 * UiSpacing.medium),
    normal: measureStyle(false),
    active: measureStyle(true),
    scaler: media.textScaler,
    direction: Directionality.of(context),
    locale: Localizations.maybeLocaleOf(context),
    widthBasis: inherited.textWidthBasis,
    heightBehavior:
        inherited.textHeightBehavior ??
        DefaultTextHeightBehavior.maybeOf(context),
    maxLines: inherited.maxLines,
    ellipsis:
        (inherited.style.overflow ?? inherited.overflow) ==
            TextOverflow.ellipsis
        ? '…'
        : null,
  );
}

/// Unknown rows contribute an estimate, never a constraint on a painted row.
/// Prefix sums of the measured corrections keep seeks and row lookup O(log n).
class _LyricExtentIndex {
  _LyricExtentIndex(this.lyrics, this.translation, this.metrics)
    : _heights = Float64List(lyrics.lines.length),
      _corrections = Float64List(lyrics.lines.length + 1),
      _estimate =
          metrics.scaler.scale(metrics.normal.fontSize!) *
              (metrics.normal.height ?? 1) *
              (translation == null ? 1 : 2) +
          2 * (UiSpacing.small + UiSpacing.xSmall);

  final Lyrics lyrics;
  final Map<String, String>? translation;
  final _LyricMetrics metrics;
  final Float64List _heights, _corrections;
  final double _estimate;
  int _active = -1;
  double _activeDelta = 0;

  int get count => _heights.length;
  double _extraAt(int index) =>
      _active >= 0 && index > _active ? _activeDelta : 0;

  double offset(int index) {
    var total = index * _estimate + _extraAt(index);
    for (var at = index; at > 0; at -= at & -at) {
      total += _corrections[at];
    }
    return total;
  }

  double center(int index) => (offset(index) + offset(index + 1)) / 2;

  int rowAt(double pixels) {
    var index = 0;
    var delta = 0.0;
    for (var step = 1 << (count.bitLength - 1); step > 0; step >>= 1) {
      final next = index + step;
      if (next <= count &&
          next * _estimate + delta + _corrections[next] + _extraAt(next) <=
              pixels) {
        index = next;
        delta += _corrections[next];
      }
    }
    return math.min(index, count - 1);
  }

  String _text(int index) {
    final original = lyrics.lines[index].text;
    final translations = translation;
    return translations == null
        ? original
        : translations[original] ?? translations[original.trim()] ?? original;
  }

  double _measure(int index, TextPainter painter) {
    final existing = _heights[index];
    if (existing != 0) return existing;
    final height = _heights[index] = metrics.extent(
      painter,
      _text(index),
      active: false,
    );
    for (var at = index + 1; at <= count; at += at & -at) {
      _corrections[at] += height - _estimate;
    }
    return height;
  }

  void setActive(int index) {
    if (_active == index) return;
    _active = index;
    _activeDelta = 0;
    if (index < 0) return;
    final painter = metrics.painter();
    try {
      _activeDelta =
          metrics.extent(painter, _text(index), active: true) -
          _measure(index, painter);
    } finally {
      painter.dispose();
    }
  }

  void measureWindow(double start, double end) {
    TextPainter? painter;
    try {
      for (var row = rowAt(start); row < count && offset(row) <= end; row++) {
        if (_heights[row] == 0) _measure(row, painter ??= metrics.painter());
      }
    } finally {
      painter?.dispose();
    }
  }

  bool measureAround(int index, double radius) {
    TextPainter? painter;
    double height(int row) {
      final normal = _heights[row] == 0
          ? _measure(row, painter ??= metrics.painter())
          : _heights[row];
      return normal + (row == _active ? _activeDelta : 0);
    }

    try {
      final half = height(index) / 2;
      var remaining = radius - half;
      for (var row = index - 1; row >= 0 && remaining >= 0; row--) {
        remaining -= height(row);
      }
      remaining = radius - half;
      for (var row = index + 1; row < count && remaining >= 0; row++) {
        remaining -= height(row);
      }
      return painter != null;
    } finally {
      painter?.dispose();
    }
  }
}

// SliverGrid can jump past estimated rows without creating or shaping them.
class _LyricSliverDelegate extends SliverGridDelegate {
  const _LyricSliverDelegate(this.extents, this.revision);
  final _LyricExtentIndex extents;
  final int revision;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final start = constraints.scrollOffset + constraints.cacheOrigin;
    extents.measureWindow(start, start + constraints.remainingCacheExtent);
    return _LyricSliverLayout(extents, constraints.crossAxisExtent);
  }

  @override
  bool shouldRelayout(covariant _LyricSliverDelegate oldDelegate) =>
      extents != oldDelegate.extents || revision != oldDelegate.revision;
}

class _LyricSliverLayout extends SliverGridLayout {
  const _LyricSliverLayout(this.index, this.width);
  final _LyricExtentIndex index;
  final double width;

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) =>
      index.rowAt(scrollOffset);

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) =>
      index.rowAt(scrollOffset);

  @override
  SliverGridGeometry getGeometryForChildIndex(int child) {
    final start = index.offset(child);
    return SliverGridGeometry(
      scrollOffset: start,
      crossAxisOffset: 0,
      mainAxisExtent: index.offset(child + 1) - start,
      crossAxisExtent: width,
    );
  }

  @override
  double computeMaxScrollOffset(int childCount) => index.offset(childCount);
}

class _LyricPaint {
  const _LyricPaint(this.foreground, this.background);
  final Color foreground, background;
}

/// Contrast is measured after compositing against the surface painted by the
/// lyric view, including every interpolated foreground/background pair.
class _LyricPalette {
  _LyricPalette(ColorScheme scheme) : surface = scheme.surface {
    final tint = Color.alphaBlend(
      scheme.primaryContainer.withValues(alpha: .3),
      surface,
    );
    active = _LyricPaint(_readable(scheme.primary, tint), tint);
    played = _LyricPaint(
      _readable(scheme.onSurfaceVariant.withValues(alpha: .5), surface),
      surface,
    );
    upcoming = _LyricPaint(
      _readable(scheme.onSurfaceVariant, surface),
      surface,
    );
  }

  final Color surface;
  late final _LyricPaint active, played, upcoming;

  _LyricPaint interpolate(_LyricPaint from, _LyricPaint to, double t) {
    final background = Color.lerp(from.background, to.background, t)!;
    return _LyricPaint(
      _readable(Color.lerp(from.foreground, to.foreground, t)!, background),
      background,
    );
  }

  static Color _readable(Color foreground, Color background) {
    final y = background.computeLuminance();
    bool readable(Color color) {
      final x = Color.alphaBlend(color, background).computeLuminance();
      return x > y
          ? (x + .05) >= 4.5 * (y + .05)
          : (y + .05) >= 4.5 * (x + .05);
    }

    if (readable(foreground)) return foreground;
    final opaque = foreground.withValues(alpha: 1);
    if (readable(opaque)) {
      // Preserve the played-line tint at the lowest readable opacity.
      var lower = foreground.a, upper = 1.0;
      for (var i = 0; i < 8; i++) {
        final mid = (lower + upper) / 2;
        if (readable(foreground.withValues(alpha: mid))) {
          upper = mid;
        } else {
          lower = mid;
        }
      }
      return foreground.withValues(alpha: upper);
    }
    return readable(Colors.black) ? Colors.black : Colors.white;
  }
}

/// 拖动预览节流帮助函数（PRD §5.6.4：手指按住拖动期间 ≤ 50ms/次）。
class LyricPreviewThrottle {
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  bool shouldUpdate() {
    final now = DateTime.now();
    if (now.difference(_last).inMilliseconds >= 50) {
      _last = now;
      return true;
    }
    return false;
  }
}
