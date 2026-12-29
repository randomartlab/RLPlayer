import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/library_provider.dart';
import 'storage_access_prompt.dart';

/// 已有作品时扫描失败/取消仍然可见（空库走空态文案，不重复显示）。
class ScanNoticeCard extends StatelessWidget {
  const ScanNoticeCard({super.key});

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryProvider>();
    final error = library.lastScanError;
    final cancelled = library.lastScanOutcome == ScanOutcome.cancelled;
    if (error == null && !cancelled) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.errorContainer,
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                error != null
                    ? '扫描出错：$error'
                    : '扫描已取消或被新的目录变更打断，原作品库未改动。',
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
            TextButton(
              onPressed: () => requestLibraryScan(context),
              child: const Text('重新扫描'),
            ),
          ],
        ),
      ),
    );
  }
}
