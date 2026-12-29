import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/app_log.dart';
import '../utils/ui_tokens.dart';

/// Release builds must never replace a recycled header with a huge blank
/// RenderErrorBox. Keep the failure visible, bounded, and exportable.
class DiagnosticErrorPanel extends StatelessWidget {
  const DiagnosticErrorPanel({super.key});
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      final height = box.maxHeight.isFinite
          ? box.maxHeight.clamp(0.0, 132.0)
          : 132.0;
      return SizedBox(
        height: height,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Material(
            color: scheme.surfaceContainerHigh,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(UiSpacing.medium),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('这部分界面发生异常', style: theme.textTheme.titleMedium),
                  Text('请复制诊断；返回后重新打开页面可重试。', style: theme.textTheme.bodySmall),
                  TextButton(
                    onPressed: () => Clipboard.setData(
                      ClipboardData(text: AppLog.instance.exportDiagnostics()),
                    ),
                    child: const Text('复制完整诊断'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
