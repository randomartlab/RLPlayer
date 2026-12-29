import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'dart:async';
import 'dart:io';
import '../services/desktop_navigation.dart';

import '../providers/ui_settings_provider.dart';
import '../providers/update_provider.dart';
import '../utils/adaptive_viewport.dart';
import '../widgets/main_bottom_navigation_bar.dart';
import '../widgets/compact_playback_bar.dart';
import 'my_screen.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'works_screen.dart';

/// 主框架：四个主入口（在线 / 本地库 / 搜索 / 我的）。
///
/// 四个 Tab 保持挂载。窗口宽度决定底栏或侧栏；播放条仍由根部管理。
class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int _currentIndex = 0;

  // 使用 PageStorageBucket 来保存页面状态（滚动位置等）。
  final PageStorageBucket _bucket = PageStorageBucket();

  late final List<Widget> _screens;
  StreamSubscription<int>? _tabCommands;

  @override
  void initState() {
    super.initState();
    if (Platform.isMacOS) {
      _tabCommands = DesktopNavigation.tabs.listen(_switchTab);
    }
    _screens = [
      const WorksScreen(key: PageStorageKey('online_home'), online: true),
      const WorksScreen(key: PageStorageKey('local_library')),
      const SearchScreen(key: PageStorageKey('search_screen')),
      MyScreen(
        key: const PageStorageKey('my_screen'),
        onOpenSettings: () => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
        onOpenLocal: () => _goTab(1),
      ),
    ];
    // 静默检查新版（T-D06）：等一帧再取 provider —— initState 时树还没建完。
    // 失败在 provider 内部静默处理，不弹任何东西。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(context.read<UpdateProvider>().checkSilently());
    });
  }

  @override
  void dispose() {
    _tabCommands?.cancel();
    super.dispose();
  }

  /// 入口数据统一来自 MainBottomNavigationBar.destinationSpecs（003），
  /// 这里只叠加"我的"更新角标。
  List<NavigationDestination> _buildDestinations(BuildContext context) {
    return MainBottomNavigationBar.buildDestinations((index, icon) {
      if (index != 3) return icon;
      return _updateBadge(context, icon);
    });
  }

  /// 有新版才包红点，没新版返回原图标（不给每个图标都套一层 Badge）。
  Widget _updateBadge(BuildContext context, Widget icon) {
    if (!context.watch<UpdateProvider>().hasUpdate) return icon;
    return Badge(
      backgroundColor: Theme.of(context).colorScheme.error,
      smallSize: 7,
      child: icon,
    );
  }

  void _handleDestinationSelected(int index) {
    _switchTab(index);
  }

  /// 供子页（如我的页齿轮）切到指定主 Tab（2026-09-03）。
  void _goTab(int index) => _switchTab(index);

  void _switchTab(int index) {
    if (_currentIndex == index) return;
    setState(() => _currentIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    final ui = context.watch<UiSettingsProvider>();
    final destinations = _buildDestinations(context);
    final media = MediaQuery.of(context);
    final clearance = PlaybackBarHost.rootClearanceOf(context);
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          final viewport = AdaptiveViewport.resolve(size, media);
          final rail = viewport.rail;
          final region = viewport.region;
          final navHeight = rail == null
              ? MainBottomNavigationBar.contentHeightFor(
                  context,
                  liquidGlass: ui.useLiquidGlass,
                  destinations: destinations,
                  availableWidth: region.width,
                )
              : 0.0;
          final keyboardTop = size.height - media.viewInsets.bottom;
          Rect visibleBody(Rect rect) => Rect.fromLTRB(
            rect.left,
            rect.top,
            rect.right,
            (rect.bottom - navHeight - clearance).clamp(
              rect.top,
              keyboardTop.clamp(rect.top, rect.bottom),
            ),
          );
          final active = _currentIndex;
          return MediaQuery(
            data: media
                .removePadding(
                  removeLeft: true,
                  removeTop: true,
                  removeRight: true,
                  removeBottom: true,
                )
                .removeViewInsets(removeBottom: true),
            child: Stack(
              children: [
                for (var i = 0; i < _screens.length; i++)
                  Positioned.fromRect(
                    key: ValueKey(i),
                    rect: visibleBody(
                      i < 2 ? viewport.browseBounds : viewport.single,
                    ),
                    child: TickerMode(
                      enabled: i == active,
                      child: ExcludeFocus(
                        excluding: i != active,
                        child: Offstage(
                          offstage: i != active,
                          child: HeroMode(
                            enabled: i == active,
                            child: PageStorage(
                              bucket: _bucket,
                              child: i < 2
                                  ? BrowseViewportScope(
                                      viewport: viewport,
                                      active: i == active,
                                      child: _screens[i],
                                    )
                                  : _screens[i],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (rail != null && rail.width > 1)
                  Positioned.fromRect(
                    rect: rail,
                    child: ClipRect(
                      child: Row(
                        children: [
                          Expanded(
                            child: NavigationRail(
                              minWidth: AdaptiveViewport.railWidth,
                              scrollable: true,
                              selectedIndex: active,
                              onDestinationSelected: _handleDestinationSelected,
                              labelType: NavigationRailLabelType.selected,
                              destinations: [
                                for (final dest in destinations)
                                  NavigationRailDestination(
                                    icon: dest.icon,
                                    selectedIcon: dest.selectedIcon,
                                    label: Text(
                                      dest.label,
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const VerticalDivider(thickness: 1, width: 1),
                        ],
                      ),
                    ),
                  )
                else if (rail == null)
                  Positioned(
                    left: region.left,
                    right: size.width - region.right,
                    bottom: size.height - region.bottom,
                    child: ClipRect(
                      child: MainBottomNavigationBar(
                        selectedIndex: active,
                        onDestinationSelected: _handleDestinationSelected,
                        destinations: destinations,
                        liquidGlass: ui.useLiquidGlass,
                        glassIntensity: ui.glassIntensity,
                        glassBlurMode: ui.glassBlurMode,
                        miniPlayer: const SizedBox.shrink(),
                        availableWidth: region.width,
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
