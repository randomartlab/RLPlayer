import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/work.dart';
import '../providers/audio_provider.dart';
import '../providers/subtitle_library_provider.dart';
import '../models/subtitle_entry.dart';
import '../services/subtitle_matcher.dart';
import '../utils/ui_tokens.dart';

/// 「字幕匹配」面板（v1.13.1）。
///
/// 按版本列出版本组命中数，逐条说明未匹配原因；每条音轨可手动指定字幕
/// （写入音轨级关联表，无 RJ 号作品同样生效）；检测到编号整体错位时只给
/// 候选建议，用户确认后才写入关联，不自动应用。
Future<void> showSubtitleMatchPanel(
  BuildContext context, {
  required Work work,
  required List<FileNode> audioNodes,
  required List<SubtitleEntry> entries,
  VoidCallback? onManageLibrary,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _SubtitleMatchPanel(
      work: work,
      audioNodes: audioNodes,
      entries: entries,
      onManageLibrary: onManageLibrary,
    ),
  );
}

String _baseNameOf(String path) {
  final i = path.lastIndexOf('/');
  return i < 0 ? path : path.substring(i + 1);
}

String versionLabelOf(FileNode node) {
  final rel = node.relativePath.replaceAll('\\', '/');
  final first = rel.contains('/') ? rel.split('/').first : '';
  return first.isEmpty ? '根目录' : first;
}

String _entryPath(SubtitleEntry e) =>
    e.relativePath.isEmpty ? e.matchingName : e.relativePath;

class _SubtitleMatchPanel extends StatefulWidget {
  const _SubtitleMatchPanel({
    required this.work,
    required this.audioNodes,
    required this.entries,
    this.onManageLibrary,
  });

  final Work work;
  final List<FileNode> audioNodes;
  final List<SubtitleEntry> entries;
  final VoidCallback? onManageLibrary;

  @override
  State<_SubtitleMatchPanel> createState() => _SubtitleMatchPanelState();
}

class _SubtitleMatchPanelState extends State<_SubtitleMatchPanel> {
  final Map<String, String?> _links = {};
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadLinks();
  }

  Future<void> _loadLinks() async {
    final library = context.read<SubtitleLibraryProvider>();
    final loaded = <String, String?>{};
    for (final node in widget.audioNodes) {
      final key = 'node_${node.id}';
      try {
        loaded[key] = await library.trackLinkFor(key);
      } catch (_) {
        loaded[key] = null;
      }
    }
    if (!mounted) return;
    setState(() {
      _links
        ..clear()
        ..addAll(loaded);
      _loading = false;
    });
  }

  List<String> get _audioPaths =>
      widget.audioNodes.map((n) => n.relativePath).toList();

  List<SubtitleEntry> _candidatesFor(FileNode node) {
    if (isSfxOnlyAudioPath(node.relativePath)) return const [];
    return subtitlePathCandidates(
      node.relativePath,
      widget.entries,
      pathOf: _entryPath,
      nameOf: (e) => e.matchingName,
      audioPaths: _audioPaths,
      allowNumberedAlignment: true,
    );
  }

  ({String text, bool matched}) _describe(FileNode node) {
    final key = 'node_${node.id}';
    if (isSfxOnlyAudioPath(node.relativePath)) {
      return (text: '只有音效轨，不参与歌词匹配', matched: false);
    }
    final linked = _links[key];
    if (linked != null && linked.isNotEmpty) {
      return (text: '手动关联：${_baseNameOf(linked)}', matched: true);
    }
    final sidecar = node.subtitlePath ?? node.lyricPath;
    if (sidecar != null && sidecar.isNotEmpty) {
      return (text: '同目录字幕：${_baseNameOf(sidecar)}', matched: true);
    }
    final candidates = _candidatesFor(node);
    if (candidates.isNotEmpty) {
      return (
        text: '已匹配：${_baseNameOf(_entryPath(candidates.first))}',
        matched: true,
      );
    }
    // 未匹配：给出能判断的原因。
    final nameHit = widget.entries.any(
      (e) => subtitleMatchRank(node.relativePath, e.matchingName) > 0,
    );
    if (nameHit) {
      return (
        text: '未匹配：名字相同但被版本目录（Disc/语言）或歧义规则拦下，可手动指定',
        matched: false,
      );
    }
    if (widget.entries.isEmpty) {
      return (text: '未匹配：字幕库为空', matched: false);
    }
    return (text: '未匹配：没有对得上的字幕文件，可手动指定', matched: false);
  }

  Future<void> _pickSubtitle(FileNode node) async {
    final entry = await showDialog<Object?>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text('为「${node.displayName}」指定字幕', maxLines: 2),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: const Icon(Icons.auto_mode),
                title: const Text('自动匹配（清除手动关联）'),
                onTap: () => Navigator.of(dialogContext).pop('__auto__'),
              ),
              const Divider(height: 1),
              for (final e in widget.entries)
                ListTile(
                  leading: const Icon(Icons.subtitles_outlined),
                  title: Text(e.matchingName, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    _entryPath(e),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Navigator.of(dialogContext).pop(e),
                ),
              if (widget.entries.isEmpty)
                const ListTile(title: Text('字幕库里还没有条目，请先导入')),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (entry == null || !mounted) return;
    await _applyLink(node, entry is SubtitleEntry ? entry : null);
  }

  Future<void> _applyLink(FileNode node, SubtitleEntry? entry) async {
    if (_busy) return;
    setState(() => _busy = true);
    final library = context.read<SubtitleLibraryProvider>();
    try {
      final key = 'node_${node.id}';
      if (entry == null) {
        await library.clearTrackLink(key);
      } else {
        await library.saveTrackLink(
          trackKey: key,
          workKey: widget.work.rjCode,
          audioName: node.displayName,
          relativePath: node.relativePath,
          subtitlePath: entry.path,
        );
      }
      if (!mounted) return;
      setState(() => _links[key] = entry?.path);
      _refreshPlayerSubtitle();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存手动关联失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _refreshPlayerSubtitle() {
    try {
      context.read<AudioPlayerProvider>().retrySubtitleMatch();
    } catch (_) {
      // 播放器尚未初始化时不影响详情页里的关联保存。
    }
  }

  /// L4：编号整体偏移候选，只列当前未匹配到字幕的音轨。
  Map<FileNode, SubtitleEntry> _shiftSuggestions() {
    final shiftMap = subtitleNumberShiftSuggestions<SubtitleEntry>(
      _audioPaths,
      widget.entries,
      pathOf: _entryPath,
      nameOf: (e) => e.matchingName,
    );
    if (shiftMap.isEmpty) return const {};
    final result = <FileNode, SubtitleEntry>{};
    for (final node in widget.audioNodes) {
      final entry = shiftMap[node.relativePath];
      if (entry == null) continue;
      if (_describe(node).matched) continue;
      result[node] = entry;
    }
    return result;
  }

  Future<void> _confirmShiftSuggestions(
    Map<FileNode, SubtitleEntry> suggestions,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('确认编号对应关系'),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '不会自动应用。确认后下列音轨将固定使用右侧字幕：',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 8),
              for (final pair in suggestions.entries)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    '${pair.key.displayName}\n  ← ${_baseNameOf(_entryPath(pair.value))}',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text('确认应用（${suggestions.length} 条）'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    for (final pair in suggestions.entries) {
      await _applyLink(pair.key, pair.value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final versionStats = <String, ({int matched, int total})>{};
    if (!_loading) {
      for (final node in widget.audioNodes) {
        final label = versionLabelOf(node);
        final prev = versionStats[label] ?? (matched: 0, total: 0);
        final hit = _describe(node).matched;
        versionStats[label] = (
          matched: prev.matched + (hit ? 1 : 0),
          total: prev.total + 1,
        );
      }
    }
    final suggestions = _loading ? <FileNode, SubtitleEntry>{} : _shiftSuggestions();
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.82,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                UiSpacing.large, 0, UiSpacing.small, UiSpacing.small,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '字幕匹配',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  if (widget.onManageLibrary != null)
                    TextButton(
                      onPressed: () {
                        Navigator.of(context).pop();
                        widget.onManageLibrary!.call();
                      },
                      child: const Text('管理字幕库'),
                    ),
                ],
              ),
            ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(UiSpacing.large),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: UiSpacing.large),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final e in versionStats.entries)
                      Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text('${e.key} ${e.value.matched}/${e.value.total}'),
                      ),
                  ],
                ),
              ),
              if (suggestions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    UiSpacing.large, UiSpacing.small, UiSpacing.large, 0,
                  ),
                  child: Card(
                    color: scheme.secondaryContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(UiSpacing.medium),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '检测到编号整体错位：${suggestions.length} 条未匹配音轨可按编号与字幕一一对应（编号整体相差固定值）。不会自动应用。',
                            style: TextStyle(
                              color: scheme.onSecondaryContainer,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 4),
                          FilledButton.tonal(
                            onPressed: () =>
                                _confirmShiftSuggestions(suggestions),
                            child: const Text('查看对应关系并确认'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: widget.audioNodes.length,
                  itemBuilder: (context, index) {
                    final node = widget.audioNodes[index];
                    final state = _describe(node);
                    return ListTile(
                      dense: true,
                      title: Text(
                        node.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${versionLabelOf(node)} · ${state.text}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: state.matched
                              ? scheme.onSurfaceVariant
                              : scheme.error,
                        ),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _busy ? null : () => _pickSubtitle(node),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
