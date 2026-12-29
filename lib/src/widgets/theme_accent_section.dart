import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../providers/theme_mode.dart';
import '../providers/theme_provider.dart';
import '../utils/theme.dart';

/// 设置页「强调色」区：Telegram 风格整套色板的入口。
///
/// - 单色模式：一个色板，点一下全局生效。
/// - 双色模式：亮色/暗色各一个色板。
/// - 每个色板尾部有「+」自选颜色（HSV 滑杆 + 六位十六进制输入）。
/// - 经典主题收在折叠项里，选了以后色板区提示当前是经典主题。
class ThemeAccentSection extends StatelessWidget {
  const ThemeAccentSection({super.key});

  bool _systemDark(BuildContext context) =>
      MediaQuery.platformBrightnessOf(context) == Brightness.dark;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<ThemeSettingsProvider>();
    final settings = provider.settings;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final darkPreview = settings.themeMode == AppThemeMode.dark ||
        (settings.themeMode == AppThemeMode.system && _systemDark(context));
    final accentBased = settings.colorSchemeType.usesAccentPalette;
    final separate = settings.useSeparateAccent;

    Widget palette({required bool dark, required int? selected}) {
      final accent = selected ?? (dark ? 0xFF3390EC : 0xFF3390EC);
      final preview = AppTheme.buildAccentScheme(
        accent,
        dark ? Brightness.dark : Brightness.light,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final entry in tgAccentColors.entries)
                _Swatch(
                  color: entry.value,
                  selected: accentBased && selected == entry.value,
                  label: _accentName(entry.key),
                  onTap: () => provider.setAccentColor(entry.value, dark: dark),
                ),
              _CustomSwatch(
                selected:
                    accentBased &&
                    settings.colorSchemeType == ColorSchemeType.custom &&
                    selected != null &&
                    !tgAccentColors.containsValue(selected),
                onTap: () => _pickCustom(context, provider, dark, accent),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _PreviewCard(scheme: preview),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.palette_outlined,
                size: 20,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Text('主题配色', style: text.titleSmall),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            accentBased
                ? '选一个强调色，界面底色、按钮与选中态整套跟着变。'
                : settings.colorSchemeType == ColorSchemeType.dynamic
                ? '当前是「动态取色」（跟随系统壁纸）。点下面任一色块可切换到色板主题。'
                : '当前是经典主题「${_classicName(settings.colorSchemeType)}」。点下面任一色块可切换到色板主题。',
            style: text.bodySmall,
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('亮色与暗色使用不同强调色'),
            value: separate,
            onChanged: provider.setUseSeparateAccent,
          ),
          if (!separate) ...[
            const SizedBox(height: 4),
            Text('强调色', style: text.labelLarge),
            const SizedBox(height: 8),
            palette(
              dark: darkPreview,
              selected: settings.accentFor(dark: darkPreview),
            ),
          ] else ...[
            const SizedBox(height: 4),
            Text('亮色强调色', style: text.labelLarge),
            const SizedBox(height: 8),
            palette(dark: false, selected: settings.accentFor(dark: false)),
            const SizedBox(height: 16),
            Text('暗色强调色', style: text.labelLarge),
            const SizedBox(height: 8),
            palette(dark: true, selected: settings.accentFor(dark: true)),
          ],
          const SizedBox(height: 8),
          Theme(
            data: Theme.of(
              context,
            ).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              title: Text('经典主题', style: text.titleSmall),
              subtitle: Text(
                '原来的手写配色方案；动态取色也在里面',
                style: text.bodySmall,
              ),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final type in ColorSchemeType.values)
                        if (!type.usesAccentPalette)
                          ChoiceChip(
                            label: Text(_classicName(type)),
                            selected: settings.colorSchemeType == type,
                            onSelected: (_) =>
                                provider.setColorSchemeType(type),
                          ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickCustom(
    BuildContext context,
    ThemeSettingsProvider provider,
    bool dark,
    int initial,
  ) async {
    final picked = await showDialog<int>(
      context: context,
      builder: (dialogContext) =>
          _ColorPickerDialog(initial: Color(initial), dark: dark),
    );
    if (picked == null) return;
    await provider.setAccentColor(picked, dark: dark);
  }

  static String _accentName(ColorSchemeType type) {
    switch (type) {
      case ColorSchemeType.tgBlue:
        return 'Telegram 蓝';
      case ColorSchemeType.tgPurple:
        return 'Telegram 紫';
      case ColorSchemeType.tgGreen:
        return '绿色';
      case ColorSchemeType.tgOrange:
        return '橙色';
      case ColorSchemeType.tgRed:
        return '红色';
      case ColorSchemeType.tgPink:
        return '粉色';
      case ColorSchemeType.tgTeal:
        return '青色';
      case ColorSchemeType.tgAmber:
        return '琥珀黄';
      case ColorSchemeType.tgIndigo:
        return '靛蓝';
      case ColorSchemeType.tgDeepPurple:
        return '深紫';
      default:
        return '强调色';
    }
  }

  static String _classicName(ColorSchemeType type) {
    switch (type) {
      case ColorSchemeType.oceanBlue:
        return '海洋蓝';
      case ColorSchemeType.forestGreen:
        return '森林绿';
      case ColorSchemeType.sunsetOrange:
        return '日落橙';
      case ColorSchemeType.lavenderPurple:
        return '薰衣草紫';
      case ColorSchemeType.sakuraPink:
        return '樱花粉';
      case ColorSchemeType.inkBlack:
        return '墨玉黑';
      case ColorSchemeType.roseGold:
        return '玫瑰金';
      case ColorSchemeType.tealMint:
        return '青碧薄荷';
      case ColorSchemeType.amberHoney:
        return '琥珀蜜黄';
      case ColorSchemeType.deepSpace:
        return '深空紫夜';
      case ColorSchemeType.dynamic:
        return '动态取色（Android 12+）';
      default:
        return _accentName(type);
    }
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.color,
    required this.selected,
    required this.label,
    required this.onTap,
  });

  final int color;
  final bool selected;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final swatch = Color(color);
    final onColor = swatch.computeLuminance() > 0.45
        ? const Color(0xFF0F1419)
        : Colors.white;
    return Semantics(
      label: label,
      selected: selected,
      button: true,
      child: Tooltip(
        message: label,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: swatch,
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? scheme.onSurface : scheme.outlineVariant,
                width: selected ? 2.5 : 1,
              ),
            ),
            child: selected
                ? Icon(Icons.check, size: 22, color: onColor)
                : null,
          ),
        ),
      ),
    );
  }
}

class _CustomSwatch extends StatelessWidget {
  const _CustomSwatch({required this.selected, required this.onTap});

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: '自选颜色',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant,
              width: selected ? 2.5 : 1,
            ),
            gradient: const SweepGradient(
              colors: [
                Color(0xFFFF0000),
                Color(0xFFFFFF00),
                Color(0xFF00FF00),
                Color(0xFF00FFFF),
                Color(0xFF0000FF),
                Color(0xFFFF00FF),
                Color(0xFFFF0000),
              ],
            ),
          ),
          child: Center(
            child: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.surface,
              ),
              child: Icon(Icons.add, size: 16, color: scheme.onSurface),
            ),
          ),
        ),
      ),
    );
  }
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: scheme.primary,
                child: Icon(
                  Icons.music_note,
                  size: 18,
                  color: scheme.onPrimary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '预览',
                      style: TextStyle(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '次要文字与分隔线',
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              Text(
                '已选中',
                style: TextStyle(color: scheme.primary, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              FilledButton(
                onPressed: () {},
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.primary,
                  foregroundColor: scheme.onPrimary,
                ),
                child: const Text('主按钮'),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '选中条目',
                  style: TextStyle(
                    color: scheme.onPrimaryContainer,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '底栏',
                  style: TextStyle(color: scheme.onSurface, fontSize: 12),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ColorPickerDialog extends StatefulWidget {
  const _ColorPickerDialog({required this.initial, required this.dark});

  final Color initial;
  final bool dark;

  @override
  State<_ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  late HSVColor _hsv;
  late TextEditingController _hex;
  String? _hexError;

  @override
  void initState() {
    super.initState();
    _hsv = HSVColor.fromColor(widget.initial);
    _hex = TextEditingController(text: _hexOf(_hsv.toColor()));
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  static String _hexOf(Color c) {
    final argb = c.toARGB32() & 0xFFFFFFFF;
    return (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
  }

  void _syncHex() {
    _hex.text = _hexOf(_hsv.toColor());
    _hexError = null;
  }

  void _applyHex(String raw) {
    final cleaned = raw.replaceAll('#', '').trim();
    if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(cleaned)) {
      setState(() => _hexError = '请输入 6 位十六进制，如 3390EC');
      return;
    }
    final rgb = int.parse(cleaned, radix: 16);
    setState(() {
      _hsv = HSVColor.fromColor(Color(0xFF000000 | rgb));
      _hexError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final preview = _hsv.toColor();
    final scheme = AppTheme.buildAccentScheme(
      preview.toARGB32(),
      widget.dark ? Brightness.dark : Brightness.light,
    );
    return AlertDialog(
      scrollable: true,
      title: Text(widget.dark ? '自选暗色强调色' : '自选亮色强调色'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: preview,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _hex,
                  maxLength: 7,
                  textCapitalization: TextCapitalization.characters,
                  decoration: InputDecoration(
                    labelText: '十六进制（#RRGGBB）',
                    counterText: '',
                    hintText: '例如 3390EC',
                    errorText: _hexError,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(
                      RegExp(r'[0-9a-fA-F#]'),
                    ),
                  ],
                  onSubmitted: _applyHex,
                  onChanged: _applyHex,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text('色相', style: Theme.of(context).textTheme.bodySmall),
          Slider(
            value: _hsv.hue,
            min: 0,
            max: 360,
            onChanged: (v) => setState(() {
              _hsv = _hsv.withHue(v % 360);
              _syncHex();
            }),
          ),
          Text('饱和度', style: Theme.of(context).textTheme.bodySmall),
          Slider(
            value: _hsv.saturation,
            onChanged: (v) => setState(() {
              _hsv = _hsv.withSaturation(v);
              _syncHex();
            }),
          ),
          Text('明度', style: Theme.of(context).textTheme.bodySmall),
          Slider(
            value: _hsv.value,
            onChanged: (v) => setState(() {
              _hsv = _hsv.withValue(v);
              _syncHex();
            }),
          ),
          const SizedBox(height: 8),
          Text('效果预览', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Row(
              children: [
                FilledButton(
                  onPressed: () {},
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.primary,
                    foregroundColor: scheme.onPrimary,
                  ),
                  child: const Text('主按钮'),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '正文与底色',
                    style: TextStyle(color: scheme.onSurface),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  '强调',
                  style: TextStyle(color: scheme.primary, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () async {
            final picked = _hsv.toColor().toARGB32();
            Navigator.of(context).pop(picked);
          },
          child: const Text('确定'),
        ),
      ],
    );
  }
}
