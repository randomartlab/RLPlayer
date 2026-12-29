import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../utils/interaction.dart';

/// 长按复制：给任意文本加"长按复制 + 震动与文字回执"（T-D07）。
///
/// 用在详情页标题/社团/CV/RJ 号与文件树文件名上（对齐 KikoFlu 的
/// `work_detail_screen.dart:170-179,473-483`、`file_tree_view.dart:180-186`）。
/// 做成 widget 而不是各处手写 GestureDetector：手写会漏"长按该不该吃点击"
/// "要不要 HapticFeedback"，三处三种写法。
class CopyableText extends StatelessWidget {
  const CopyableText(
    this.text, {
    super.key,
    this.style,
    this.copyValue,
    this.maxLines,
    this.overflow,
    this.selectable = true,
  });

  final String text;
  final TextStyle? style;

  /// 实际复制的内容（默认复制显示文本）。
  ///
  /// 详情页的 CV/标签会显示译文，复制要的是**原文**，所以两者分开。
  final String? copyValue;

  final int? maxLines;
  final TextOverflow? overflow;

  /// 长按是**叠加**而不是替换：关掉 selectable 会让原本能选中的文本
  /// 选不动，等于用一个新交互吃掉旧能力。
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    // selectable 是 Text 上没有的参数：要可选中得换 SelectableText。
    // 关掉时用普通 Text，长按手势才不会被文本选择抢走（AppBar 标题处
    // 就是这种场景，选中态反而让长按复制点不到）。
    final child = selectable
        ? SelectableText(text, style: style, maxLines: maxLines)
        : Text(
            text,
            style: style,
            maxLines: maxLines,
            overflow: overflow ?? TextOverflow.ellipsis,
          );
    return GestureDetector(
      behavior: HitTestBehavior.deferToChild,
      onLongPress: () => _copy(context),
      child: child,
    );
  }

  Future<void> _copy(BuildContext context) async {
    final value = copyValue ?? text;
    final ok = await copyText(value);
    if (!ok) {
      if (context.mounted) {
        _show(context, '没有可复制的内容');
      }
      return;
    }
    // 震动先于 SnackBar：用户盯着的是被长按的那行，回执要立刻给到。
    await HapticFeedback.lightImpact();
    if (!context.mounted) return;
    _show(context, '已复制 $value');
  }

  void _show(BuildContext context, String message) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(message, maxLines: 2, overflow: TextOverflow.ellipsis),
        duration: const Duration(seconds: 2),
      ),
    );
  }
}
