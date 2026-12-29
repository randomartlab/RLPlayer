import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:audio_service/audio_service.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart' show debugPrint, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';

import 'src/models/work.dart';
import 'src/providers/audio_provider.dart';
import 'src/providers/download_provider.dart';
import 'src/providers/review_provider.dart';
import 'src/services/library_directory_watcher.dart';
import 'src/providers/library_provider.dart';
import 'src/providers/subtitle_library_provider.dart';
import 'src/providers/update_provider.dart';
import 'src/services/privacy_mode.dart';
import 'src/services/audio_motion_controller.dart';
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
import 'src/widgets/diagnostic_error_panel.dart';
import 'src/widgets/mini_player_visibility.dart';
import 'src/widgets/compact_playback_bar.dart';
import 'src/services/audio_player_service.dart';
import 'src/services/network_transport.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'src/services/screen_awake_service.dart';
import 'src/services/download_service.dart';
import 'src/services/history_service.dart';
import 'src/services/net_meta_service.dart';
import 'src/services/app_directories.dart';
import 'src/widgets/desktop_shortcuts.dart';
import 'src/utils/theme.dart';

/// KikoLocal —— KikoFlu 像素级复刻的本地播放安卓音乐播放器。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    AppLog.instance.capture(
      'Flutter',
      details.exception,
      details.stack,
      details:
          '${details.library ?? ''}\n${details.context?.toDescription() ?? ''}\n${details.informationCollector?.call().join('\n') ?? ''}',
    );
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    AppLog.instance.capture('Platform', error, stack);
    return true;
  };
  ErrorWidget.builder = (_) => const DiagnosticErrorPanel();

  // 把全项目散落的 debugPrint 接进应用内日志缓冲（kikoflu 同款做法）：
  // [Auth]/[Audio]/[Session]/[Review] 等既有标记日志无需改造就能在
  // 「应用内日志」页看到；logcat 通道保持不变。
  final consolePrint = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) {
    AppLog.instance.info('App', message ?? '');
    consolePrint(message, wrapWidth: wrapWidth);
  };

  // macOS 使用随应用内置的 libmpv，覆盖 FLAC/OGG/OPUS 等音声格式。
  // Android 继续使用现有 ExoPlayer 后端。
  if (Platform.isMacOS) {
    JustAudioMediaKit.ensureInitialized(
      macOS: true,
      android: false,
      linux: false,
      windows: false,
    );
    VideoPlayerMediaKit.ensureInitialized(
      macOS: true,
      android: false,
      iOS: false,
      linux: false,
      windows: false,
    );
  }
  // 播放后端：ExoPlayer（Android 默认）。
  // 实测 MuMu ARM64：音频实际在播（AudioTrack 已建），但平台位置事件不回调
  // → positionStream 冻结；已用 createPositionStream 本地外推修复（见 AudioPlayerProvider）。
  // media_kit 后端在该环境卡 idle，仅留 fork 备用（不启用）。

  // 常亮偏好要在播放内核建立前恢复（T-A07）：晚一步的话，首帧的 sync 会按
  // 默认值「关」下发，表现成「设置里开着，刚进 App 时屏幕不常亮」。
  await configureSystemNetwork();
  if (Platform.isMacOS) {
    JustAudioMediaKit.httpProxy = SystemNetworkOverrides.proxyHost.isEmpty
        ? null
        : 'http://${SystemNetworkOverrides.proxyHost}:${SystemNetworkOverrides.proxyPort}';
  }
  await PrivacyModeStore.instance.ready;
  await AudioMotionController.instance.init();
  await ScreenAwakeService.load();
  _downloadRoot = await AppDirectories.downloadRoot();
  await AppLog.instance.enableIncidentHistory(
    File(
      p.join(
        (await getApplicationSupportDirectory()).path,
        'diagnostics',
        'recent-errors.txt',
      ),
    ),
  );
  try {
    AppLog.instance.device = Map<String, Object?>.from(
      await const MethodChannel(
            'dev.rlplayer/storage',
          ).invokeMapMethod<String, Object?>('deviceDiagnostics') ??
          {},
    );
  } catch (_) {
    AppLog.instance.device = {
      'os': Platform.operatingSystem,
      'version': Platform.operatingSystemVersion,
    };
  }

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
  runApp(KikoLocalApp(handler: handler));
}

String _downloadRoot = '';

/// 全局播放器只跟踪 Navigator 的真实顶层路由。
final _routeObserver = MiniPlayerRouteObserver();

/// 根导航 key：悬浮层位于 MaterialApp.builder（Navigator 之上），
/// 直接 Navigator.of(builderContext) 找不到 Navigator——所有浮层跳转
/// 一律走该 key（2026-09-05 实机修复：此前点「播放器」无反应的根因）。
final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<ScaffoldMessengerState> rootMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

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
              ChangeNotifierProxyProvider2<
                MirrorProvider,
                LibraryProvider,
                OnlineProvider
              >(
                create: (context) => OnlineProvider(
                  mirror: context.read<MirrorProvider>(),
                  library: context.read<LibraryProvider>(),
                ),
                update: (context, mirror, library, online) => online!,
              ),
              ChangeNotifierProxyProvider2<
                MirrorProvider,
                LibraryProvider,
                ReviewProvider
              >(
                lazy: false,
                create: (context) => ReviewProvider(
                  context.read<MirrorProvider>(),
                  context.read<LibraryProvider>(),
                ),
                update: (context, mirror, library, previous) => previous!,
              ),
              // 完整下载在专用目录校验后定向入库；字幕沿用同一作品身份。
              // M11 网络元数据（依赖镜像 + 本地库 DB；DB 异步就绪后重建）。
              ProxyProvider2<MirrorProvider, LibraryProvider, NetMetaService>(
                create: (context) => NetMetaService(
                  mirror: context.read<MirrorProvider>(),
                  db: context.read<LibraryProvider>().database,
                  onUpdated: context.read<LibraryProvider>().reloadWorks,
                ),
                update: (context, mirror, library, previous) =>
                    library.database != null && previous?.db != library.database
                    ? NetMetaService(
                        mirror: mirror,
                        db: library.database,
                        onUpdated: library.reloadWorks,
                      )
                    : previous!,
              ),
              ChangeNotifierProxyProvider2<
                LibraryProvider,
                AudioPlayerProvider,
                PlaylistProvider
              >(
                create: (context) => PlaylistProvider(
                  library: context.read<LibraryProvider>(),
                  audio: context.read<AudioPlayerProvider>(),
                ),
                update: (context, library, audio, previous) => previous!,
              ),
              ChangeNotifierProxyProvider2<
                LibraryProvider,
                AudioPlayerProvider,
                DownloadProvider
              >(
                lazy: false,
                create: (context) {
                  final library = context.read<LibraryProvider>();
                  final service = DownloadService(downloadRoot: _downloadRoot);
                  service.onWorkReady = library.importDownloadedWork;
                  service.findLocalWorkId = library.localWorkIdAt;
                  final provider = DownloadProvider(service);
                  Future.microtask(provider.initialize);
                  return provider;
                },
                update: (context, library, audio, previous) {
                  previous!.service.setPlaybackActive(audio.isPlaying);
                  return previous;
                },
              ),
              // 字幕库（T-H10）：库连接与 sidecar 原料都用闭包现取——
              // LibraryProvider 的库是异步打开的，构造时取值会永久停在 null。
              ChangeNotifierProxyProvider<
                LibraryProvider,
                SubtitleLibraryProvider
              >(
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
            child: _LibraryFileWatch(
              child: _SubtitlePlaybackWire(
                child: Consumer<ThemeSettingsProvider>(
                  builder: (context, themeSettings, _) {
                    final settings = themeSettings.settings;
                    final useDynamic =
                        settings.colorSchemeType == ColorSchemeType.dynamic;

                    return _NetMetaBackfillScheduler(
                      child: MaterialApp(
                        navigatorKey: rootNavigatorKey,
                        scaffoldMessengerKey: rootMessengerKey,
                        navigatorObservers: [_routeObserver],
                        title: 'RLPlayer',
                        debugShowCheckedModeBanner: false,
                        // 全局字体缩放（用户设置，叠加系统缩放；上限 2.0 与 PRD §4.7 一致）。
                        builder: (context, child) {
                          final scale = context
                              .watch<UiSettingsProvider>()
                              .uiFontScale;
                          final mediaQuery = MediaQuery.of(context);
                          final scaled =
                              (mediaQuery.textScaler.scale(14) / 14) *
                              scale; // 系统缩放 × 用户缩放
                          return MediaQuery(
                            data: mediaQuery.copyWith(
                              textScaler: TextScaler.linear(
                                scaled.clamp(0.5, 2.0),
                              ),
                            ),
                            child: DesktopShortcuts(
                              navigatorKey: rootNavigatorKey,
                              child: _GlobalMiniPlayer(child: child!),
                            ),
                          );
                        },
                        theme: AppTheme.lightTheme(
                          useDynamic ? lightDynamic : null,
                          settings.colorSchemeType,
                          settings.accentFor(dark: false),
                        ),
                        darkTheme: AppTheme.darkTheme(
                          useDynamic ? darkDynamic : null,
                          settings.colorSchemeType,
                          settings.accentFor(dark: true),
                        ),
                        themeMode: settings.toThemeMode(),
                        home: _HistoryRecorder(
                          child: MetaWarmer(child: MainScreen()),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 本地库文件监视：前台每 4 秒轻量比对一次文件大小/修改时间，回到前台也查一次。
/// 只发现变化才触发增量重扫，不在平时读文件内容。
class _LibraryFileWatch extends StatefulWidget {
  const _LibraryFileWatch({required this.child});
  final Widget child;

  @override
  State<_LibraryFileWatch> createState() => _LibraryFileWatchState();
}

class _LibraryFileWatchState extends State<_LibraryFileWatch>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _foreground = true;
  LibraryDirectoryWatcher? _watcher;
  LibraryProvider? _library;
  List<String> _watchedRoots = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final library = context.read<LibraryProvider>();
      _library = library;
      library.addListener(_syncWatcherRoots);
      _watcher = LibraryDirectoryWatcher(
        onTouched: (paths) {
          if (!mounted || !_foreground) return;
          unawaited(library.rescanIfChanged(touchedPaths: paths));
        },
      );
      unawaited(
        library.ready.then((_) {
          if (!mounted) return;
          _syncWatcherRoots();
          unawaited(library.rescanIfChanged());
        }),
      );
      _timer = Timer.periodic(const Duration(seconds: 4), (_) {
        if (!mounted || !_foreground) return;
        unawaited(library.rescanIfChanged());
      });
    });
  }

  void _syncWatcherRoots() {
    final library = _library;
    final watcher = _watcher;
    if (library == null || watcher == null) return;
    final roots = library.roots;
    if (listEquals(roots, _watchedRoots)) return;
    _watchedRoots = List<String>.from(roots);
    watcher.watchAll(_foreground ? roots : const []);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && mounted) {
      _syncWatcherRoots();
      unawaited(context.read<LibraryProvider>().rescanIfChanged());
    } else {
      _watcher?.watchAll(const []);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _watcher?.dispose();
    _library?.removeListener(_syncWatcherRoots);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _SubtitlePlaybackWire extends StatefulWidget {
  const _SubtitlePlaybackWire({required this.child});
  final Widget child;

  @override
  State<_SubtitlePlaybackWire> createState() => _SubtitlePlaybackWireState();
}

class _SubtitlePlaybackWireState extends State<_SubtitlePlaybackWire> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final library = context.read<SubtitleLibraryProvider>();
      context.read<AudioPlayerProvider>().attachSubtitleLibrary(library);
      context.read<OnlineProvider>().attachSubtitles(library);
      unawaited(library.ensureLoaded());
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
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
        track,
        position.inMilliseconds,
        audio.duration?.inMilliseconds ?? 0,
      );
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
      svc.record(
        track,
        audio.handler.player.position.inMilliseconds,
        audio.duration?.inMilliseconds ?? 0,
      );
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
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF146683),
      ),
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
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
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
            final w = lib.works.where((x) => x.rjCode == rj).firstOrNull;
            return w != null && w.coverSource == CoverSource.placeholder;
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
                .where(
                  (rj) => !existing.contains(rj) || _needsCover(library, rj),
                )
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

class _GlobalMiniPlayer extends StatelessWidget {
  const _GlobalMiniPlayer({required this.child});

  final Widget child;

  void _openPlayer(BuildContext context) {
    final navigator = rootNavigatorKey.currentState;
    if (navigator != null) AudioPlayerScreen.open(navigator, context: context);
  }

  @override
  Widget build(BuildContext context) {
    final audio = context.watch<AudioPlayerProvider>();
    final track = audio.currentTrack;
    final glass = context.watch<UiSettingsProvider>().useLiquidGlass;
    final title = track == null
        ? ''
        : context.watch<PrivacyModeStore>().current.titleOverride() ??
              track.title;
    return PlaybackBarHost(
      routes: _routeObserver,
      hasTrack: track != null,
      rootLiquidGlass: glass,
      title: title,
      playing: audio.isPlaying,
      onOpen: () => _openPlayer(context),
      onToggle: () => audio.isPlaying ? audio.pause() : audio.play(),
      onNext: audio.skipToNext,
      progressIndicator: StreamBuilder<Duration>(
        stream: audio.positionStream,
        builder: (context, snapshot) {
          final duration = audio.duration?.inMilliseconds ?? 0;
          return LinearProgressIndicator(
            value: duration <= 0
                ? 0
                : ((snapshot.data?.inMilliseconds ?? 0) / duration).clamp(
                    0.0,
                    1.0,
                  ),
            minHeight: 2,
            backgroundColor: Colors.transparent,
          );
        },
      ),
      child: child,
    );
  }
}
