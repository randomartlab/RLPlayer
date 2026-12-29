import 'dart:async';

import 'package:flutter/material.dart';

import '../utils/ui_tokens.dart';

/// 响应式弹窗策略（T-D08）：同一交互横屏走 Dialog、竖屏走 BottomSheet。
///
/// 对齐 KikoFlu `widgets/responsive_dialog.dart`。竖屏 BottomSheet 够大
/// 好按；横屏时屏幕矮，底部抽屉会盖住半屏内容且手指要够到屏幕下缘，
/// 居中对话框才顺手。
///
/// 判据用**宽高比**而不是 orientation：折叠屏/平板竖屏但很宽时，
/// 底部抽屉反而合适；手机横屏矮窄时才必须换 Dialog。
enum SheetPlacement { bottomSheet, dialog }

SheetPlacement placementFor(Size size, {double threshold = 1.0}) {
  if (size.height <= 0) return SheetPlacement.bottomSheet;
  return size.width / size.height > threshold
      ? SheetPlacement.dialog
      : SheetPlacement.bottomSheet;
}

/// 按 [placementFor] 弹出：builder 只负责内容，容器由这里选。
///
/// [sheetBuilder] 可单独给底部抽屉的包装（带拖拽手柄 + SafeArea + 滚动），
/// 默认两边用同一个 builder。
Future<T?> showResponsiveSheet<T>(
  BuildContext context, {
  required Widget Function(BuildContext) builder,
  Widget Function(BuildContext)? sheetBuilder,
  String? dialogTitle,
  double maxDialogWidth = 420,
  double maxSheetHeightRatio = 0.8,
}) {
  final placement = placementFor(
    MediaQuery.sizeOf(context),
    threshold: _breakRatio,
  );
  if (placement == SheetPlacement.dialog) {
    return showDialog<T>(
      context: context,
      builder: (dialogContext) => Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxDialogWidth,
            // 横屏高度有限：不封顶会顶穿状态栏与导航栏。
            maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.9,
          ),
          child: SingleChildScrollView(
            child: AlertDialog(
              scrollable: true,
              title: dialogTitle == null ? null : Text(dialogTitle),
              content: builder(dialogContext),
            ),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight:
              MediaQuery.sizeOf(sheetContext).height * maxSheetHeightRatio,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(
            left: UiSpacing.large,
            right: UiSpacing.large,
            bottom: UiSpacing.large,
          ),
          child: (sheetBuilder ?? builder)(sheetContext),
        ),
      ),
    ),
  );
}

/// 换行判据：宽 > 高即视为横屏。想调宽松（更早切 Dialog）改这一处。
const double _breakRatio = 1.0;

/// 离线/请求失败横幅（T-D05）：橙条 + 重试按钮。
///
/// 只显示在"确实需要网络"的场景：离线时本地播放与浏览完全可用，
/// 常驻提示反而是噪音。所以是否显示由调用方决定（见 OfflineBanner.shouldShow）。
class OfflineBanner extends StatelessWidget {
  const OfflineBanner({
    super.key,
    required this.offline,
    this.onRetry,
    this.retryLabel = '重试',
    this.message = '网络不可用，显示的是上次加载的内容',
  });

  final bool offline;

  /// 重试回调由调用方给（横幅不猜"该刷新什么"：在线列表刷新与
  /// 元数据重取是两个不同的动作）。null 时不显示按钮。
  final VoidCallback? onRetry;
  final String message;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    if (!offline) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          UiSpacing.large,
          UiSpacing.small,
          UiSpacing.medium,
          UiSpacing.small,
        ),
        child: Row(
          children: [
            Icon(Icons.wifi_off, size: 18, color: scheme.onTertiaryContainer),
            const SizedBox(width: UiSpacing.small),
            Expanded(
              child: Text(
                message,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onTertiaryContainer,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (onRetry != null)
              TextButton(onPressed: onRetry, child: Text(retryLabel)),
          ],
        ),
      ),
    );
  }
}
