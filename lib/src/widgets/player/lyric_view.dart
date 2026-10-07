import 'dart:async';

import 'package:flutter/material.dart';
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
  bool get hasTranslation => _translated != null && !_translated!.isEmpty;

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

/// 歌词视图（PRD §5.6.4 像素级规格）。
///
/// - 活动行 18sp bold primary；非活动行 16sp onSurfaceVariant；行高 1.5；
/// - 当前行背景 primaryContainer @ 30% 透明度，圆角 8dp；
/// - 换行 / seek 定位 300ms 平滑滚动，目标行居中；
/// - 进入方式：点按全屏播放器大封面切换（再点切回封面）。
class LyricView extends StatefulWidget {
  const LyricView({
    super.key,
    required this.controller,
    required this.positionStream,
    required this.seekEventStream,
    this.onActiveTextChanged,
    this.onSeekTo,
  });

  final LyricController controller;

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

class _LyricViewState extends State<LyricView> {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _itemKeys = {};
  final List<StreamSubscription<Duration>> _subscriptions = [];

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _subscriptions.addAll([
      widget.positionStream.listen(widget.controller.locateTo),
      widget.seekEventStream.listen(widget.controller.locateTo),
    ]);
    // 初始定位（恢复断点时立即到位）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.onActiveTextChanged?.call(widget.controller.activeText);
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _scrollController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    widget.onActiveTextChanged?.call(widget.controller.activeText);
    if (!mounted) return;
    _scrollToActiveLine();
  }

  GlobalKey _keyFor(int index) =>
      _itemKeys.putIfAbsent(index, () => GlobalKey(debugLabel: 'lyric_$index'));

  /// 滚动使目标行居中（300ms 平滑）；连续触发时新动画覆盖旧动画（不排队）。
  ///
  /// 实现说明：不用 Scrollable.ensureVisible（部分模拟器上调用后无效果，
  /// 实测 offset 不变）；改为 localToGlobal 精确计算目标行在内容坐标中的
  /// 位置，直接 animateTo —— 行为可控且对所有行（含离屏）有效。
  void _scrollToActiveLine() {
    final controller = widget.controller;
    final index = controller.activeIndex;
    if (index < 0 || !_scrollController.hasClients) return;

    final key = _keyFor(index);
    final context = key.currentContext;
    if (context == null) {
      // 首帧尚未布局：下一帧再滚动。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToActiveLine();
      });
      return;
    }

    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.attached) return;

    final scrollRenderObject =
        _scrollController.position.context.storageContext.findRenderObject();
    if (scrollRenderObject is! RenderBox) return;

    // 行在滚动内容坐标系中的位置（含当前滚动偏移）。
    final lineY = renderObject
        .localToGlobal(Offset.zero, ancestor: scrollRenderObject)
        .dy;
    // 目标：行中心对齐视口中心。
    final position = _scrollController.position;
    final target = (position.pixels + lineY - position.viewportDimension / 2)
        .clamp(position.minScrollExtent, position.maxScrollExtent);

    _scrollController.animateTo(
      target.toDouble(),
      duration: UiMotion.lyricScroll,
      curve: UiMotion.lyricScrollCurve,
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final lyrics = controller.lyrics;

    if (lyrics == null || lyrics.isEmpty) {
      // 无歌词占位（PRD §5.6.4：无关联 lrc 时显示"无歌词"占位）。
      return Center(
        child: Text(
          '无歌词',
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );
    }

    // 真正的全量构建：SingleChildScrollView + Column。
    // 注意 ListView(children:) 仍是 sliver 惰性挂载（离屏行 context 为 null，
    // ensureVisible 滚不过去）；Column 才会构建全部行，任意行可定位。
    return SingleChildScrollView(
      controller: _scrollController,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 96),
        child: Column(
          children: [
            for (var index = 0; index < lyrics.lines.length; index++)
              _buildLine(context, controller, lyrics, index),
          ],
        ),
      ),
    );
  }

  Widget _buildLine(
    BuildContext context,
    LyricController controller,
    Lyrics lyrics,
    int index,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final line = lyrics.lines[index];
    final isActive = index == controller.activeIndex;
    // 歌词独立字体缩放（用户设置，不影响其他界面）与全屏档基准字号相乘：
    // 一个是倍率、一个是基准，两者职责不同，不互相覆盖（T-B03）。
    final fontScale =
        context.watch<UiSettingsProvider>().lyricFontScale;
    final style = context.watch<PlayerLyricSettingsProvider>().settings;

      return GestureDetector(
          // 点击歌词行 → 立即 seek 到该行（用户反馈：点击歌词跳转进度）。
          onTap: () {
            final callback = widget.onSeekTo;
            if (callback != null) {
              debugPrint('[Lyric] 点击行 $index → seek ${line.timestamp}');
              callback(line.timestamp);
            }
          },
          child: Padding(
          key: _keyFor(index),
          padding: const EdgeInsets.symmetric(vertical: UiSpacing.xSmall),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: UiSpacing.medium,
              vertical: UiSpacing.small,
            ),
            decoration: BoxDecoration(
              color: isActive
                  ? scheme.primaryContainer.withValues(alpha: 0.3)
                  : null,
              borderRadius: BorderRadius.circular(UiRadii.control),
            ),
            child: Text(
              // 原/译切换在同一处生效（T-B02）：displayText 未开译文时就是原文。
              controller.displayText(line.text),
              // 逐字符断行（不做单词边界保护），避免超长 CJK 串溢出（PRD §4.7）。
              softWrap: true,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: isActive
                    ? style.fullActiveFontSize * fontScale
                    : style.fullInactiveFontSize * fontScale,
                fontWeight: isActive ? FontWeight.bold : FontWeight.w400,
                // 已过行再压暗一档（V-E03，对齐 kikoflu 的 alpha 0.5）：
                // 光靠字号差在长册里不够分辨"读到哪儿了"，而 ASMR 单册
                // 上千行，滚动位置感全靠这一层。未播的行保持原色。
                color: isActive
                    ? scheme.primary
                    : (index < controller.activeIndex
                        ? scheme.onSurfaceVariant.withValues(alpha: 0.5)
                        : scheme.onSurfaceVariant),
                height: style.fullLineHeight,
              ),
            ),
          ),
          ),
      );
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
