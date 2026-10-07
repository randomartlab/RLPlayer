import 'package:flutter/material.dart';

import '../models/audio_track.dart';
import '../utils/ui_tokens.dart';
import 'work_status_bar.dart';

/// 播放中一键标记五态 + 评分（T-A11），也从卡片长按进入（T-E01）。
///
/// **直接复用详情页的 [WorkStatusBar]**，不重写一份标记 UI：状态五选、
/// 评分点击递增、本机喜欢、站端 review 同步、详情缓存失效那一整套逻辑
/// 都在它里面，抄一份就会出现"详情页标了、播放页显示没标"这类漂移，
/// 而且两处各自修 bug。
///
/// 前提：AudioTrack 带 rjCode（本地取 work.rjCode、在线取 detail.rjCode）。
/// 未识别作品的轨道拿不到 rjCode，此时**不显示入口**而不是给一个报错按钮：
/// 没有作品号就没法写 work_status，点了只能失败。
Future<void> showWorkStatusSheet(
  BuildContext context, {
  required String? rjCode,
  String? workTitle,
}) {
  if (rjCode == null || rjCode.isEmpty) {
    return _unavailable(context);
  }
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            UiSpacing.large, 0, UiSpacing.large, UiSpacing.large),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 统一用 sheetContext：外层 context 的 Scaffold/主题在跨 await 后
            // 不再保证有效，混用两个 context 是 lint 报 use_build_context_synchronously 的常见来源。
            Text(_heading(workTitle, rjCode),
                style: Theme.of(sheetContext).textTheme.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
            const SizedBox(height: UiSpacing.xSmall),
            Text('标记与评分同步到账号（已登录时），本机同时留一份',
                style: UiTextStyles.supporting.copyWith(
                    color: Theme.of(sheetContext).colorScheme.onSurfaceVariant)),
            const SizedBox(height: UiSpacing.medium),
            // key 带作品号：从 A 曲的 sheet 滑到 B 曲时，StatefulWidget 会
            // 复用同一个 State 并把 A 的标记显示在 B 上。
            WorkStatusBar(key: ValueKey('status_$rjCode'),
                rjCode: rjCode, workTitle: workTitle),
          ],
        ),
      ),
    ),
  );
}

/// 同一 sheet，从播放页调用（读当前曲目）。
Future<void> showWorkStatusSheetForTrack(
        BuildContext context, AudioTrack? track) =>
    showWorkStatusSheet(context,
        rjCode: track?.rjCode, workTitle: track?.artist);

Future<void> _unavailable(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(UiSpacing.xLarge),
        child: Text(
          '这个作品还没识别出 RJ 号，暂时无法标记进度与评分。\n'
          '在作品详情页手动补录 RJ 号后即可标记。',
          style: UiTextStyles.supporting.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
    ),
  );
}

String _heading(String? workTitle, String rjCode) {
  if (workTitle == null || workTitle.trim().isEmpty) return rjCode;
  return '$rjCode · $workTitle';
}
