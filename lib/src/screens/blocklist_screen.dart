import 'package:flutter/material.dart';

import '../services/blocklist.dart';

/// 屏蔽名单管理页（v1.17）：屏蔽作品（RJ 号或标题）与作者（社团 / CV）。
class BlocklistScreen extends StatefulWidget {
  const BlocklistScreen({super.key});

  @override
  State<BlocklistScreen> createState() => _BlocklistScreenState();
}

class _BlocklistScreenState extends State<BlocklistScreen> {
  final BlocklistStore _store = BlocklistStore.instance;
  final _workController = TextEditingController();
  final _authorController = TextEditingController();
  bool _asTitle = false;

  @override
  void dispose() {
    _workController.dispose();
    _authorController.dispose();
    super.dispose();
  }

  Future<void> _addWork() async {
    final text = _workController.text.trim();
    if (text.isEmpty) return;
    final looksLikeRj = RegExp(r'^rn?j\d+', caseSensitive: false).hasMatch(text) || text.toUpperCase().startsWith('RJ');
    if (_asTitle || !looksLikeRj) {
      await _store.blockWork(title: text);
    } else {
      await _store.blockWork(rjCode: text);
    }
    _workController.clear();
    if (mounted) setState(() {});
  }

  Future<void> _addAuthor() async {
    final text = _authorController.text.trim();
    if (text.isEmpty) return;
    await _store.blockAuthor(text);
    _authorController.clear();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('屏蔽名单')),
      body: AnimatedBuilder(
        animation: _store,
        builder: (context, _) {
          final works = _store.blockedWorks;
          final authors = _store.blockedAuthors;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('被屏蔽的作品与作者会从列表（本地/筛选/相关推荐）中隐藏，不删除文件。', style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              TextField(
                controller: _workController,
                decoration: InputDecoration(
                  labelText: '屏蔽作品（RJ 号或标题）',
                  hintText: '如 RJ01234567，或完整的作品标题',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.add),
                    onPressed: _addWork,
                  ),
                ),
                onSubmitted: (_) => _addWork(),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('按标题屏蔽（即使看起来像 RJ 号）'),
                value: _asTitle,
                onChanged: (v) => setState(() => _asTitle = v ?? false),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _authorController,
                decoration: InputDecoration(
                  labelText: '屏蔽作者（社团名或 CV 名）',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.add),
                    onPressed: _addAuthor,
                  ),
                ),
                onSubmitted: (_) => _addAuthor(),
              ),
              const SizedBox(height: 16),
              Text('已屏蔽的作品（${works.length}）', style: theme.textTheme.titleSmall),
              if (works.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text('暂无'),
                ),
              for (final entry in works.entries)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(entry.value.isEmpty ? entry.key : entry.value),
                  subtitle: Text(entry.key.startsWith('rj:') ? 'RJ 号' : '标题'),
                  trailing: IconButton(
                    icon: const Icon(Icons.remove_circle_outline),
                    tooltip: '移出屏蔽名单',
                    onPressed: () => _store.unblockWork(entry.key),
                  ),
                ),
              const SizedBox(height: 12),
              Text('已屏蔽的作者（${authors.length}）', style: theme.textTheme.titleSmall),
              if (authors.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text('暂无'),
                ),
              for (final entry in authors.entries)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(entry.value),
                  trailing: IconButton(
                    icon: const Icon(Icons.remove_circle_outline),
                    tooltip: '移出屏蔽名单',
                    onPressed: () => _store.unblockAuthor(entry.key),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
