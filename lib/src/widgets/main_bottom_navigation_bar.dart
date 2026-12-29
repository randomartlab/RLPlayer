import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../providers/ui_settings_provider.dart' show GlassBlurMode;
import '../utils/ui_tokens.dart';

const _glassBorderWidth = 0.8;
const _glassContentPadding = EdgeInsets.symmetric(
  horizontal: UiSpacing.xSmall,
  vertical: UiSpacing.small,
);

/// 底部导航栏（KikoFlu `main_bottom_navigation_bar.dart` Android 版移植）。
///
/// - 经典模式：Material NavigationBar，导航内容高度实测（PRD §3.2），
///   系统底部 inset 由 NavigationBar 自行消费一次；
/// - 液态玻璃模式：胶囊形（PRD §3.3：填充 surfaceContainer 半透明、
///   边框 outlineVariant、sigma 6/10 × intensity、对比度不足/高对比/
///   零强度回退不透明底色并跳过滤镜），SafeArea 只在此消费一次。
///
/// [contentHeightFor] 不含安全区，由主框架与全局播放条按同一可用宽度计算。
class MainBottomNavigationBar extends StatelessWidget {
  const MainBottomNavigationBar({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.destinations,
    this.miniPlayer = const SizedBox.shrink(),
    this.liquidGlass = false,
    this.glassIntensity = 0.4,
    this.glassBlurMode = GlassBlurMode.clear,
    this.availableWidth,
  });

  static const double navigationBarHeight = 60;
  static const double glassHorizontalPadding = 12;
  static const double glassVerticalPadding = 6;

  /// 002/003 统一入口数据源：在线、本地库、搜索、我的（一处定义）。
  static const List<({IconData icon, IconData selectedIcon, String label})>
  destinationSpecs = [
    (icon: Icons.public_outlined, selectedIcon: Icons.public, label: '在线'),
    (
      icon: Icons.library_music_outlined,
      selectedIcon: Icons.library_music,
      label: '本地库',
    ),
    (icon: Icons.search, selectedIcon: Icons.search, label: '搜索'),
    (icon: Icons.person_outline, selectedIcon: Icons.person, label: '我的'),
  ];

  /// 构建导航 destinations；[decorate] 允许调用点给图标加角标等修饰
  /// （我的页更新红点），数据本身不在此重复。
  static List<NavigationDestination> buildDestinations([
    Widget? Function(int index, Widget icon)? decorate,
  ]) {
    return [
      for (final (index, spec) in destinationSpecs.indexed)
        NavigationDestination(
          icon: decorate?.call(index, Icon(spec.icon)) ?? Icon(spec.icon),
          selectedIcon:
              decorate?.call(index, Icon(spec.selectedIcon)) ??
              Icon(spec.selectedIcon),
          label: spec.label,
        ),
    ];
  }

  /// 导航内容的非系统高度（不含底部安全区 inset）。
  ///
  /// 栏高按最高标签实测（TextPainter，实际每项安全宽度、最多两行、
  /// 有效字号随 textScaler），大字窄屏允许两行。
  static double contentHeightFor(
    BuildContext context, {
    required bool liquidGlass,
    List<NavigationDestination>? destinations,
    double miniPlayerHeight = 0,
    double? availableWidth,
  }) {
    final items = destinations ?? buildDestinations();
    final labelHeight = _maxLabelHeight(
      context,
      items,
      liquidGlass,
      availableWidth ??
          MediaQuery.sizeOf(context).width -
              (liquidGlass ? MediaQuery.paddingOf(context).horizontal : 0),
    );
    if (!liquidGlass) {
      // NavigationBar：图标 + 间距 + 标签 + 上下留白，不低于 60。
      final bar = math.max(
        navigationBarHeight,
        UiIconSize.large + UiSpacing.small + labelHeight + 24,
      );
      return bar + miniPlayerHeight;
    }
    final bar = math.max(
      56,
      UiIconSize.large +
          UiSpacing.xSmall +
          labelHeight +
          _glassContentPadding.vertical +
          2 * _glassBorderWidth,
    );
    return 2 * glassVerticalPadding + bar + miniPlayerHeight;
  }

  /// 最高标签在真实槽位宽度内的两行实测高度。
  static double _maxLabelHeight(
    BuildContext context,
    List<NavigationDestination> destinations,
    bool glass,
    double width,
  ) {
    if (destinations.isEmpty || width <= 0) return 0;
    // 用标签实际可用宽度，含胶囊边框与槽内留白，避免换行时低估栏高。
    final capsuleInset = glass
        ? 2 * (glassHorizontalPadding + _glassBorderWidth)
        : 0;
    final labelWidth =
        (width - capsuleInset) / destinations.length -
        (glass ? _glassContentPadding.horizontal : 0);
    final scaler = MediaQuery.textScalerOf(context);
    final styles = [
      _GlassNavItem.labelStyle(context, selected: false),
      _GlassNavItem.labelStyle(context, selected: true),
    ];
    var maxH = 0.0;
    for (final dest in destinations) {
      for (final style in styles) {
        final painter = TextPainter(
          text: TextSpan(text: dest.label, style: style),
          textDirection: Directionality.of(context),
          // 实际 locale 参与断行测量（ measurable 的 CJK/西文差异）。
          locale: Localizations.localeOf(context),
          maxLines: 2,
        )..textScaler = scaler;
        painter.layout(maxWidth: math.max(labelWidth, 0));
        maxH = math.max(maxH, painter.height);
        painter.dispose();
      }
    }
    return maxH;
  }

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<NavigationDestination> destinations;
  final Widget miniPlayer;
  final bool liquidGlass;
  final double glassIntensity;
  final GlassBlurMode glassBlurMode;
  final double? availableWidth;

  @override
  Widget build(BuildContext context) {
    if (liquidGlass) {
      return _LiquidGlassBottomNavigation(
        selectedIndex: selectedIndex,
        onDestinationSelected: onDestinationSelected,
        destinations: destinations,
        miniPlayer: miniPlayer,
        glassIntensity: glassIntensity,
        glassBlurMode: glassBlurMode,
        availableWidth: availableWidth,
      );
    }

    // 经典：两套导航均显示全部四个入口（003 V05）。
    final height = contentHeightFor(
      context,
      liquidGlass: false,
      destinations: destinations,
      availableWidth: availableWidth,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        miniPlayer,
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: Theme.of(
                  context,
                ).colorScheme.outlineVariant.withValues(alpha: 0.6),
              ),
            ),
          ),
          child: NavigationBar(
            height: height,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
            selectedIndex: selectedIndex,
            onDestinationSelected: onDestinationSelected,
            destinations: destinations,
          ),
        ),
      ],
    );
  }
}

class _LiquidGlassBottomNavigation extends StatelessWidget {
  const _LiquidGlassBottomNavigation({
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.destinations,
    required this.miniPlayer,
    required this.glassIntensity,
    required this.glassBlurMode,
    this.availableWidth,
  });

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<NavigationDestination> destinations;
  final Widget miniPlayer;
  final double glassIntensity;
  final GlassBlurMode glassBlurMode;
  final double? availableWidth;

  /// 是否在最坏底色上都达到 4.5:1。
  static bool _passes(Color text, List<Color> fills) =>
      fills.every((fill) => _contrastRatio(text, fill) >= 4.5);

  static double _relativeLuminance(Color c) {
    double channel(double v) => v <= 0.03928
        ? v / 12.92
        : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * channel(c.r) +
        0.7152 * channel(c.g) +
        0.0722 * channel(c.b);
  }

  static double _contrastRatio(Color a, Color b) {
    final l1 = _relativeLuminance(a);
    final l2 = _relativeLuminance(b);
    final lighter = math.max(l1, l2);
    final darker = math.min(l1, l2);
    return (lighter + 0.05) / (darker + 0.05);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final intensity = glassIntensity.clamp(0.0, 1.0);

    // 强度越高玻璃越实：半透明度按 intensity 从 0.6 → 0.92 提升。
    const maxOpacity = 0.92;
    final fillOpacity = 0.6 + (maxOpacity - 0.6) * intensity;
    final sigmaMultiplier = glassBlurMode == GlassBlurMode.hazy ? 10.0 : 6.0;
    final sigma = sigmaMultiplier * intensity;

    final fillCandidate = scheme.surfaceContainer.withValues(
      alpha: fillOpacity,
    );
    // 保守最坏底色：白/黑两种极端底色上的合成结果。
    final worstFills = [
      Color.alphaBlend(fillCandidate, Colors.white),
      Color.alphaBlend(fillCandidate, Colors.black),
    ];
    final highContrast = MediaQuery.highContrastOf(context);
    // 选中着色层（primary 12%）会叠在填充上，选中文本按
    // 填充+着色合成后的最坏底色校验。
    final tintedFills = [
      for (final worst in worstFills)
        Color.alphaBlend(scheme.primary.withValues(alpha: 0.12), worst),
    ];
    // 首选配对角色；primary/onSurfaceVariant 在最坏底色上不足 4.5:1 时
    // 回退 onSurface（不透明填充时同样按配对校验）。
    var normalText = _passes(scheme.onSurfaceVariant, worstFills)
        ? scheme.onSurfaceVariant
        : scheme.onSurface;
    var selectedText = _passes(scheme.primary, tintedFills)
        ? scheme.primary
        : scheme.onSurface;
    // 强度为零、系统高对比或文字对比不足时整体回退不透明。
    var translucent =
        intensity > 0 &&
        !highContrast &&
        _passes(normalText, worstFills) &&
        _passes(selectedText, tintedFills);
    if (!translucent) {
      final opaqueFill = scheme.surfaceContainer;
      normalText = _passes(scheme.onSurfaceVariant, [opaqueFill])
          ? scheme.onSurfaceVariant
          : scheme.onSurface;
      selectedText = _passes(scheme.primary, [opaqueFill])
          ? scheme.primary
          : scheme.onSurface;
    }
    final fill = translucent ? fillCandidate : scheme.surfaceContainer;
    final borderColor = scheme.outlineVariant;

    // contentHeightFor 已含玻璃上下 padding；容器只用胶囊内容高，
    // 外层 Padding 只消费一次，保证与全局悬浮层高度完全一致。
    final barHeight =
        MainBottomNavigationBar.contentHeightFor(
          context,
          liquidGlass: true,
          destinations: destinations,
          availableWidth: availableWidth,
        ) -
        2 * MainBottomNavigationBar.glassVerticalPadding;

    final content = Container(
      height: barHeight,
      decoration: BoxDecoration(
        color: fill,
        border: Border.all(width: _glassBorderWidth, color: borderColor),
        borderRadius: BorderRadius.circular(UiRadii.capsule),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Row(
          children: [
            for (var index = 0; index < destinations.length; index++)
              Expanded(
                child: _GlassNavItem(
                  destination: destinations[index],
                  selected: index == selectedIndex,
                  onTap: () => onDestinationSelected(index),
                  normalColor: normalText,
                  selectedColor: selectedText,
                ),
              ),
          ],
        ),
      ),
    );
    // 不透明回退时不分配滤镜。
    final bar = ClipRRect(
      borderRadius: BorderRadius.circular(UiRadii.capsule),
      child: translucent
          ? BackdropFilter(
              filter: ui.ImageFilter.blur(
                sigmaX: sigma,
                sigmaY: sigma,
                tileMode: TileMode.mirror,
              ),
              child: content,
            )
          : content,
    );

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.only(
          left: MainBottomNavigationBar.glassHorizontalPadding,
          right: MainBottomNavigationBar.glassHorizontalPadding,
          top: MainBottomNavigationBar.glassVerticalPadding,
          bottom: MainBottomNavigationBar.glassVerticalPadding,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedSize(
              duration: UiMotion.primary,
              curve: UiMotion.entryCurve,
              alignment: Alignment.bottomCenter,
              child: miniPlayer,
            ),
            bar,
          ],
        ),
      ),
    );
  }
}

class _GlassNavItem extends StatelessWidget {
  const _GlassNavItem({
    required this.destination,
    required this.selected,
    required this.onTap,
    required this.normalColor,
    required this.selectedColor,
  });

  final NavigationDestination destination;
  final bool selected;
  final VoidCallback onTap;
  final Color normalColor;
  final Color selectedColor;

  /// 标签文字样式：统一取 ThemeData（labelMedium = 12），不再另写
  /// 第二份字号；选中加粗由 copyWith(weight) 完成。
  static TextStyle labelStyle(BuildContext context, {required bool selected}) {
    final base =
        Theme.of(context).textTheme.labelMedium ??
        const TextStyle(fontSize: 12);
    return selected ? base.copyWith(fontWeight: FontWeight.w700) : base;
  }

  @override
  Widget build(BuildContext context) {
    final color = selected ? selectedColor : normalColor;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final tint = Theme.of(context).colorScheme.primary;

    return Semantics(
      // 单一语义节点：label + selected + 激活操作都在这一层。
      button: true,
      selected: selected,
      label: destination.label,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(UiRadii.capsule),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 只内缩选中底色，不缩小整个槽位的触达范围。
            Positioned.fill(
              left: UiSpacing.xSmall,
              top: UiSpacing.xSmall,
              right: UiSpacing.xSmall,
              bottom: UiSpacing.xSmall,
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: reduce ? Duration.zero : UiMotion.fast,
                  curve: UiMotion.entryCurve,
                  decoration: ShapeDecoration(
                    color: tint.withValues(alpha: selected ? 0.12 : 0),
                    shape: const StadiumBorder(),
                  ),
                ),
              ),
            ),
            Padding(
              padding: _glassContentPadding,
              child: Column(
                children: [
                  SizedBox(
                    height: UiIconSize.large,
                    child: Center(
                      child: IconTheme.merge(
                        data: IconThemeData(
                          color: color,
                          size: UiIconSize.large,
                        ),
                        child: selected
                            ? destination.selectedIcon ?? destination.icon
                            : destination.icon,
                      ),
                    ),
                  ),
                  const SizedBox(height: UiSpacing.xSmall),
                  Expanded(
                    child: Center(
                      child: Text(
                        destination.label,
                        style: labelStyle(
                          context,
                          selected: selected,
                        ).copyWith(color: color),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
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
}
