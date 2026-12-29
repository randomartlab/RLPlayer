import 'package:flutter/material.dart';

import '../utils/ui_tokens.dart';
import 'copyable_text.dart';

const _maxGuideDepth = 6;
const _indentStep = UiSpacing.medium;
int fileTreeGuideCount(int depth) => depth.clamp(0, _maxGuideDepth);
double fileTreeIndent(int depth) => fileTreeGuideCount(depth) * _indentStep;

enum FileTreeMode { tree, browse }

class FileTreeToolbar extends StatelessWidget {
  const FileTreeToolbar({
    super.key,
    required this.summary,
    required this.mode,
    required this.onMode,
    required this.onExpandAll,
    required this.onCollapseAll,
    this.onUp,
  });

  final String summary;
  final FileTreeMode mode;
  final ValueChanged<FileTreeMode> onMode;
  final VoidCallback onExpandAll, onCollapseAll;
  final VoidCallback? onUp;

  static ButtonStyle _actionStyle(double horizontal) => TextButton.styleFrom(
    visualDensity: VisualDensity.compact,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    minimumSize: const Size(0, 32),
    padding: EdgeInsets.symmetric(horizontal: horizontal),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: UiSpacing.small,
      runSpacing: UiSpacing.xSmall,
      children: [
        Text(summary, style: theme.bodySmall),
        SegmentedButton<FileTreeMode>(
          segments: const [
            ButtonSegment(value: FileTreeMode.tree, label: Text('树形')),
            ButtonSegment(value: FileTreeMode.browse, label: Text('逐层')),
          ],
          selected: {mode},
          showSelectedIcon: false,
          onSelectionChanged: (selection) {
            if (selection.isNotEmpty) onMode(selection.first);
          },
          style: ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: WidgetStatePropertyAll(theme.labelMedium),
          ),
        ),
        if (mode == FileTreeMode.tree) ...[
          TextButton(
            onPressed: onExpandAll,
            style: _actionStyle(UiSpacing.small),
            child: const Text('展开全部'),
          ),
          TextButton(
            onPressed: onCollapseAll,
            style: _actionStyle(UiSpacing.small),
            child: const Text('收起全部'),
          ),
        ] else if (onUp != null)
          Tooltip(
            message: '上一层',
            child: TextButton(
              onPressed: onUp,
              style: _actionStyle(UiSpacing.small),
              child: const Text('上一层'),
            ),
          ),
      ],
    );
  }
}

class FileTreeBreadcrumbs extends StatelessWidget {
  const FileTreeBreadcrumbs({
    super.key,
    required this.labels,
    required this.onSelect,
  });
  final List<String> labels;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < labels.length; i++) ...[
            if (i > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Text('›', style: text.bodySmall),
              ),
            TextButton(
              onPressed: i == labels.length - 1 ? null : () => onSelect(i),
              style: FileTreeToolbar._actionStyle(6),
              child: Text(
                labels[i],
                style: i == labels.length - 1
                    ? text.labelMedium?.copyWith(fontWeight: FontWeight.w700)
                    : text.labelMedium,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

Widget fileTreeEmptyDirectory(BuildContext context) => Padding(
  padding: const EdgeInsets.symmetric(vertical: UiSpacing.xLarge),
  child: Center(
    child: Text('此目录为空', style: Theme.of(context).textTheme.bodySmall),
  ),
);

/// The caller owns directory identity and state; this row owns only hit areas and presentation.
class FileTreeDirectoryRow extends StatefulWidget {
  const FileTreeDirectoryRow({
    super.key,
    required this.identity,
    required this.title,
    required this.original,
    required this.statText,
    required this.depth,
    required this.treeMode,
    required this.expanded,
    required this.animate,
    required this.onOpen,
    this.onPlay,
  });

  final Object identity;
  final String title, original, statText;
  final int depth;
  final bool treeMode, expanded, animate;
  final ValueChanged<bool> onOpen;
  final VoidCallback? onPlay;

  @override
  State<FileTreeDirectoryRow> createState() => _FileTreeDirectoryRowState();
}

class _FileTreeDirectoryRowState extends State<FileTreeDirectoryRow> {
  bool pointerArmed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final key = widget.identity;
    final treeMode = widget.treeMode, expanded = widget.expanded;
    final depth = widget.depth;
    final title = widget.title,
        original = widget.original,
        statText = widget.statText;
    final onPlay = widget.onPlay;
    final depthInset = treeMode ? fileTreeIndent(depth) : 0.0;
    final duration = widget.animate && !MediaQuery.disableAnimationsOf(context)
        ? UiMotion.feedback
        : Duration.zero;
    void onTap() {
      final pointer = pointerArmed;
      pointerArmed = false;
      widget.onOpen(pointer);
    }

    final main = InkWell(
      onTap: onTap,
      onTapDown: (_) => pointerArmed = true,
      // 取消（滚动接管等）只在仍命中本行时清武器，避免串行误判。
      onTapCancel: () {
        pointerArmed = false;
      },
      borderRadius: BorderRadius.circular(UiRadii.list),
      // 006：目录行语义——导航/开合操作 + 展开状态提示，与播放按钮兄弟分离。
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Padding(
          padding: EdgeInsets.only(
            left: 8 + depthInset,
            right: onPlay != null ? 0 : UiSpacing.small,
            top: 6,
            bottom: 6,
          ),
          child: Row(
            children: [
              // 006：箭头 0→0.25 圈旋转（右→下）；仅单个指针开合有
              // 160ms 过渡，批量/键盘/减少动态直接呈现。逐层保持右箭头。
              SizedBox(
                width: 20,
                height: 20,
                // 006 修正：基准图标统一 chevron_right（右），展开时右→下
                // 旋转 0.25 圈；RTL 下反向 -0.25 圈（左→下）。
                child: AnimatedRotation(
                  key: ValueKey('arrow-$key'),
                  turns: treeMode && expanded
                      ? (Directionality.of(context) == TextDirection.rtl
                            ? -0.25
                            : 0.25)
                      : 0,
                  duration: duration,
                  curve: UiMotion.entryCurve,
                  child: Icon(
                    Icons.chevron_right,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              SizedBox(
                width: 20,
                height: 20,
                // 006：文件夹开/合图标交叉淡变，同一过渡策略。
                child: AnimatedSwitcher(
                  key: ValueKey('folder-icon-$key'),
                  duration: duration,
                  switchInCurve: UiMotion.entryCurve,
                  switchOutCurve: UiMotion.entryCurve,
                  child: Icon(
                    treeMode && expanded
                        ? Icons.folder_open
                        : Icons.folder_outlined,
                    key: ValueKey(treeMode && expanded),
                    size: 20,
                    color: scheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                // 长按复制文件名（T-D07）：文件名常要贴到翻译/搜索里。
                child: CopyableText(
                  title,
                  copyValue: original,
                  selectable: false,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w500,
                    height: 1.3,
                  ),
                ),
              ),
              if (treeMode && depth > 6) ...[
                const SizedBox(width: 4),
                Text('L${depth + 1}', style: theme.textTheme.labelSmall),
              ],
              const SizedBox(width: 6),
              Text(statText, style: theme.textTheme.labelMedium),
            ],
          ),
        ),
      ),
    );
    // 006：展开状态进入行语义——expanded 语义属性 + 可读 hint；
    // container:true 合并后代为单一节点，onTap 只此一处（无重复动作）。
    final rowSemantics = Semantics(
      container: true,
      button: true,
      onTap: onTap,
      expanded: treeMode ? expanded : null,
      hint: treeMode ? (expanded ? '已展开' : '已收起') : null,
      child: main,
    );
    return KeyedSubtree(
      // 006：目录行稳定 key（规范化路径），兄弟插入不引起子树复用旋转。
      key: ValueKey('dir-row-$key'),
      child: FileTreeDepthGuides(
        count: treeMode ? fileTreeGuideCount(depth) : 0,
        child: Row(
          children: [
            Expanded(child: rowSemantics),
            if (onPlay != null)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                // 006：48×48 实测热区（standard 密度 + padded 命中），
                // 20dp 图标与「播放此目录」文案保留；目录名进入独立播放语义。
                child: Semantics(
                  button: true,
                  label: '播放此目录：$title',
                  child: Tooltip(
                    message: '播放此目录',
                    excludeFromSemantics: true,
                    child: IconButton(
                      icon: const Icon(Icons.play_arrow_rounded, size: 20),
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.standard,
                      constraints: const BoxConstraints(
                        minWidth: 48,
                        minHeight: 48,
                      ),
                      onPressed: onPlay,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class FileTreeDepthGuides extends StatelessWidget {
  const FileTreeDepthGuides({
    super.key,
    required this.count,
    required this.child,
  });

  final int count;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return child;
    final color = Theme.of(
      context,
    ).colorScheme.outlineVariant.withValues(alpha: 0.45);
    return Stack(
      children: [
        for (var i = 0; i < count; i++)
          Positioned(
            left: 8 + i * 12.0,
            top: 0,
            bottom: 0,
            width: 1,
            child: IgnorePointer(child: ColoredBox(color: color)),
          ),
        child,
      ],
    );
  }
}
