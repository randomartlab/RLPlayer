import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/online_models.dart';
import '../providers/mirror_provider.dart';
import '../providers/subtitle_library_provider.dart';
import '../services/work_identity.dart';
import 'online_work_detail_screen.dart';

/// The local subtitle collection is enumerated by indexed work key, so works
/// without server subtitles remain discoverable without traversing server pages.
class SubtitleWorksScreen extends StatefulWidget {
  const SubtitleWorksScreen({super.key});
  @override
  State<SubtitleWorksScreen> createState() => _SubtitleWorksScreenState();
}

class _SubtitleWorksScreenState extends State<SubtitleWorksScreen> {
  String query = '';
  String? loading;
  @override
  Widget build(BuildContext context) {
    final library = context.watch<SubtitleLibraryProvider>();
    final works =
        library.availability.keys
            .where((k) => k.toLowerCase().contains(query.toLowerCase()))
            .toList()
          ..sort();
    return Scaffold(
      appBar: AppBar(title: const Text('本地字幕作品')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              onChanged: (v) => setState(() => query = v),
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                labelText: '按作品号查找',
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: works.length,
              itemBuilder: (context, index) {
                final key = works[index], info = library.availability[key]!;
                return ListTile(
                  leading: const Icon(Icons.subtitles_outlined),
                  title: Text(key),
                  subtitle: Text('${info.lyrics} 个歌词 · ${info.subtitles} 个字幕'),
                  trailing: loading == key
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.chevron_right),
                  onTap: loading != null ? null : () => _open(key),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _open(String key) async {
    setState(() => loading = key);
    try {
      final api = context.read<MirrorProvider>().api;
      final id = int.tryParse(key.substring(2));
      final OnlineWork work;
      if (id != null && key.startsWith('RJ')) {
        work = await api.getWork(id);
      } else {
        final matches = await api.searchWorks(key);
        final exact = matches.where(
          (w) =>
              canonicalWorkKey(w.sourceId ?? w.rjCode) == canonicalWorkKey(key),
        );
        if (exact.isEmpty) throw StateError('当前站点没有此作品，可继续在字幕库预览');
        work = exact.first;
      }
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => OnlineWorkDetailScreen(work: work),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('打开失败：$e')));
      }
    }
    if (mounted) setState(() => loading = null);
  }
}
