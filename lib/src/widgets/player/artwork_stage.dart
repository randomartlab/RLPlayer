import 'dart:io';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show GestureDisposition, ScaleGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';

import '../../providers/player_lyric_settings.dart';
import '../../providers/ui_settings_provider.dart';
import '../../services/privacy_mode.dart';
import '../../services/audio_motion_controller.dart';
import '../../services/motion_director.dart';
import '../../utils/artwork_pages.dart';
import '../../utils/cover_loading.dart';
import '../../utils/ui_tokens.dart';
import '../artwork_image.dart';
import 'artwork_zoom.dart';
import 'lyric_view.dart';

/// 播放页画面舞台：封面与作品插画横向切换，当前歌词句压在画面底部。
///
/// 四个角的分工：
/// - 这个组件只管画面槽位（4:3、圆角 [UiRadii.cover]）、内层翻页、页码圆点、
///   底部叠加的当前句；页签、模式切换、外层 PageView 的 physics 都归调用方；
/// - 歌词只显示 [LyricController.activeText]，没有当前句就整条不画（含首句前
///   与行间空隙），不回落专辑名，也不放 ♪；
/// - 隐私模式打开时叠加歌词整条隐藏；图片的模糊/遮蔽由 [ArtworkImage] 自己处理；
/// - 图片按槽位宽 × DPR 降采样解码（[coverCacheWidthFor] 夹到 120..1024），
///   只构建 PageView 自己缓存的相邻页；
/// - 播放中每换一句当前歌词，画面轻轻颤一下（约半秒的位移+放大回弹）。
///   这是跟着歌词时间轴的律动，不是音频频谱分析；暂停、开启「减少动态」
///   或无当前句时不触发，静止时画面与普通图片完全一致；
/// - 画面区域支持双指捏合放大（1–4 倍）：放大后单指拖动平移、翻页锁住，
///   捏回原大（或点当前页圆点）恢复翻页；律动的缩放/调色/光晕叠加在缩放
///   之上，翻到别的图时缩放归位。
class ArtworkStage extends StatefulWidget {
  const ArtworkStage({
    super.key,
    required this.pages,
    required this.lyricController,
    this.initialPage = 0,
    this.onPageChanged,
    this.onTap,
    this.onLongPress,
    this.heroTag,
    this.fallbackLabel,
    this.playing = false,
  });

  final List<ArtworkPage> pages;
  final LyricController lyricController;
  final int initialPage;
  final ValueChanged<int>? onPageChanged;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 只挂在封面页（索引 0）上的 Hero tag；null 不挂。
  final String? heroTag;
  final String? fallbackLabel;

  /// 是否正在播放：只有播放中换当前句才让画面颤一下。
  final bool playing;

  @override
  State<ArtworkStage> createState() => _ArtworkStageState();
}

/// 双指一落下就立刻接受手势的 scale 识别器。
///
/// 默认的 [ScaleGestureRecognizer] 要等两指间距变化超过 slop 才接受；这期间
/// 祖先「封面 ↔ 歌词」PageView 的横向拖动识别器会先接受其中一根手指，把
/// 捏合打断（实测放大停在 1.33 倍）。第二根手指落下时主动接受，两根手指
/// 各自的手势竞技场当场结算，祖先与内层的拖动识别器全部落败。
/// 单指时行为与默认一致：不主动接受，停在原地也不会吞掉点击或翻页。
class _EagerPinchScaleRecognizer extends ScaleGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    if (pointerCount >= 2) {
      resolve(GestureDisposition.accepted);
    }
  }
}

class _ArtworkStageState extends State<ArtworkStage>
    with TickerProviderStateMixin {
  static const double _dotBarHeight = 14;

  late final PageController _controller = PageController(
    initialPage: _clampIndex(widget.initialPage),
  );
  late int _index = _clampIndex(widget.initialPage);

  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );
  String? _lastLyricText;

  late final AudioMotionController _motion = AudioMotionController.instance;
  final ValueNotifier<int> _frameTick = ValueNotifier<int>(0);
  Ticker? _motionTicker;

  final ArtworkZoomController _zoom = ArtworkZoomController();
  final Set<int> _pointers = {};
  bool _pagerLocked = false;
  bool _zoomActive = false;
  Size _slotSize = Size.zero;
  final Map<String, ImageProvider> _pageProviders = {};
  final Map<String, double> _pageAspects = {};

  // 稳定对象：每次 build 新建 Listenable.merge 会让旧监听被移除，控制器会
  // 以为界面已卸载而停流，下一帧又重启。
  late final Listenable _pulseAndMotion = Listenable.merge([
    _pulse,
    _motion,
    _frameTick,
  ]);

  @override
  void initState() {
    super.initState();
    _lastLyricText = widget.lyricController.activeText;
    widget.lyricController.addListener(_onLyricChanged);
    _motion.addListener(_onMotionChanged);
    _zoom.addListener(_onZoomChanged);
    if (_motion.enabled) _startMotionTicker();
  }

  void _onMotionChanged() {
    if (!mounted) return;
    if (_motion.enabled) _startMotionTicker();
  }

  void _startMotionTicker() {
    _motionTicker ??= createTicker(_onMotionTick);
    if (!_motionTicker!.isActive) _motionTicker!.start();
  }

  void _onMotionTick(Duration _) {
    final d = _motion.director;
    d.tick();
    _frameTick.value++;
    final snap = d.snapshot();
    if (!_motion.enabled || snap.isStill) {
      _motionTicker?.stop();
    }
  }

  /// 当前句变化时触发一次轻颤；同句内的位置刷新不重复触发。
  void _onLyricChanged() {
    final text = widget.lyricController.activeText;
    if (text == _lastLyricText) return;
    _lastLyricText = text;
    if (!widget.playing) return;
    if (text == null || text.trim().isEmpty) return;
    if (MediaQuery.disableAnimationsOf(context)) return;
    _pulse.forward(from: 0);
  }

  int _clampIndex(int index) {
    if (widget.pages.isEmpty) return 0;
    return index.clamp(0, widget.pages.length - 1);
  }

  @override
  void didUpdateWidget(covariant ArtworkStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lyricController != widget.lyricController) {
      oldWidget.lyricController.removeListener(_onLyricChanged);
      widget.lyricController.addListener(_onLyricChanged);
      _lastLyricText = widget.lyricController.activeText;
    }
    final last = widget.pages.isEmpty ? 0 : widget.pages.length - 1;
    if (_index > last) {
      _index = last;
      // 列表变短（扫描刷新后插画被删）时把停在消失页上的控制器拉回末页。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _controller.hasClients) _controller.jumpToPage(_index);
      });
    }
    final before = oldWidget.pages.map((p) => p.identity).toList();
    final after = widget.pages.map((p) => p.identity).toList();
    if (!listEquals(before, after)) _zoom.reset();
  }

  @override
  void dispose() {
    _motion.removeListener(_onMotionChanged);
    _zoom.removeListener(_onZoomChanged);
    _zoom.dispose();
    _motionTicker?.dispose();
    _frameTick.dispose();
    widget.lyricController.removeListener(_onLyricChanged);
    _pulse.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onPageChanged(int index) {
    if (index == _index) return;
    _zoom.reset();
    setState(() => _index = index);
    widget.onPageChanged?.call(index);
  }

  void _goTo(int index) {
    if (index == _index) {
      // 再点一次当前页的圆点：放大时回到原大。
      _zoom.reset();
      return;
    }
    if (!_controller.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.jumpToPage(index);
    } else {
      _controller.animateToPage(
        index,
        duration: UiMotion.primary,
        curve: UiMotion.entryCurve,
      );
    }
  }

  // ── 双指缩放 ────────────────────────────────────────────────────────────

  String get _currentPageId => widget.pages.isEmpty
      ? const ArtworkPage.empty().identity
      : widget.pages[_index].identity;

  /// 缩放或手指数变化后，同步翻页器锁定与暂停区的拖动接管。
  void _onZoomChanged() {
    if (!mounted) return;
    final zoomed = _zoom.value.isZoomed;
    final locked = zoomed || _pointers.length >= 2;
    if (zoomed == _zoomActive && locked == _pagerLocked) return;
    setState(() {
      _zoomActive = zoomed;
      _pagerLocked = locked;
    });
  }

  void _onPointerEvent(PointerEvent event) {
    if (event is PointerDownEvent) {
      _pointers.add(event.pointer);
    } else {
      _pointers.remove(event.pointer);
    }
    _onZoomChanged();
  }

  /// 用当前页已解码的图片拿真实宽高比，给平移边界用；拿不到时按铺满槽位算。
  void _ensureAspect() {
    final id = _currentPageId;
    if (_pageAspects.containsKey(id)) return;
    final provider = _pageProviders[id];
    if (provider == null || _pageAspects[id] != null) return;
    final stream = provider.resolve(createLocalImageConfiguration(context));
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        stream.removeListener(listener);
        final w = info.image.width;
        final h = info.image.height;
        if (w <= 0 || h <= 0 || !mounted) return;
        final aspect = w / h;
        _pageAspects[id] = aspect;
        if (mounted && id == _currentPageId) _zoom.setContentAspect(aspect);
      },
      onError: (Object error, StackTrace? stackTrace) {
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
  }

  void _onScaleStart(ScaleStartDetails details) {
    if (details.pointerCount < 2) return;
    _ensureAspect();
    _zoom.beginGesture(
      slotSize: _slotSize,
      focal: details.localFocalPoint,
      contentAspect: _pageAspects[_currentPageId],
    );
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    if (_slotSize.isEmpty) return;
    if (details.pointerCount >= 2) {
      _zoom.updateGesture(
        focal: details.localFocalPoint,
        gestureScale: details.scale,
      );
    } else if (_zoom.value.isZoomed) {
      // 捏合后抬起一根手指：剩下的手指继续平移。这个手势仍归 scale 识别器，
      // 不会再经过下面接管单指拖动的两个拖动识别器。
      _zoom.panBy(details.focalPointDelta);
    }
  }

  /// 放大状态下由横向/纵向拖动识别器接管单指拖动：平移画面，同时不让外层
  /// 「封面 ↔ 歌词」翻页器把这个手势抢走。
  void _onZoomDrag(DragUpdateDetails details) {
    _zoom.panBy(details.delta);
  }

  Matrix4 _zoomMatrix(ArtworkZoomView view) {
    final m = Matrix4.identity();
    if (!view.isZoomed) return m;
    m.translateByDouble(view.offset.dx, view.offset.dy, 0, 1);
    m.scaleByDouble(view.scale, view.scale, 1, 1);
    return m;
  }

  @override
  Widget build(BuildContext context) {
    final pages = widget.pages.isEmpty
        ? const [ArtworkPage.empty()]
        : widget.pages;
    final multi = pages.length > 1;
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        const ratio = 4 / 3;
        final availableHeight = constraints.hasBoundedHeight
            ? math.max(0.0, constraints.maxHeight - (multi ? _dotBarHeight : 0))
            : double.infinity;
        double width;
        double height;
        if (constraints.hasBoundedWidth) {
          width = constraints.maxWidth;
          height = width / ratio;
          if (height > availableHeight) {
            height = availableHeight;
            width = height * ratio;
          }
        } else if (availableHeight.isFinite) {
          height = availableHeight;
          width = height * ratio;
        } else {
          width = 320;
          height = 240;
        }
        // 竖屏与沉浸层里槽位的实际宽度略有差别（页面左右留白 vs 全宽）。
        // 解码尺寸按屏宽固定，免得进出沉浸时换一个 ResizeImage 键、整张图
        // 重新解码闪一下；横屏左栏窄，按实测槽宽解码。
        final screen = MediaQuery.sizeOf(context);
        final decodeWidth = coverCacheWidthFor(
          context,
          screen.width > screen.height ? width : screen.width,
        );
        final slot = Size(width, height);
        if (slot != _slotSize) {
          _slotSize = slot;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _zoom.setSlotSize(_slotSize);
          });
        }

        final framed = ClipRRect(
          borderRadius: BorderRadius.circular(UiRadii.cover),
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedBuilder(
                animation: _pulseAndMotion,
                child: ColoredBox(
                  color: scheme.surfaceContainerHighest,
                  child: PageView.builder(
                    key: const ValueKey('artwork_stage_pager'),
                    controller: _controller,
                    itemCount: pages.length,
                    allowImplicitScrolling: true,
                    onPageChanged: _onPageChanged,
                    physics: multi && !_pagerLocked
                        ? null
                        : const NeverScrollableScrollPhysics(),
                    itemBuilder: (context, index) => _buildPage(
                      context,
                      pages[index],
                      index,
                      decodeWidth,
                    ),
                  ),
                ),
                builder: (context, child) {
                  final t = _pulse.value;
                  final pulseActive = t > 0 && t < 1;
                  final motion = AudioMotionController.instance;
                  final snap = motion.enabled
                      ? motion.director.snapshot()
                      : const MotionSnapshot();
                  final motionActive = motion.enabled && !snap.isStill;

                  var dx = 0.0;
                  var dy = 0.0;
                  var scale = 1.0;
                  if (pulseActive) {
                    final decay = (1 - t) * (1 - t);
                    dx += 2.6 * math.sin(t * math.pi * 5) * decay;
                    dy += 1.6 * math.sin(t * math.pi * 4) * decay;
                    scale *= 1 + 0.018 * math.sin(t * math.pi) * (1 - t * 0.4);
                  }

                  // 包裹层的 Widget 类型和层级必须恒定：旧写法在静止 / 律动之间
                  // 切换 Transform.translate ↔ Transform(+ColorFiltered)，会让
                  // 下面的 PageView 元素被卸载重建，PageController 带着
                  // initialPage=0 重新挂载——每一下鼓点都把用户滑到的插画弹回封面。
                  // 静止时这里只是一个单位矩阵的 Transform 和单位色彩矩阵，
                  // 视觉结果与直接放原图相同。
                  final m = Matrix4.identity();
                  if (motionActive) {
                    if (snap.tiltX.abs() + snap.tiltY.abs() > 0.0001) {
                      m.setEntry(3, 2, 0.0015);
                    }
                    m.rotateX(snap.tiltX);
                    m.rotateY(snap.tiltY);
                    m.rotateZ(snap.rotationZ);
                    m.scale(scale * snap.scale);
                    m.translate(dx + snap.dx, dy + snap.dy);
                  } else if (dx != 0 || dy != 0 || scale != 1) {
                    m.translate(dx, dy);
                    m.scale(scale, scale);
                  }
                  return Transform(
                    key: const ValueKey('artwork_stage_pulse'),
                    transform: m,
                    alignment: Alignment.center,
                    child: ColorFiltered(
                      key: const ValueKey('artwork_stage_color'),
                      colorFilter: ColorFilter.matrix(
                        _motionColorMatrix(
                          motionActive ? snap.saturation : 0,
                          motionActive ? snap.brightness : 0,
                        ),
                      ),
                      child: child!,
                    ),
                  );
                },
              ),
              if (_motion.enabled)
                AnimatedBuilder(
                  animation: _frameTick,
                  builder: (context, _) {
                    final snap = _motion.enabled
                        ? _motion.director.snapshot()
                        : const MotionSnapshot();
                    if (snap.isStill) return const SizedBox.shrink();
                    return Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          key: const ValueKey('artwork_stage_overlay'),
                          painter: _MotionOverlayPainter(
                            snapshot: snap,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: _ArtworkLyricBar(controller: widget.lyricController),
                ),
              ),
            ],
          ),
        );

        return GestureDetector(
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: SizedBox(
            width: width,
            height: height + (multi ? _dotBarHeight : 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: width,
                  height: height,
                  child: _buildInteractiveSurface(framed),
                ),
                if (multi)
                  SizedBox(
                    height: _dotBarHeight,
                    child: _buildDots(context, pages, scheme),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 画面槽位的输入层。三层的类型与层级始终不变（只在回调的开关上切换），
  /// 下面的 PageView 元素不会被重建——和律动包裹层是同一个教训。
  ///
  /// - [Listener] 只数手指数：第二根手指一落下就锁住内层翻页器（物理改为
  ///   NeverScrollable，正在进行的横滑被取消），捏合不会变成翻页；
  /// - 外层 [GestureDetector] 平时只有几个可选拖动回调；放大后接管单指拖动
  ///   做平移，并把外层「封面 ↔ 歌词」翻页器的横滑挡在竞技场外；
  /// - 内层 [RawGestureDetector] 常驻双指识别器（[_EagerPinchScaleRecognizer]），
  ///   只认双指及以上的捏合，但第二根手指一落下就赢下竞技场。
  Widget _buildInteractiveSurface(Widget child) {
    return Listener(
      onPointerDown: _onPointerEvent,
      onPointerUp: _onPointerEvent,
      onPointerCancel: _onPointerEvent,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: _zoomActive ? _onZoomDrag : null,
        onVerticalDragUpdate: _zoomActive ? _onZoomDrag : null,
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: <Type, GestureRecognizerFactory>{
            _EagerPinchScaleRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  _EagerPinchScaleRecognizer
                >(
                  _EagerPinchScaleRecognizer.new,
                  (_EagerPinchScaleRecognizer instance) {
                    instance
                      ..onStart = _onScaleStart
                      ..onUpdate = _onScaleUpdate;
                  },
                ),
          },
          child: child,
        ),
      ),
    );
  }

  Widget _buildPage(
    BuildContext context,
    ArtworkPage page,
    int index,
    int decodeWidth,
  ) {
    final path = page.path;
    final url = page.url;
    ImageProvider? provider;
    if (path != null) {
      provider = ResizeImage(
        FileImage(File(path)),
        width: decodeWidth,
        allowUpscaling: false,
      );
    } else if (url != null) {
      provider = ResizeImage(
        CachedNetworkImageProvider(url),
        width: decodeWidth,
        allowUpscaling: false,
      );
    }
    if (provider != null) _pageProviders[page.identity] = provider;
    Widget image = ArtworkImage(
      identity: page.identity,
      image: provider,
      fit: BoxFit.contain,
      radius: UiRadii.cover,
      fallbackLabel: widget.fallbackLabel,
    );
    // 缩放层常驻（静止时是单位矩阵）：和律动层一样，元素位置不变才不会
    // 让图片在捏合起止的那一帧重新解码闪一下。
    image = ValueListenableBuilder<ArtworkZoomView>(
      valueListenable: _zoom,
      child: image,
      builder: (context, view, child) => Transform(
        key: ValueKey('artwork_stage_zoom_$index'),
        alignment: Alignment.center,
        transform: _zoomMatrix(view),
        child: child,
      ),
    );
    // 只在封面页且在封面这一页时挂 Hero：滑到插画页再退出播放器时，
    // 若 Hero 还留在不可见的封面页上，转场会从错位的那张图起飞。
    if (index == 0 && _index == 0 && widget.heroTag != null) {
      image = Hero(
        tag: widget.heroTag!,
        flightShuttleBuilder: artworkFlightShuttle,
        placeholderBuilder: artworkFlightPlaceholder,
        child: image,
      );
    }
    return image;
  }

  Widget _buildDots(
    BuildContext context,
    List<ArtworkPage> pages,
    ColorScheme scheme,
  ) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < pages.length; i++)
          Semantics(
            button: true,
            selected: i == _index,
            label: '第 ${i + 1} 张，共 ${pages.length} 张',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _goTo(i),
              child: SizedBox(
                width: i == _index ? 22 : 14,
                height: _dotBarHeight,
                child: Center(
                  child: AnimatedContainer(
                    duration: reduceMotion ? Duration.zero : UiMotion.primary,
                    curve: UiMotion.entryCurve,
                    width: i == _index ? 16 : 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: i == _index
                          ? scheme.primary
                          : scheme.onSurfaceVariant.withValues(alpha: .35),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 画面底部的当前句：透明→黑 72% 的渐变托底，白字 + 四向黑描边。
///
/// 没有当前句（无歌词、首句之前、行间空隙）时整条不画，保持画面干净。
class _ArtworkLyricBar extends StatelessWidget {
  const _ArtworkLyricBar({required this.controller});

  final LyricController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final privacy = context.watch<PrivacyModeStore>().current;
        final text = privacy.enabled ? null : controller.activeText;
        if (text == null || text.isEmpty) return const SizedBox.shrink();
        final settings = context.watch<PlayerLyricSettingsProvider>().settings;
        final scale = context.watch<UiSettingsProvider>().lyricFontScale;
        final reduceMotion = MediaQuery.disableAnimationsOf(context);
        final style = TextStyle(
          color: Colors.white,
          fontSize: settings.smallFontSize * scale,
          height: settings.smallLineHeight,
          fontWeight: FontWeight.w700,
          // 四向偏移做描边：白底封面或亮色插画上白字也能读。
          shadows: const [
            Shadow(color: Color(0xF2000000), offset: Offset(-1.4, 0)),
            Shadow(color: Color(0xF2000000), offset: Offset(1.4, 0)),
            Shadow(color: Color(0xF2000000), offset: Offset(0, -1.4)),
            Shadow(color: Color(0xF2000000), offset: Offset(0, 1.4)),
          ],
        );
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withValues(alpha: 0),
                Colors.black.withValues(alpha: .72),
              ],
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 28, 16, 10),
            child: AnimatedSwitcher(
              duration: reduceMotion ? Duration.zero : UiMotion.lyricFade,
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.center,
                children: [...previous, ?current],
              ),
              child: Text(
                text,
                key: ValueKey(text),
                style: style,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        );
      },
    );
  }
}


List<double> _motionColorMatrix(double saturation, double brightness) {
  final s = 1 + saturation;
  final inv = 1 - s;
  const lr = 0.2126, lg = 0.7152, lb = 0.0722;
  final b = brightness * 255.0;
  return [
    inv * lr + s, inv * lg, inv * lb, 0, b,
    inv * lr, inv * lg + s, inv * lb, 0, b,
    inv * lr, inv * lg, inv * lb + s, 0, b,
    0, 0, 0, 1, 0,
  ];
}

/// 画柔光、涟漪描边与底部频谱条；全部在圆角裁切内，不改图片本身。
class _MotionOverlayPainter extends CustomPainter {
  _MotionOverlayPainter({required this.snapshot, required this.color});

  final MotionSnapshot snapshot;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    if (snapshot.glow > 0.005) {
      final glow = snapshot.glow;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 + 4 * glow
        ..color = color.withValues(alpha: (0.5 * glow).clamp(0.0, 0.65))
        ..maskFilter = MaskFilter.blur(BlurStyle.outer, 5 + 9 * glow);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect.deflate(2), const Radius.circular(UiRadii.cover)),
        paint,
      );
    }
    for (final ring in snapshot.ripples) {
      final inset = math.max(0.0, 12.0 - ring.radius);
      final rr = RRect.fromRectAndRadius(
        rect.deflate(inset),
        Radius.circular(math.max(3.0, UiRadii.cover - inset * 0.6)),
      );
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = Colors.white.withValues(alpha: ring.opacity.clamp(0.0, 0.6));
      canvas.drawRRect(rr, paint);
    }
    var anyBar = false;
    for (final b in snapshot.bars) {
      if (b > 0.005) anyBar = true;
    }
    if (anyBar) {
      final barPaint = Paint()..color = color.withValues(alpha: 0.62);
      final baseY = size.height - 12;
      for (var i = 0; i < snapshot.bars.length; i++) {
        final h = math.max(1.5, 12.0 * snapshot.bars[i]);
        final left = 14.0 + i * 6.0;
        final r = RRect.fromRectAndRadius(
          Rect.fromLTWH(left, baseY - h, 3.0, h),
          const Radius.circular(1.5),
        );
        canvas.drawRRect(r, barPaint);
      }
    }
  }

  @override
  bool shouldRepaint(_MotionOverlayPainter oldDelegate) => true;
}
