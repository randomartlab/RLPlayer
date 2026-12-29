import 'package:flutter/material.dart';

import '../models/work.dart';
import '../services/scan_rules.dart';
import '../services/file_tree_order.dart';
import '../services/subtitle_matcher.dart';
import 'file_tree_controls.dart';
import 'work_file_row.dart';
import '../models/subtitle_entry.dart';

/// 可折叠文件树（PRD §5.5 ⑩ / UI 规范 §5.2）。
///
/// - 紧凑递归行（对齐 kikoflu Android：20dp 图标/箭头、14sp 标题、11/12sp 元数据）；
/// - 「树形」按层缩进展开，深层超过 6 级用引导线 + L 徽标表达；
/// - 「逐层」只列出当前目录直接子项，配合横向滚动面包屑与上一层；
/// - 点击音轨 → 播放并进入全屏播放器；目录支持整目录递归播放；
/// - 浅层作品仍自动展开到"主文件夹"（音轨最多的目录）。
class FileTreeView extends StatefulWidget {
  const FileTreeView({
    super.key,
    required this.nodes,
    required this.onTrackTap,
    this.onTrackLongPress,
    this.onFolderPlay,
    this.displayName,
    this.localSubtitleKeys = const {},
    this.localSubtitles = const [],
    this.currentFilePath,
    this.playing = false,
  });

  final Set<String> localSubtitleKeys;
  final List<SubtitleEntry> localSubtitles;
  final String? currentFilePath;
  final bool playing;

  /// 已排序的节点列表（目录在前）。
  final List<FileNode> nodes;

  /// 点击音轨回调（参数：节点对象；索引由调用方按 track.id 精确定位）。
  final void Function(FileNode node) onTrackTap;

  /// 长按音轨回调（加入播放列表入口，PRD §5.5 文件树长按操作）。
  final void Function(FileNode node)? onTrackLongPress;

  /// 播放整个目录（递归）回调。
  final void Function(FileNode node)? onFolderPlay;

  /// 文件名显示函数（外层注入译文切换；null = 原文）。
  final String Function(String original)? displayName;

  @override
  State<FileTreeView> createState() => _FileTreeViewState();
}

class _FileTreeViewState extends State<FileTreeView>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  final Set<String> _expandedDirs = <String>{};
  FileTreeMode _mode = FileTreeMode.tree;
  String _browseDir = '';
  bool _userPickedMode = false;

  /// 006：仅单个目录的指针开合做 160ms 过渡；批量展开/收起、切模式、
  /// 键盘（SemanticsAction）与减少动态一律直接呈现。
  String? _animatedDirKey;

  @override
  void initState() {
    super.initState();
    _resetForWork();
  }

  @override
  void didUpdateWidget(covariant FileTreeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换了作品（workId 变了）→ 重新判定默认模式、主文件夹与目录位置。
    if (oldWidget.nodes.firstOrNull?.workId !=
        widget.nodes.firstOrNull?.workId) {
      _resetForWork();
      return;
    }
    // 同一作品节点刷新：保留展开集合与当前目录；未手动选模式时按新深度默认。
    final snapshot = analyzeFileTree(widget.nodes);
    if (!_userPickedMode) {
      _mode = snapshot.maxDepth >= 4 ? FileTreeMode.browse : FileTreeMode.tree;
    }
    if (_browseDir.isNotEmpty && !snapshot.folders.containsKey(_browseDir)) {
      _browseDir = _nearestExistingDir(_browseDir, snapshot);
    }
  }

  void _resetForWork() {
    final snapshot = analyzeFileTree(widget.nodes);
    _expandedDirs.clear();
    _browseDir = '';
    _userPickedMode = false;
    _mode = snapshot.maxDepth >= 4 ? FileTreeMode.browse : FileTreeMode.tree;
    _autoExpandMainFolder();
  }

  String _nearestExistingDir(String path, FileTreeSnapshot snapshot) {
    var current = treePath(path);
    while (current.isNotEmpty) {
      if (snapshot.folders.containsKey(current)) return current;
      final slash = current.lastIndexOf('/');
      current = slash <= 0 ? '' : current.substring(0, slash);
    }
    return '';
  }

  /// 目录默认收起，但**自动展开到"主文件夹"**（音轨最多的那层）。
  /// 若音轨就在根层，则什么都不展开，维持原有观感。
  void _autoExpandMainFolder() {
    final main = identifyMainFolderFrom(
      widget.nodes,
      isDirectory: (n) => n.isDirectory,
      isAudio: (n) =>
          !n.isDirectory &&
          !n.isSubtitleFile &&
          !n.isImageFile &&
          !n.isVideoFile,
      isSubtitle: (n) => n.isSubtitleFile,
      parentPath: (n) => n.parentPath,
    );
    if (main == null) return;
    _expandedDirs.addAll(expandChainOf(treePath(main)));
  }

  int _depthOf(FileNode node) {
    final parent = treePath(node.parentPath);
    return parent.isEmpty ? 0 : parent.split('/').length;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final snapshot = analyzeFileTree(widget.nodes);
    final rootInfo = snapshot.folderOf('');
    final orderedAll = orderedFileTree(widget.nodes);
    final audioNodes = orderedAll
        .where(
          (n) =>
              !n.isDirectory &&
              !n.isSubtitleFile &&
              !n.isImageFile &&
              !n.isVideoFile,
        )
        .toList();
    final audioPaths = audioNodes.map((n) => n.relativePath).toList();
    final ordinalByPath = <String, int>{
      for (var i = 0; i < audioNodes.length; i++)
        treePath(audioNodes[i].relativePath): i + 1,
    };
    final subtitleNodes = widget.nodes.where((n) => n.isSubtitleFile).toList();
    final hasLocalSubtitle = <String, bool>{};
    final hasSidecar = <String, bool>{};
    for (final node in audioNodes) {
      final key = treePath(node.relativePath);
      hasLocalSubtitle[key] =
          widget.localSubtitleKeys.contains(audioMatchKey(node.name)) ||
          matchSubtitlePath(
                node.relativePath,
                widget.localSubtitles,
                pathOf: (e) =>
                    e.relativePath.isEmpty ? e.matchingName : e.relativePath,
                nameOf: (e) => e.matchingName,
                audioPaths: audioPaths,
                allowNumberedAlignment: true,
              ) !=
              null;
      hasSidecar[key] =
          matchSubtitlePath(
            node.relativePath,
            subtitleNodes,
            pathOf: (n) => n.relativePath,
            audioPaths: audioPaths,
          ) !=
          null;
    }

    final treeMode = _mode == FileTreeMode.tree;
    final rows = <Widget>[];
    if (treeMode) {
      final sorted = orderedFileTree(widget.nodes, expanded: _expandedDirs);
      for (final node in sorted) {
        if (node.isDirectory) {
          rows.add(_directoryRow(node, snapshot, treeMode: true));
        } else {
          rows.add(
            _trackRow(
              node,
              treeMode: true,
              ordinalByPath: ordinalByPath,
              hasLocalSubtitle: hasLocalSubtitle,
              hasSidecar: hasSidecar,
            ),
          );
        }
      }
    } else {
      final children = snapshot.childrenOf(_browseDir);
      if (children.isEmpty) {
        rows.add(fileTreeEmptyDirectory(context));
      } else {
        for (final node in children) {
          if (node.isDirectory) {
            rows.add(_directoryRow(node, snapshot, treeMode: false));
          } else {
            rows.add(
              _trackRow(
                node,
                treeMode: false,
                ordinalByPath: ordinalByPath,
                hasLocalSubtitle: hasLocalSubtitle,
                hasSidecar: hasSidecar,
              ),
            );
          }
        }
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FileTreeToolbar(
          summary: '${rootInfo.audioTracks} 音轨 · ${rootInfo.subtitles} 字幕/歌词',
          mode: _mode,
          onMode: (mode) => setState(() {
            _mode = mode;
            _userPickedMode = true;
            _animatedDirKey = null;
          }),
          onExpandAll: () => setState(() {
            _expandedDirs.addAll(
              orderedAll
                  .where((node) => node.isDirectory)
                  .map((node) => treePath(node.relativePath)),
            );
            _animatedDirKey = null;
          }),
          onCollapseAll: () => setState(() {
            _expandedDirs.clear();
            _animatedDirKey = null;
          }),
          onUp: _browseDir.isEmpty
              ? null
              : () => setState(() {
                  final slash = _browseDir.lastIndexOf('/');
                  _browseDir = slash <= 0 ? '' : _browseDir.substring(0, slash);
                }),
        ),
        if (!treeMode) _breadcrumbs(),
        ...rows,
      ],
    );
  }

  Widget _breadcrumbs() {
    final prefixes = <String>['', ...expandChainOf(treePath(_browseDir))];
    return FileTreeBreadcrumbs(
      labels: [
        '根目录',
        for (final prefix in prefixes.skip(1))
          widget.displayName?.call(prefix.split('/').last) ??
              prefix.split('/').last,
      ],
      onSelect: (index) => setState(() => _browseDir = prefixes[index]),
    );
  }

  Widget _directoryRow(
    FileNode node,
    FileTreeSnapshot snapshot, {
    required bool treeMode,
  }) {
    final key = treePath(node.relativePath);
    final info = snapshot.folderOf(key);
    return FileTreeDirectoryRow(
      key: ValueKey(key),
      identity: key,
      title: widget.displayName?.call(node.name) ?? node.name,
      original: node.name,
      statText: info.audioTracks > 0
          ? '${info.audioTracks} 轨'
          : '${info.directChildren} 项',
      depth: _depthOf(node),
      treeMode: treeMode,
      expanded: treeMode && _expandedDirs.contains(key),
      animate: _animatedDirKey == key,
      onOpen: (pointer) => setState(() {
        if (treeMode) {
          if (!_expandedDirs.add(key)) _expandedDirs.remove(key);
          _animatedDirKey = pointer ? key : null;
        } else {
          _browseDir = key;
          _animatedDirKey = null;
        }
      }),
      onPlay: info.audioTracks > 0 && widget.onFolderPlay != null
          ? () => widget.onFolderPlay!(node)
          : null,
    );
  }

  Widget _trackRow(
    FileNode node, {
    required bool treeMode,
    required Map<String, int> ordinalByPath,
    required Map<String, bool> hasLocalSubtitle,
    required Map<String, bool> hasSidecar,
  }) {
    final key = treePath(node.relativePath);
    final depth = _depthOf(node);
    final depthInset = treeMode ? fileTreeIndent(depth) : 0.0;
    final guides = treeMode ? fileTreeGuideCount(depth) : 0;
    final kind = node.isSubtitleFile
        ? (node.name.toLowerCase().endsWith('.lrc') ||
                  node.name.toLowerCase().endsWith('.lyric')
              ? WorkFileKind.lyric
              : WorkFileKind.subtitle)
        : node.isImageFile
        ? WorkFileKind.image
        : node.isVideoFile
        ? WorkFileKind.video
        : WorkFileKind.audio;
    final original = kind == WorkFileKind.audio ? node.displayName : node.name;
    final current =
        widget.currentFilePath != null &&
        widget.currentFilePath == node.filePath;
    return FileTreeDepthGuides(
      count: guides,
      child: WorkFileRow(
        dense: true,
        name: widget.displayName?.call(original) ?? original,
        kind: kind,
        indent: depthInset + 24,
        ordinal: kind == WorkFileKind.audio ? (ordinalByPath[key] ?? 0) : null,
        current: current && kind == WorkFileKind.audio,
        playing: widget.playing,
        metadata: [
          if (treeMode && depth > 6) 'L${depth + 1}',
          if (node.durationSeconds case final int s)
            '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}',
          if (kind == WorkFileKind.audio && node.lyricPath != null) '同目录歌词',
          if (kind == WorkFileKind.audio && node.subtitlePath != null) '同目录字幕',
          if (kind == WorkFileKind.audio && hasLocalSubtitle[key] == true)
            '字幕库已匹配',
          if (kind == WorkFileKind.audio &&
              hasSidecar[key] == true &&
              node.lyricPath == null &&
              node.subtitlePath == null)
            '作品内字幕/歌词',
        ],
        onTap: () => widget.onTrackTap(node),
        onLongPress: widget.onTrackLongPress != null
            ? () => widget.onTrackLongPress!(node)
            : null,
      ),
    );
  }
}
