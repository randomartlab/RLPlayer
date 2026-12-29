import 'package:flutter/material.dart';

/// 008：标题展开策略。
enum BrowseTitleExpand {
  /// 原位展开（列表/默认，保持既有契约）。
  inline,

  /// 网格弹层：实际溢出才在标题末侧预留「查看全名」，点击开模态弹层。
  modal,
}

class BrowseWorkTitle extends StatefulWidget {
  const BrowseWorkTitle({
    super.key,
    required this.title,
    this.style,
    this.compact = false,
    this.expand = BrowseTitleExpand.inline,
    this.translatedTitle,
  });
  final String title;
  final TextStyle? style;
  final bool compact;

  /// 展开策略：inline（默认）原位展开；modal（网格）溢出时开全名弹层。
  final BrowseTitleExpand expand;

  /// 可用译名（NetMeta.netTitleTrans / OnlineWork.titleTranslation）。
  /// 仅弹层展示；为空或与原名相同时不出现。
  final String? translatedTitle;
  @override
  State<BrowseWorkTitle> createState() => _BrowseWorkTitleState();
}

class _BrowseWorkTitleState extends State<BrowseWorkTitle> {
  bool _expanded = false;
  final FocusNode _actionFocus = FocusNode();

  @override
  void didUpdateWidget(covariant BrowseWorkTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title) _expanded = false;
  }

  @override
  void dispose() {
    _actionFocus.dispose();
    super.dispose();
  }

  /// 网格行数：正常三行，大字沿用既有扩行规则（1.5× → 6 行）。
  int _gridLines(TextScaler scale) => scale.scale(14) / 14 >= 1.5 ? 6 : 3;

  /// 实际溢出判定：在**完整可用宽度**上一次性测（先测全宽，再决定是否
  /// 预留图标），展示宽度变化不会反过来影响判定 —— 无宽度反馈循环。
  /// 单次排版：maxLines + ellipsis，先读 didExceedMaxLines 再 dispose。
  bool _overflows(
    double maxWidth,
    TextStyle style,
    int lines,
    TextScaler scale,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: widget.title, style: style),
      textDirection: Directionality.of(context),
      locale: Localizations.localeOf(context),
      textScaler: scale,
      maxLines: lines,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth);
    final exceeded = painter.didExceedMaxLines;
    painter.dispose();
    return exceeded;
  }

  void _openModal() {
    // 捕获打开瞬间的不可变标题快照：State 可能在弹层期间被复用到别的行。
    final originalTitle = widget.title;
    final translated = widget.translatedTitle;
    final hasTranslation =
        translated != null &&
        translated.trim().isNotEmpty &&
        translated != originalTitle;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text('完整标题', style: theme.textTheme.titleMedium),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(sheetContext).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SelectableText(
                          originalTitle,
                          style: theme.textTheme.titleSmall,
                        ),
                        if (hasTranslation) ...[
                          const SizedBox(height: 12),
                          Text(
                            '译名',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 4),
                          SelectableText(
                            translated,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ).then((_) {
      // 关闭后焦点回到标题动作，不落在页面根。
      if (mounted) _actionFocus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    final style =
        widget.style ??
        Theme.of(context).textTheme.titleSmall ??
        const TextStyle();
    return LayoutBuilder(
      builder: (ctx, constraints) {
        final modal = widget.expand == BrowseTitleExpand.modal;
        final lines = modal
            ? _gridLines(scale)
            : (widget.compact ? 3 : (scale.scale(14) / 14 >= 1.5 ? 6 : 4));
        final overflow = _overflows(constraints.maxWidth, style, lines, scale);

        // 原位展开路径：默认及列表卡片，契约不变。
        if (!modal) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                style: style,
                maxLines: _expanded ? null : lines,
                overflow: _expanded
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
              ),
              if (overflow || _expanded)
                TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    alignment: Alignment.centerLeft,
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  child: Text(_expanded ? '收起标题' : '展开全名'),
                ),
            ],
          );
        }

        // 网格弹层路径：短标题无动作，父级点击直达详情。
        if (!overflow) {
          return Text(
            widget.title,
            style: style,
            maxLines: lines,
            overflow: TextOverflow.ellipsis,
          );
        }
        // 单一可动作语义节点：container 合并后代，label 带实际标题；
        // 48dp 图标是惰性绘制字形（无独立焦点/按钮语义），
        // 点击仍落在同一个外层 InkWell（标题区与图标区同一动作）。
        return Semantics(
          container: true,
          button: true,
          label: '查看全名：${widget.title}',
          onTap: _openModal,
          child: ExcludeSemantics(
            child: InkWell(
              focusNode: _actionFocus,
              onTap: _openModal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: style,
                      maxLines: lines,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  SizedBox(
                    width: 48,
                    height: 48,
                    // 标题末侧 48dp 命中区内的惰性字形；tooltip 仅视觉。
                    child: Tooltip(
                      message: '查看全名',
                      excludeFromSemantics: true,
                      child: Icon(
                        Icons.read_more,
                        size: 20,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class WorkCodeBadge extends StatelessWidget {
  const WorkCodeBadge({super.key, required this.code});
  final String code;
  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .58),
        borderRadius: BorderRadius.circular(6),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text(
          code,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
  );
}
