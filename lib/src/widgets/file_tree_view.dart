import 'package:flutter/material.dart';

import '../models/work.dart';
import '../services/scan_rules.dart';
import 'copyable_text.dart';
import '../utils/ui_tokens.dart';

/// 可折叠文件树（PRD §5.5 ⑩ / UI 规范 §5.2）。
///
/// - 每级缩进 20dp，文件名 14sp，层级图标 20dp；
/// - 音轨行：名称（两行自适应换行，§4.7）+ 时长 + 已关联歌词/字幕小图标；
/// - 点击音轨 → 播放并进入全屏播放器；
/// - 目录默认收起，点按展开；但会自动展开到"主文件夹"（音轨最多的目录），
///   免得每部作品都要手点两三层（T-F09）。
class FileTreeView extends StatefulWidget {
  const FileTreeView({
    super.key,
    required this.nodes,
    required this.onTrackTap,
    this.onTrackLongPress,
    this.displayName,
  });

  /// 已排序的节点列表（目录在前）。
  final List<FileNode> nodes;

  /// 点击音轨回调（参数：节点对象；索引由调用方按 track.id 精确定位）。
  final void Function(FileNode node) onTrackTap;

  /// 长按音轨回调（加入播放列表入口，PRD §5.5 文件树长按操作）。
  final void Function(FileNode node)? onTrackLongPress;

  /// 文件名显示函数（外层注入译文切换；null = 原文）。
  final String Function(String original)? displayName;

  @override
  State<FileTreeView> createState() => _FileTreeViewState();
}

class _FileTreeViewState extends State<FileTreeView> {
  final Set<String> _expandedDirs = <String>{};

  @override
  void initState() {
    super.initState();
    _autoExpandMainFolder();
  }

  @override
  void didUpdateWidget(covariant FileTreeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换了作品（节点集合变了）→ 重新判定主文件夹，而不是沿用上一次的展开状态。
    if (!identical(oldWidget.nodes, widget.nodes)) {
      _expandedDirs.clear();
      _autoExpandMainFolder();
    }
  }

  /// 目录默认收起，但**自动展开到"主文件夹"**（音轨最多的那层）。
  /// 若音轨就在根层，则什么都不展开，维持原有观感。
  void _autoExpandMainFolder() {
    final main = identifyMainFolderFrom(
      widget.nodes,
      isDirectory: (n) => n.isDirectory,
      isAudio: (n) =>
          !n.isDirectory && !n.isSubtitleFile && !n.isImageFile && !n.isVideoFile,
      isSubtitle: (n) => n.isSubtitleFile,
      parentPath: (n) => n.parentPath,
    );
    if (main == null) return;
    _expandedDirs.addAll(expandChainOf(main));
  }

  /// 渲染 parentPath 下的直属节点（目录需展开才渲染子级）。
  List<FileNode> _visibleNodes() {
    final result = <FileNode>[];
    for (final node in widget.nodes) {
      if (node.isDirectory) {
        // 目录显示条件：自身父链全部展开。
        if (!_isChainExpanded(node.parentPath)) continue;
        result.add(node);
      } else {
        if (!_isChainExpanded(node.parentPath)) continue;
        result.add(node);
      }
    }
    return result;
  }

  bool _isChainExpanded(String parentPath) {
    // 历史数据兼容：parent_path '.'（M2-M5 期间扫描）等价于根。
    if (parentPath.isEmpty || parentPath == '.') return true;
    final segments = parentPath.split('/');
    var prefix = '';
    for (final segment in segments) {
      prefix = prefix.isEmpty ? segment : '$prefix/$segment';
      if (!_expandedDirs.contains(prefix)) return false;
    }
    return true;
  }

  int _depthOf(FileNode node) =>
      (node.parentPath.isEmpty || node.parentPath == '.')
          ? 0
          : node.parentPath.split('/').length;

  @override
  Widget build(BuildContext context) {
    final visible = _visibleNodes();
    // 名称排序（实机需求 2026-09-02）：目录按名称、文件按名称；
    // 目录保持在前（沿用 DB 目录优先约定）。字幕/歌词文件按名称
    // 与音频混排（便于对照同名词频）。
    final sorted = [...visible]..sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    var trackOrdinal = 0; // 音轨序号（跨目录连续编号）。

    return Column(
      children: [
        for (final node in sorted)
          if (node.isDirectory)
            _DirectoryRow(
              node: node,
              depth: _depthOf(node),
              expanded: _expandedDirs.contains(node.relativePath),
              displayName: widget.displayName,
              onToggle: () => setState(() {
                if (_expandedDirs.contains(node.relativePath)) {
                  _expandedDirs.remove(node.relativePath);
                } else {
                  _expandedDirs.add(node.relativePath);
                }
              }),
            )
          else
            _TrackRow(
              node: node,
              depth: _depthOf(node),
              ordinal: ++trackOrdinal,
              onTap: () => widget.onTrackTap(node),
              displayName: widget.displayName,
              onLongPress: widget.onTrackLongPress != null
                  ? () => widget.onTrackLongPress!(node)
                  : null,
            ),
      ],
    );
  }
}

class _DirectoryRow extends StatelessWidget {
  const _DirectoryRow({
    required this.node,
    required this.depth,
    required this.expanded,
    required this.onToggle,
    this.displayName,
  });

  /// 目录名显示函数（译文切换；null = 原文）。
  final String Function(String original)? displayName;

  final FileNode node;
  final int depth;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onToggle,
      borderRadius: BorderRadius.circular(UiRadii.list),
      child: Padding(
        padding: EdgeInsets.only(
          left: UiSpacing.large + depth * 20.0,
          right: UiSpacing.medium,
          top: UiSpacing.small + 2,
          bottom: UiSpacing.small + 2,
        ),
        child: Row(
          children: [
            Icon(
              expanded ? Icons.folder_open : Icons.folder_outlined,
              size: UiIconSize.large,
              color: scheme.primary,
            ),
            const SizedBox(width: UiSpacing.medium),
            Expanded(
              // 长按复制文件名（T-D07）：文件名常要贴到翻译/搜索里。
              child: CopyableText(
                displayName?.call(node.name) ?? node.name,
                copyValue: node.name,
                selectable: false,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w500,
                    fontSize: 20,
                    height: 1.35),
              ),
            ),
            Icon(
              expanded ? Icons.expand_less : Icons.expand_more,
              color: scheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

class _TrackRow extends StatelessWidget {
  const _TrackRow({
    required this.node,
    required this.depth,
    required this.ordinal,
    required this.onTap,
    this.onLongPress,
    this.displayName,
  });

  /// 文件名显示函数（译文切换；null = 原文）。
  final String Function(String original)? displayName;

  final FileNode node;
  final int depth;
  final int ordinal;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 字幕/歌词文件行：醒目标识 + 点击预览（实机需求 2026-09-02：
    // 太不明显且易与音轨混淆误点）。
    final isCaption = node.isSubtitleFile;
    final isLrc = isCaption && node.name.toLowerCase().endsWith('.lrc');
    final isPic = node.isImageFile;
    final isVideo = node.isVideoFile;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(UiRadii.list),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 2),
        decoration: isVideo
            ? BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(UiRadii.list),
              )
            : isCaption
                ? BoxDecoration(
                    color: isLrc
                        ? scheme.tertiaryContainer.withValues(alpha: 0.55)
                        : scheme.secondaryContainer.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(UiRadii.list),
                  )
                : isPic
                    ? BoxDecoration(
                        color: scheme.primaryContainer.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(UiRadii.list),
                      )
                    : null,
        child: Padding(
          padding: EdgeInsets.only(
            left: UiSpacing.large + depth * 20.0,
            right: UiSpacing.medium,
            top: UiSpacing.small,
            bottom: UiSpacing.small,
          ),
          child: Row(
            children: [
              if (isPic)
                Container(
                  width: 28,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '图',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: scheme.onPrimary,
                    ),
                  ),
                )
              else if (isCaption)
                // 字幕文件：类型徽章替代音轨序号，杜绝误认为可播音轨。
                Container(
                  width: 28,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  decoration: BoxDecoration(
                    color: isLrc
                        ? scheme.tertiary
                        : scheme.secondary,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    isLrc ? '词' : '字',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: isLrc
                          ? scheme.onTertiary
                          : scheme.onSecondary,
                    ),
                  ),
                )
              else
                SizedBox(
                  width: 28,
                  child: Text(
                    '$ordinal',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 16, color: scheme.onSurfaceVariant),
                  ),
                ),
            const SizedBox(width: UiSpacing.medium),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 文件名：自适应换行（§4.7 完整名称保障）+ 译文支持。
                  Text(
                    displayName?.call(node.displayName) ?? node.displayName,
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(fontSize: 20),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      if (node.durationSeconds != null)
                        Text(
                          _formatDuration(node.durationSeconds!),
                          style: TextStyle(
                              fontSize: 15, color: scheme.onSurfaceVariant),
                        ),
                      if (node.durationSeconds != null &&
                          (node.lyricPath != null || node.subtitlePath != null))
                        const SizedBox(width: UiSpacing.medium),
                      // 已关联歌词/字幕小图标（PRD §5.5 文件树）。
                      if (node.lyricPath != null)
                        Icon(
                          Icons.lyrics_outlined,
                          size: UiIconSize.small,
                          color: scheme.onSurfaceVariant,
                        ),
                      if (node.subtitlePath != null)
                        Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Icon(
                            Icons.subtitles_outlined,
                            size: UiIconSize.small,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          ),
        ),
      ),
    );
  }

  String _formatDuration(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}
