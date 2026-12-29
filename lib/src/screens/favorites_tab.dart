/// 「我的-收藏」Tab（2026-09-03 v1.5.4 重构）：
/// 账号收藏 = 账号对作品的标记（/api/review；kikoflu MyReviews 同款）。
///
/// 说明：RLPlayer 曾按 /api/favourites 拉"书签收藏"，但新版 kikoeru-express
/// 服务器已无该端点（404），账号收藏语义由 review 承担——即「想听」标记即收藏。
/// 顶部五态 chips 走服务端 filter；瀑布卡展示 状态/评分/评语，可移除标记。
library;

import 'package:flutter/material.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:provider/provider.dart';

import '../models/online_models.dart';
import '../providers/mirror_provider.dart';
import '../widgets/work_status_bar.dart';
import '../utils/ui_tokens.dart';
import 'online_work_detail_screen.dart';
import 'online_works_screen.dart';

const List<(String, String?)> _filters = [
  ('全部', null),
  ('想听', 'marked'),
  ('在听', 'listening'),
  ('听过', 'listened'),
  ('回味', 'replay'),
  ('搁置', 'postponed'),
];

class FavoritesTab extends StatefulWidget {
  const FavoritesTab({super.key});

  @override
  State<FavoritesTab> createState() => _FavoritesTabState();
}

class _FavoritesTabState extends State<FavoritesTab> {
  final List<OnlineWork> _items = [];
  bool _loading = false;
  bool _error = false;
  bool _loaded = false;
  String? _filter;
  int _generation = 0;
  String? _session;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final mirror = context.watch<MirrorProvider>();
    final session = '${mirror.accountKey}|${mirror.accountRevision}';
    if (_session == session) return;
    if (_session?.split('|').take(2).join('|') !=
        session.split('|').take(2).join('|'))
      _items.clear();
    _generation++;
    _session = session;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    final mirror = context.read<MirrorProvider>();
    final generation = ++_generation;
    if (!mirror.hasAnyLogin) {
      setState(() {
        _items.clear();
        _loading = false;
        _loaded = true;
        _error = false;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = false;
    });
    try {
      final list = await mirror.fetchMyReviewsAll(filter: _filter);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items
          ..clear()
          ..addAll(list.map(_toOnlineWork).whereType<OnlineWork>().toList());
        _loading = false;
        _loaded = true;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = true;
        _loaded = true;
      });
      debugPrint('[Favorites] 拉取失败: $e');
    }
  }

  static OnlineWork? _toOnlineWork(Map<String, dynamic> item) {
    final w = item['work'] is Map<String, dynamic>
        ? item['work'] as Map<String, dynamic>
        : item;
    final id = int.tryParse('${w['id']}');
    if (id == null) return null;
    OnlineWork base;
    try {
      base = OnlineWork.fromJson(w);
    } catch (_) {
      base = OnlineWork(id: id, title: '${w['title'] ?? ''}');
    }
    final progress = (item['progress'] ?? w['progress']) as String?;
    final rating =
        item['userRating'] ?? item['rating'] ?? w['userRating'] ?? w['rating'];
    final text =
        (item['review_text'] ?? item['reviewText'] ?? w['review_text'])
            as String?;
    return OnlineWork(
      id: base.id,
      hasSubtitle: base.hasSubtitle,
      editions: base.editions,
      captionLanguage: base.captionLanguage,
      title: base.title,
      titleTranslation: base.titleTranslation,
      circleName: base.circleName,
      circleId: base.circleId,
      vas: base.vas,
      tags: base.tags,
      nsfw: base.nsfw,
      release: base.release,
      dlCount: base.dlCount,
      ratingCount: base.ratingCount,
      reviewCount: base.reviewCount,
      price: base.price,
      averageRating: base.averageRating,
      sourceId: base.sourceId,
      description: base.description,
      children: base.children,
      progress: progress,
      myRating: int.tryParse('$rating'),
      reviewText: text,
    );
  }

  Future<void> _edit(OnlineWork w) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(w.title, maxLines: 2),
              WorkStatusBar(
                rjCode: w.sourceId ?? w.rjCode,
                serverWorkId: w.id,
                workTitle: w.title,
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mirror = context.watch<MirrorProvider>();

    if (!mirror.hasAnyLogin) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(UiSpacing.xLarge),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.bookmark_border,
                size: 56,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: UiSpacing.medium),
              Text(
                '登录后查看我的评价与进度',
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: UiSpacing.xSmall),
              Text(
                '进度、评分与评语和账号同步；设置 → 服务器与账号登录',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      children: [
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
              horizontal: UiSpacing.medium,
              vertical: 4,
            ),
            children: [
              for (final (label, value) in _filters)
                Padding(
                  padding: const EdgeInsets.only(right: UiSpacing.xSmall),
                  child: FilterChip(
                    label: Text(label, style: const TextStyle(fontSize: 12)),
                    selected: _filter == value,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) {
                      setState(() => _filter = value);
                      _load();
                    },
                  ),
                ),
            ],
          ),
        ),
        if (_loading) const LinearProgressIndicator(),
        if (_error && _items.isNotEmpty)
          ListTile(
            title: const Text('刷新失败，当前显示上次内容'),
            trailing: TextButton(onPressed: _load, child: const Text('重试')),
          ),
        Expanded(child: _buildBody(context, scheme)),
      ],
    );
  }

  Widget _buildBody(BuildContext context, ColorScheme scheme) {
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_items.isEmpty && _loaded) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(UiSpacing.xLarge),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                _error ? Icons.error_outline : Icons.bookmark_outline,
                size: 56,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: UiSpacing.medium),
              Text(
                _error ? '评价与进度读取失败' : '该分组暂无评价或进度',
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              if (_error)
                FilledButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh),
                  label: const Text('重试'),
                ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: MasonryGridView.count(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(UiSpacing.small),
        crossAxisCount: 2,
        mainAxisSpacing: UiSpacing.small,
        crossAxisSpacing: UiSpacing.small,
        itemCount: _items.length,
        itemBuilder: (context, index) {
          final w = _items[index];
          return _FavoriteCard(
            work: w,
            onRemove: () => _edit(w),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => OnlineWorkDetailScreen(work: w),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 账号收藏瀑布卡（4:3 封面 + 状态/评分徽章 + 标题渐变 + 移除）。
class _FavoriteCard extends StatelessWidget {
  const _FavoriteCard({
    required this.work,
    required this.onRemove,
    required this.onTap,
  });
  final OnlineWork work;
  final VoidCallback onRemove, onTap;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      OnlineWorkBrowserCard(work: work),
      Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (work.progress != null)
            Text(
              const {
                    'marked': '想听',
                    'listening': '在听',
                    'listened': '听过',
                    'replay': '回味',
                    'postponed': '搁置',
                  }[work.progress] ??
                  work.progress!,
            ),
          if (work.myRating != null) Text(' · ★${work.myRating}'),
          IconButton(
            tooltip: '编辑评价与进度',
            onPressed: onRemove,
            icon: const Icon(Icons.edit_outlined),
          ),
        ],
      ),
    ],
  );
}
