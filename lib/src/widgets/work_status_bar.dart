import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/library_provider.dart';
import '../providers/mirror_provider.dart';
import '../providers/review_provider.dart';
import 'account_playlist_sheet.dart';

enum WorkStatus { none, marked, listening, listened, replay, postponed }

const _labels = <String?, String>{
  null: '未标记',
  'marked': '想听',
  'listening': '在听',
  'listened': '听过',
  'replay': '回味',
  'postponed': '搁置',
};

class WorkStatusBar extends StatefulWidget {
  const WorkStatusBar({
    super.key,
    required this.rjCode,
    this.workTitle,
    this.serverWorkId,
  });
  final String rjCode;
  final String? workTitle;
  final int? serverWorkId;
  @override
  State<WorkStatusBar> createState() => _WorkStatusBarState();
}

class _WorkStatusBarState extends State<WorkStatusBar> {
  String? _session;
  int? get _id =>
      widget.serverWorkId ??
      (widget.rjCode.toUpperCase().startsWith('RJ')
          ? int.tryParse(widget.rjCode.substring(2))
          : null);
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final session =
        '${context.watch<MirrorProvider>().accountKey}|${widget.rjCode}|$_id';
    if (_session == session) return;
    _session = session;
    unawaited(
      context
          .read<ReviewProvider>()
          .load(widget.rjCode, _id)
          .catchError((Object _) {}),
    );
  }

  Future<void> _edit() async {
    final reviews = context.read<ReviewProvider>();
    final owner = context.read<MirrorProvider>().accountKey;
    try {
      await reviews.load(widget.rjCode, _id, force: true);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未能读取账号评价，请检查网络后重试，避免覆盖原有内容')),
        );
      return;
    }
    if (!mounted) return;
    final current = reviews.review(widget.rjCode, _id);
    var progress = current.progress;
    var rating = current.rating;
    final text = TextEditingController(text: current.text);
    final value = await showDialog<WorkReview>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: const Text('我的评价与进度'),
          scrollable: true,
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.workTitle ?? widget.rjCode,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 18),
                Text('聆听进度', style: Theme.of(ctx).textTheme.labelLarge),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final e in _labels.entries)
                      ChoiceChip(
                        label: Text(e.value),
                        selected: progress == e.key,
                        onSelected: (_) => setDialog(() => progress = e.key),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Text('我的评分', style: Theme.of(ctx).textTheme.labelLarge),
                Wrap(
                  children: [
                    for (var i = 1; i <= 5; i++)
                      IconButton(
                        tooltip: '$i 星',
                        onPressed: () => setDialog(() => rating = i),
                        icon: Icon(
                          i <= (rating ?? 0)
                              ? Icons.star_rounded
                              : Icons.star_outline_rounded,
                          color: Theme.of(ctx).colorScheme.primary,
                        ),
                      ),
                    TextButton(
                      onPressed: () => setDialog(() => rating = null),
                      child: const Text('清除评分'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: text,
                  minLines: 2,
                  maxLines: 5,
                  maxLength: 4000,
                  decoration: const InputDecoration(
                    labelText: '我的评语',
                    hintText: '记录这次聆听感受',
                  ),
                ),
                Text(
                  context.read<MirrorProvider>().hasAnyLogin
                      ? '保存到账号；网络异常时留在本机等待同步'
                      : '当前保存到本机，登录后可编辑并同步到账号',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                ctx,
                WorkReview(
                  progress: progress,
                  rating: rating,
                  text: text.text.trim(),
                ),
              ),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    // The route animation may still be using the field's controller.
    if (value == null || !mounted) return;
    if (owner != context.read<MirrorProvider>().accountKey) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('账号已切换，请重新打开评价后编辑')));
      return;
    }
    try {
      await reviews.save(widget.rjCode, _id, value);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('评价尚未完整保存，请检查存储空间后重试')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryProvider>();
    final reviews = context.watch<ReviewProvider>();
    final value = reviews.review(widget.rjCode, _id);
    final liked = library.isLiked(widget.rjCode);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              ActionChip(
                avatar: Icon(
                  liked
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  size: 17,
                ),
                label: Text(liked ? '已喜欢' : '喜欢'),
                onPressed: () => library.toggleLike(
                  widget.rjCode,
                  widget.workTitle ?? widget.rjCode,
                ),
              ),
              ActionChip(
                avatar: const Icon(Icons.bookmark_border_rounded, size: 17),
                label: Text(
                  value.progress == null
                      ? '聆听进度'
                      : _labels[value.progress] ?? '聆听进度',
                ),
                onPressed: _edit,
              ),
              ActionChip(
                avatar: const Icon(Icons.star_outline_rounded, size: 17),
                label: Text(value.rating == null ? '评价' : '${value.rating} 星'),
                onPressed: _edit,
              ),
              if (_id != null)
                ActionChip(
                  avatar: const Icon(Icons.playlist_add_rounded, size: 17),
                  label: const Text('歌单'),
                  onPressed: () => showAccountPlaylistSheet(
                    context,
                    workId: widget.rjCode,
                    serverWorkId: _id,
                    workTitle: widget.workTitle ?? widget.rjCode,
                  ),
                ),
            ],
          ),
          if (value.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                value.text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (value.pending)
            TextButton.icon(
              icon: const Icon(Icons.sync, size: 16),
              label: Text(value.error ?? '等待同步 · 点此重试'),
              onPressed: () => reviews.retry(widget.rjCode, _id),
            ),
        ],
      ),
    );
  }
}
