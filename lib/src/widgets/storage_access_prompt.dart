import 'package:flutter/material.dart';
import 'dart:io';
import 'package:provider/provider.dart';
import '../providers/library_provider.dart';
import '../services/storage_permission.dart';

Future<bool> requestStorageAccess(BuildContext context, String path) async {
  try {
    if (await needsAllFilesAccess(path)) {
      if (!context.mounted) return false;
      final accepted = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: const Text('需要所有文件访问权限'),
          content: const Text(
            '导入顶层文件夹需要递归读取其中的音频、封面和字幕。\n\n'
            '仅能看到 RJ 文件夹不代表能读取里面的文件，缺少权限时会扫描出 0 个作品。\n\n'
            '请在下一页开启 RLPlayer 的「允许管理所有文件」，然后返回继续。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('暂不导入'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('去授权'),
            ),
          ],
        ),
      );
      if (accepted != true) return false;
    }
    final allowed = await ensureStorageAccess(path);
    if (!allowed && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Platform.isMacOS
                ? '目录不可读。请在系统设置 → 隐私与安全性 → 文件与文件夹中允许访问，或重新选择目录。'
                : '尚未获得完整存储访问权限，未开始扫描。请开启「所有文件访问」后重试。',
          ),
        ),
      );
    }
    return allowed;
  } catch (_) {
    if (context.mounted)
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('无法确认目录权限，未开始扫描，请重新授权后重试')));
    return false;
  }
}

Future<void> requestLibraryScan(BuildContext context) async {
  final library = context.read<LibraryProvider>();
  for (final root in library.roots) {
    // 缺失的根交给 rescan() 报具体目录，不在这里用通用权限文案挡掉整次扫描。
    if (!await Directory(root).exists()) continue;
    if (!context.mounted || !await requestStorageAccess(context, root)) return;
  }
  await library.rescan();
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  final error = library.lastScanError;
  if (error != null) {
    messenger.showSnackBar(
      SnackBar(content: Text('扫描出错：$error'), duration: const Duration(seconds: 8)),
    );
    return;
  }
  if (library.lastScanOutcome == ScanOutcome.completed) {
    final skipped = library.lastScanSummary?.skippedDirectories ?? 0;
    final tail = skipped > 0 ? '，已跳过不可读目录 $skipped 个' : '';
    final added = library.lastScanAdded;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          added > 0
              ? '扫描完成：共 ${library.lastScannedWorks} 个作品，新增 $added 个$tail'
              : '扫描完成：共 ${library.lastScannedWorks} 个作品，没有新增作品$tail',
        ),
        duration: const Duration(seconds: 3),
      ),
    );
    return;
  }
  if (library.lastScanOutcome == ScanOutcome.cancelled) {
    messenger.showSnackBar(
      const SnackBar(content: Text('扫描已取消，原作品库未改动')),
    );
  }
}
