import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import 'src/models/work.dart';
import 'src/providers/audio_provider.dart';
import 'src/providers/download_provider.dart';
import 'src/providers/library_provider.dart';
import 'src/providers/subtitle_library_provider.dart';
import 'src/providers/update_provider.dart';
import 'src/services/privacy_mode.dart';
import 'src/providers/mirror_provider.dart';
import 'src/providers/online_provider.dart';
import 'src/providers/playlist_provider.dart';
import 'src/providers/player_lyric_settings.dart';
import 'src/providers/preferences_provider.dart';
import 'src/providers/theme_mode.dart';
import 'src/providers/theme_provider.dart';
import 'src/providers/ui_settings_provider.dart';
import 'src/screens/audio_player_screen.dart';
import 'src/screens/main_screen.dart';
import 'src/services/app_log.dart';
import 'src/widgets/meta_warmer.dart';
import 'src/widgets/mini_player_visibility.dart';
import 'src/services/audio_player_service.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'src/services/screen_awake_service.dart';
import 'src/services/download_service.dart';
import 'src/services/history_service.dart';
import 'src/services/net_meta_service.dart';
import 'src/utils/theme.dart';
import 'src/widgets/storage_permission_gate.dart';

/// KikoLocal —— KikoFlu 像素级复刻的本地播放安卓音乐播放器。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 把全项目散落的 debugPrint 接进应用内日志缓冲（kikoflu 同款做法）：
  // [Auth]/[Audio]/[Session]/[Review] 等既有标记日志无需改造就能在
  // 「应用内日志」页看到；logcat 通道保持不变。
  final consolePrint = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) {
    AppLog.instance.info('App', message ?? '');
    consolePrint(message, wrapWidth: wrapWidth);
  };

  // 播放后端：ExoPlayer（Android 默认）。
  // 实测 MuMu ARM64：音频实际在播（AudioTrack 已建），但平台位置事件不回调
  // → positionStream 冻结；已用 createPositionStream 本地外推修复（见 AudioPlayerProvider）。
  // media_kit 后端在该环境卡 idle，仅留 fork 备用（不启用）。

  // 常亮偏好要在播放内核建立前恢复（T-A07）：晚一步的话，首帧的 sync 会按
  // 默认值「关」下发，表现成「设置里开着，刚进 App 时屏幕不常亮」。
  await ScreenAwakeService.load();

  // 播放内核：audio_service 后台服务 + just_audio（KikoFlu 播放组合沿用）。
  // 初始化失败时降级为无后台通知栏模式，保证 App 正常启动（防启动卡 splash）。
  AudioPlayerHandler handler;
  try {
    handler = await AudioService.init(
      builder: AudioPlayerHandler.new,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'dev.kikolocal.channel.audio',
        androidNotificationChannelName: 'RLPlayer 播放',
        // 暂停时**不**撤销前台服务：撤销后 MIUI/华为等 ROM 会顺势杀进程，
        // 表现为「暂停一会儿再点播放没反应」（借鉴 kikoflu E-B06）。
        // 划掉任务由 AudioPlayerHandler.onTaskRemoved 正常收尾，不留僵尸服务。
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: false,
      ),
    );
  } catch (e) {
    debugPrint('AudioService.init 失败，降级为无后台服务模式：$e');
    handler = AudioPlayerHandler();
  }

  // 全局异常兜底（E-F01）：未捕获异常/异步错误一律进日志缓冲，
  // 避免直接崩掉或红屏，并让「应用内日志页」能回看现场。
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    AppLog.instance.error('Flutter', details.exceptionAsString());
  };
  runZonedGuarded<void>(() => runApp(KikoLocalApp(handler: handler)),
      (error, stack) {
    AppLog.instance.error(
        'Zone', '$error\n${stack.toString().split('\n').take(6).join('\n')}');
  });
}

/// 全局路由深度观察者（被 MaterialApp 引用）。
final _RouteDepthObserver _routeObserver = _RouteDepthObserver();

/// 根导航 key：悬浮层位于 MaterialApp.builder（Navigator 之上），
/// 直接 Navigator.of(builderContext) 找不到 Navigator——所有浮层跳转
/// 一律走该 key（2026-09-05 实机修复：此前点「播放器」无反应的根因）。
final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<ScaffoldMessengerState> rootMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// 记录根导航器真实路由栈（主页之上有无二级页面）。
///
/// 用「真实栈」而非计数器：didPush/didPop/didRemove/didReplace/didShow
/// 全量维护，任何路径（含系统返回/手势）都不会产生 depth 残留——
/// 修复实机反馈 2026-09-02：切页面后出现两个迷你条（计数器多计导致
/// 主页 overlay 条与自带条共存）。
class _RouteDepthObserver extends NavigatorObserver {
  final List<Route<dynamic>> _stack = <Route<dynamic>>[];

  /// 栈深度（0 = 只有主页）。
  final ValueNotifier<int> depth = ValueNotifier<int>(0);

  /// 路由变化通知：push/pop 立即触发一次，500ms 后再触发一次，
  /// 让新页面 initState（如播放页 active=true）完成后全局条重新判断。
  final ValueNotifier<int> version = ValueNotifier<int>(0);

  /// 当前最顶层路由名（用于判断是否在全屏播放页等）。
  String? get topRouteName => _stack.isEmpty
      ? null
      : (_stack.last.settings.name?.isNotEmpty == true
          ? _stack.last.settings.name
          : null);

  /// 路由变化后的全局条刷新入口。
  void _notify() {
    depth.value = _stack.isEmpty ? 0 : _stack.length - 1;
    version.value++;
  }

  void _notifyDelayed() {
    Future<void>.delayed(const Duration(milliseconds: 500), () {
      version.value++;
    });
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_stack.isNotEmpty && identical(_stack.last, route)) {
      _stack.removeLast();
    } else {
      _stack.remove(route);
    }
    _notify();
    _notifyDelayed();
    super.didPop(route, previousRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    _notify();
    _notifyDelayed();
    super.didRemove(route, previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) {
      final i = _stack.indexOf(oldRoute);
      if (i >= 0 && newRoute != null) {
        _stack[i] = newRoute;
      }
    } else if (newRoute != null) {
      _stack.add(newRoute);
    }
    _notify();
    _notifyDelayed();
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.add(route);
    _notify();
    _notifyDelayed();
    super.didPush(route, previousRoute);
  }
}

class KikoLocalApp extends StatelessWidget {
  const KikoLocalApp({super.key, required this.handler});

  final AudioPlayerHandler handler;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeSettingsProvider()),
        ChangeNotifierProvider(create: (_) => UiSettingsProvider()),
        ChangeNotifierProvider(create: (_) => AudioPlayerProvider(handler)),
        ChangeNotifierProvider(create: (_) => LibraryProvider()),
        ChangeNotifierProvider(create: (_) => MirrorProvider()),
        ChangeNotifierProvider(create: (_) => PreferencesProvider()),
        // 字幕样式三档（T-B03）与封面下当前行（T-B04）的样式来源。
        ChangeNotifierProvider(create: (_) => PlayerLyricSettingsProvider()),
        // 防社死（T-H02/H03）：单例 store —— 设置页 watch 它，播放内核
        // （不是 widget，拿不到 context）直接读 PrivacyModeStore.instance。
        ChangeNotifierProvider(create: (_) => PrivacyModeStore.instance),
        // 检查新版（T-D06）：红点挂底栏「设置」与设置页条目。
        ChangeNotifierProvider(create: (_) => UpdateProvider()),
      ],
      child: DynamicColorBuilder(
        builder: (lightDynamic, darkDynamic) {
          return MultiProvider(
            providers: [
              // 在线模块依赖镜像与本地库（已下载角标）。
              ChangeNotifierProxyProvider2<MirrorProvider,
                  LibraryProvider, OnlineProvider>(
                create: (context) => OnlineProvider(
                  mirror: context.read<MirrorProvider>(),
                  library: context.read<LibraryProvider>(),
                ),
                update: (context, mirror, library, online) => online!,
              ),
              // 下载即入库：下载目录跟随扫描根目录，队列空闲触发重扫（PRD §5.12）。
              // M11 网络元数据（依赖镜像 + 本地库 DB；DB 异步就绪后重建）。
              ProxyProvider2<MirrorProvider, LibraryProvider,
                  NetMetaService>(
                create: (context) => NetMetaService(
                  mirror: context.read<MirrorProvider>(),
                  db: context.read<LibraryProvider>().database,
                ),
                update: (context, mirror, library, previous) =>
                    library.database != null &&
                            previous?.db != library.database
                        ? NetMetaService(
                            mirror: mirror, db: library.database)
                        : previous!,
              ),
              ChangeNotifierProxyProvider2<LibraryProvider,
                  AudioPlayerProvider, PlaylistProvider>(
                create: (context) => PlaylistProvider(
                  library: context.read<LibraryProvider>(),
                  audio: context.read<AudioPlayerProvider>(),
                ),
                update: (context, library, audio, previous) => previous!,
              ),
              ChangeNotifierProxyProvider<LibraryProvider, DownloadProvider>(
                create: (context) {
                  final library = context.read<LibraryProvider>();
                  final service = DownloadService(
                    downloadRoot:
                        p.join(library.roots.firstOrNull ?? '/storage/emulated/0/Download', 'downloads'),
                  );
                  final provider = DownloadProvider(service);
                  provider.onQueueIdle = (completed) async {
                    await library.rescan(); // 下载完成 → M8 增量扫描入库
                  };
                  // 扫描根目录变化时同步下载目录。
                  library.addListener(() {
                    final root = library.roots.firstOrNull;
                    if (root != null) {
                      service.downloadRoot = p.join(root, 'downloads');
                    }
                  });
                  return provider;
                },
                update: (context, library, previous) => previous!,
              ),
              // 字幕库（T-H10）：库连接与 sidecar 原料都用闭包现取——
              // LibraryProvider 的库是异步打开的，构造时取值会永久停在 null。
              ChangeNotifierProxyProvider<LibraryProvider,
                  SubtitleLibraryProvider>(
                create: (context) {
                  final library = context.read<LibraryProvider>();
                  return SubtitleLibraryProvider(
                    dbProvider: () => library.database,
                    collectSidecarNodes: library.nodesWithLyricOrSubtitle,
                  );
                },
                update: (context, library, previous) => previous!,
              ),
            ],
            child: Consumer<ThemeSettingsProvider>(
              builder: (context, themeSettings, _) {
                final settings = themeSettings.settings;
                final useDynamic = settings.colorSchemeType ==
                    ColorSchemeType.dynamic;

                return _NetMetaBackfillScheduler(
                  child: MaterialApp(
                    navigatorKey: rootNavigatorKey,
                    scaffoldMessengerKey: rootMessengerKey,
                    navigatorObservers: [_routeObserver],
                    title: 'RLPlayer',
                  debugShowCheckedModeBanner: false,
                  // 全局字体缩放（用户设置，叠加系统缩放；上限 2.0 与 PRD §4.7 一致）。
                  builder: (context, child) {
                    final scale =
                        context.watch<UiSettingsProvider>().uiFontScale;
                    final mediaQuery = MediaQuery.of(context);
                    final scaled = (mediaQuery.textScaler.scale(14) / 14) *
                        scale; // 系统缩放 × 用户缩放
                    return MediaQuery(
                      data: mediaQuery.copyWith(
                        textScaler:
                            TextScaler.linear(scaled.clamp(0.5, 2.0)),
                      ),
                      // 悬浮播放球（2026-09-04：取代底部双宿主迷你条）。
                      // 有播放且不在全屏播放页时，屏幕右中显示：
                      // 环状进度 + 中心播放/暂停；下方小按钮进入全屏播放页。
                      child: Stack(
                        children: [
                          if (child != null) Positioned.fill(child: child),
                          const Positioned.fill(
                            child: _GlobalPlayerOrb(),
                          ),
                        ],
                      ),
                    );
                  },
                  theme: AppTheme.lightTheme(
                    useDynamic ? lightDynamic : null,
                    settings.colorSchemeType,
                  ),
                  darkTheme: AppTheme.darkTheme(
                    useDynamic ? darkDynamic : null,
                    settings.colorSchemeType,
                  ),
                  themeMode: settings.toThemeMode(),
                    home: StoragePermissionGate(
                      child: _HistoryRecorder(child: MetaWarmer(child: MainScreen())),
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}


/// 播放历史记录器：订阅播放位置流（≤5s 节流）与暂停/切歌事件写入断点。
class _HistoryRecorder extends StatefulWidget {
  const _HistoryRecorder({required this.child});

  final Widget child;

  @override
  State<_HistoryRecorder> createState() => _HistoryRecorderState();
}

class _HistoryRecorderState extends State<_HistoryRecorder> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _wire());
  }

  void _wire() {
    if (!mounted) return;
    final audio = context.read<AudioPlayerProvider>();
    final library = context.read<LibraryProvider>();
    HistoryService? service;
    void ensureService() {
      service ??= library.database != null
          ? HistoryService(library.database)
          : null;
    }


    // 位置流周期记录（service 内部 5s 节流）。
    audio.positionStream.listen((position) {
      ensureService();
      final track = audio.currentTrack;
      if (track == null) return;
      service?.record(
          track, position.inMilliseconds, audio.duration?.inMilliseconds ?? 0);
    });
    // 暂停时立即落一次断点（突破节流，直接写）。
    audio.playerStateStream.listen((state) {
      ensureService();
      final track = audio.currentTrack;
      if (track == null || state.playing) return;
      ensureService();
      final svc = service;
      if (svc == null) return;
      svc.lastWriteAt = DateTime.fromMillisecondsSinceEpoch(0);
      svc.record(track, audio.handler.player.position.inMilliseconds,
          audio.duration?.inMilliseconds ?? 0);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}


/// 悬浮桌面歌词独立入口（flutter_overlay_window 要求，overlay isolate 运行）。
@pragma('vm:entry-point')
void overlayMain() {
  runApp(const _OverlayLyricApp());
}

class _OverlayLyricApp extends StatelessWidget {
  const _OverlayLyricApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF146683)),
      home: const _OverlayLyricPage(),
    );
  }
}

class _OverlayLyricPage extends StatelessWidget {
  const _OverlayLyricPage();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<dynamic>(
      initialData: '',
      stream: FlutterOverlayWindow.overlayListener,
      builder: (context, snapshot) {
        final text = (snapshot.data ?? '').toString();
        return Material(
          color: Colors.transparent,
          child: Center(
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: scheme.surface.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                text.isEmpty ? '♪' : text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  height: 1.4,
                  color: scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}


/// 启动后调度 NetMeta 后台回填（筛选/排序数据源，一次即可）。
class _NetMetaBackfillScheduler extends StatefulWidget {
  const _NetMetaBackfillScheduler({required this.child});

  final Widget child;

  @override
  State<_NetMetaBackfillScheduler> createState() =>
      _NetMetaBackfillSchedulerState();
}

class _NetMetaBackfillSchedulerState extends State<_NetMetaBackfillScheduler> {
  bool _scheduled = false;

  @override
  Widget build(BuildContext context) {
    if (!_scheduled) {
      _scheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Future<void>.delayed(const Duration(seconds: 8), () async {
          bool _needsCover(LibraryProvider lib, String rj) {
            final w = lib.works
                .where((x) => x.rjCode == rj)
                .firstOrNull;
            return w != null &&
                w.coverSource == CoverSource.placeholder;
          }

          try {
            final library = context.read<LibraryProvider>();
            final service = context.read<NetMetaService>();
            final db = library.database;
            if (db == null) return;
            final existing = (await db.queryAllNetMeta())
                .map((m) => m.rjCode)
                .toSet();
            // 回填条件：缺 NetMeta，或有 NetMeta 但作品仍无封面
            // （实机反馈 2026-09-02：回填先于扫描落库的时序会让封面兜底
            // 落空——getMeta 缓存命中也会跑封面兜底，这里补触发）。
            final missing = library.works
                .where((w) => w.rjCode != null)
                .map((w) => w.rjCode!)
                .where((rj) =>
                    !existing.contains(rj) ||
                    _needsCover(library, rj))
                .toList();
            if (missing.isEmpty) return;
            debugPrint('[NetMeta] 后台回填 ${missing.length} 个作品');
            await service.backfillAll(missing);
            // 回填含封面落盘（cover_source → network）——刷新作品列表。
            if (missing.isNotEmpty) {
              await library.reloadWorks();
            }
          } catch (_) {}
        });
      });
    }
    return widget.child;
  }
}



/// 全局悬浮播放按钮（2026-09-05 结构重做）：
/// 右下角圆形 62dp，不遮挡正文排版：
/// - 单击 = 进入全屏播放页（rootNavigatorKey 跳转，稳定）
/// - 双击 = 播放 / 暂停
/// - 中心图标只读显示播放状态；外圈 = 播放进度
/// 挂在 MaterialApp.builder 顶层，稳定覆盖所有页面最上层
/// （全屏播放页自身与需要净空的页面除外）。
class _GlobalPlayerOrb extends StatefulWidget {
  const _GlobalPlayerOrb();

  @override
  State<_GlobalPlayerOrb> createState() => _GlobalPlayerOrbState();
}

class _GlobalPlayerOrbState extends State<_GlobalPlayerOrb>
    with WidgetsBindingObserver {
  Duration _position = Duration.zero;
  Duration? _duration;
  bool _lastVisible = false;
  double? _x;
  double? _y;
  static bool _hinted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _routeObserver.version.addListener(_onRouteChanged);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _routeObserver.version.removeListener(_onRouteChanged);
    super.dispose();
  }

  void _onRouteChanged() {
    if (mounted) setState(() {});
  }

  void _openPlayer() {
    debugPrint('[Orb] openPlayer push via rootKey');
    rootNavigatorKey.currentState?.push(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: 'AudioPlayer'),
        builder: (context) => const AudioPlayerScreen(),
      ),
    );
  }

  void _togglePlay() {
    final audio = context.read<AudioPlayerProvider>();
    if (audio.isPlaying) {
      audio.pause();
    } else {
      audio.play();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final audio = context.watch<AudioPlayerProvider>();
    final hasTrack = audio.currentTrack != null;
    final topIsPlayer = _routeObserver.topRouteName == 'AudioPlayer';
    final playerOn = AudioPlayerScreen.active || topIsPlayer;
    final held = MiniPlayerController.holdCount.value > 0;
    final visible = hasTrack && !playerOn && !held;
    if (!visible) {
      if (_lastVisible) debugPrint('[Orb] HIDE');
      _lastVisible = false;
      return const SizedBox.shrink();
    }
    if (!_lastVisible) debugPrint('[Orb] SHOW track=${audio.currentTrack?.title}');
    _lastVisible = true;
    if (!_hinted) {
      _hinted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try {
          rootMessengerKey.currentState?.showSnackBar(
            const SnackBar(
              content: Text('悬浮按钮：单击进全屏播放器，双击播放/暂停'),
              duration: Duration(seconds: 3),
            ),
          );
        } catch (_) {}
      });
    }
    final orbSize = 62.0;
    final progress = _duration == null || _duration!.inMilliseconds == 0
        ? 0.0
        : (_position.inMilliseconds / _duration!.inMilliseconds)
            .clamp(0.0, 1.0);
    final playing = audio.isPlaying;

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        if (w <= 0 || h <= 0) return const SizedBox.shrink();
        final maxLeft = (w - orbSize - 8).toDouble();
        final maxTop = (h - orbSize - 16).toDouble();
        // 初始位置：右下角（避开底部导航，留 ~96dp）。
        _x ??= w - orbSize - 14;
        _y ??= h - orbSize - 96;
        final x = _x!.clamp(8.0, maxLeft < 8 ? 8.0 : maxLeft);
        final y = _y!.clamp(12.0, maxTop < 12 ? 12.0 : maxTop);
        return Stack(
          children: [
            Positioned(
              left: x,
              top: y,
              child: GestureDetector(
                onTap: _openPlayer,
                onDoubleTap: _togglePlay,
                onPanUpdate: (d) {
                  setState(() {
                    final nx = x + d.delta.dx;
                    final ny = y + d.delta.dy;
                    _x = nx.clamp(8.0, maxLeft < 8 ? 8.0 : maxLeft);
                    _y = ny.clamp(12.0, maxTop < 12 ? 12.0 : maxTop);
                  });
                },
                onPanEnd: (_) {
                  // 松手吸附左右边缘（贴边），竖直保留当前位置。
                  setState(() {
                    final center = _x! + orbSize / 2;
                    _x = center < w / 2 ? 8.0 : (w - orbSize - 8).toDouble();
                  });
                },
                child: SizedBox(
                  width: orbSize,
                  height: orbSize,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      StreamBuilder<Duration>(
                        stream: audio.positionStream,
                        builder: (context, snapshot) {
                          _position = snapshot.data ?? _position;
                          return SizedBox.expand(
                            child: CircularProgressIndicator(
                              value: progress,
                              strokeWidth: 4,
                              strokeCap: StrokeCap.round,
                              backgroundColor:
                                  scheme.surfaceContainerHighest,
                              color: scheme.primary,
                            ),
                          );
                        },
                      ),
                      IgnorePointer(
                        child: Material(
                          color: scheme.surface.withValues(alpha: 0.95),
                          shape: const CircleBorder(),
                          elevation: 6,
                          child: SizedBox(
                            width: 46,
                            height: 46,
                            child: Icon(
                              playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              size: 28,
                              color: scheme.primary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
}
}
