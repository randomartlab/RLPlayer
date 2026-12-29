import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/subtitle_library_provider.dart';
import '../../services/subtitle_library_service.dart';
import '../../utils/ui_tokens.dart';
import 'lyric_view.dart';

/// 字幕调轴（T-B01）：±5s 滑杆 + ±100/±500ms 快捷 + 重置 + 另存 .lrc。
///
/// 交互照 kikoflu 的做法：滑杆 -5000..5000ms（200 档，每档 50ms），
/// 快捷按钮按 ±100/±500，另存走字幕库。
///
/// 偏移改在 [LyricController] 上而不是重新解析字幕文件：控制器是播放器
/// 与悬浮歌词共用的那一个实例，改它两处同时生效；改文件要重读重解析，
/// 而且拉一次滑杆就写一次盘。
class SubtitleOffsetSheet extends StatefulWidget {
  const SubtitleOffsetSheet({
    super.key,
    required this.controller,
    required this.sourcePath,
    required this.sourceName,
    this.overwritesLibraryEntry = false,
    this.persistOffset,
  });

  final LyricController controller;

  /// 保存时一并持久化「本音轨 + 本字幕」的调轴（按音轨分开存，换字幕不沿用）。
  final Future<void> Function(int offsetMs)? persistOffset;

  /// 当前字幕的来源路径（另存时靠它推断作品号）。
  ///
  /// 用构造参数而不是静态字段：静态值要靠 dispose 清理，一旦这条路径上
  /// 抛异常没走到 dispose，上一次的字幕来源就会跟着带到下一次。
  final String sourcePath;

  /// 当前字幕的显示名（在线字幕没有本地文件名时，用它决定落盘名）。
  final String sourceName;

  /// 当前字幕是否已在字幕库里（true → 另存是**覆盖同一份文件**，
  /// 按钮必须说"更新"而不是"存入"，否则用户以为多了一份、实际是被替换）。
  final bool overwritesLibraryEntry;

  /// 弹出。返回 true = 用户另存成功（调用方可据此提示）。
  static Future<bool?> show(
    BuildContext context, {
    required LyricController controller,
    required String sourcePath,
    required String sourceName,
    bool overwritesLibraryEntry = false,
    Future<void> Function(int offsetMs)? persistOffset,
  }) {
    return showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SubtitleOffsetSheet(
        controller: controller,
        sourcePath: sourcePath,
        sourceName: sourceName,
        overwritesLibraryEntry: overwritesLibraryEntry,
        persistOffset: persistOffset,
      ),
    );
  }

  @override
  State<SubtitleOffsetSheet> createState() => _SubtitleOffsetSheetState();
}

class _SubtitleOffsetSheetState extends State<SubtitleOffsetSheet> {
  bool _saving = false;
  String? _saveError;

  /// 本页打开时的偏移起点（用于"取消时回滚"）。
  ///
  /// 必须可写：另存成功后要把它推到当前值，否则 dispose 的回滚会把
  /// 刚存进文件的轴又改回去（屏幕上显示的和文件里的不一致）。
  /// 不能写成 late final —— 二次赋值会直接抛 LateInitializationError。
  late Duration _enteredAt;

  static const int _maxMs = 5000;

  @override
  void initState() {
    super.initState();
    _enteredAt = widget.controller.offset;
  }

  @override
  void dispose() {
    // 没另存就离开：回滚偏移。留下的话用户切回播放页会看到一条
    // "以为自己没改过"的字幕轴。
    if (_enteredAt != widget.controller.offset) {
      widget.controller.setOffset(_enteredAt);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final ms = controller.offset.inMilliseconds;
        final dropped = controller.droppedLines;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              UiSpacing.large,
              0,
              UiSpacing.large,
              UiSpacing.medium,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '字幕调轴',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    Text(
                      ms == 0 ? '未偏移' : '${ms > 0 ? '+' : ''}$ms ms',
                      style: Theme.of(
                        context,
                      ).textTheme.titleMedium?.copyWith(color: scheme.primary),
                    ),
                  ],
                ),
                const SizedBox(height: UiSpacing.xSmall),
                Text(
                  '正值 = 字幕往后推（字幕来得太早就加）',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: UiSpacing.medium),
                // 滑杆：两端图标按 kikoflu 的做法做出方向提示。
                Row(
                  children: [
                    Icon(
                      Icons.fast_rewind,
                      size: UiIconSize.small,
                      color: scheme.onSurfaceVariant,
                    ),
                    Expanded(
                      child: Slider(
                        value: ms.clamp(-_maxMs, _maxMs).toDouble(),
                        min: -_maxMs.toDouble(),
                        max: _maxMs.toDouble(),
                        divisions: _maxMs ~/ 50, // 每档 50ms
                        label: '$ms ms',
                        onChanged: (value) => controller.setOffset(
                          Duration(milliseconds: value.round()),
                        ),
                      ),
                    ),
                    Icon(
                      Icons.fast_forward,
                      size: UiIconSize.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
                const SizedBox(height: UiSpacing.small),
                Wrap(
                  spacing: UiSpacing.small,
                  runSpacing: UiSpacing.small,
                  alignment: WrapAlignment.center,
                  children: [
                    _StepButton(label: '-500', onTap: () => _nudge(-500)),
                    _StepButton(label: '-100', onTap: () => _nudge(-100)),
                    _StepButton(label: '重置', onTap: controller.resetOffset),
                    _StepButton(label: '+100', onTap: () => _nudge(100)),
                    _StepButton(label: '+500', onTap: () => _nudge(500)),
                  ],
                ),
                // 偏移把早于 0 的字幕推掉了必须说：不说就是"字幕少了几句"
                // 这种查不出原因的现象。
                if (dropped > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: UiSpacing.medium),
                    child: Row(
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          size: 18,
                          color: scheme.tertiary,
                        ),
                        const SizedBox(width: UiSpacing.xSmall),
                        Expanded(
                          child: Text(
                            '开头 $dropped 句被推到 0 之前，本次播放不再显示',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_saveError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: UiSpacing.medium),
                    child: Text(
                      _saveError!,
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: scheme.error),
                    ),
                  ),
                const SizedBox(height: UiSpacing.large),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(false),
                        child: const Text('取消'),
                      ),
                    ),
                    const SizedBox(width: UiSpacing.small),
                    Expanded(
                      flex: 2,
                      child: FilledButton.icon(
                        onPressed: (_saving || !controller.hasLyrics)
                            ? null
                            : _save,
                        icon: _saving
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.save_alt, size: 18),
                        label: Text(
                          widget.overwritesLibraryEntry
                              ? '更新字幕库里的这份 .lrc'
                              : '另存为 .lrc 到字幕库',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _nudge(int deltaMs) {
    final next = widget.controller.offset + Duration(milliseconds: deltaMs);
    widget.controller.setOffset(_clamp(next));
  }

  /// 快捷步进也要受 ±5s 上限约束：不约束的话连点十次能跑到 ±5s 之外，
  /// 而滑杆显示不出那个值（滑杆自己会 clamp，两边就打架了）。
  Duration _clamp(Duration value) {
    final ms = value.inMilliseconds;
    if (ms > _maxMs) return const Duration(milliseconds: _maxMs);
    if (ms < -_maxMs) return const Duration(milliseconds: -_maxMs);
    return value;
  }

  Future<void> _save() async {
    final controller = widget.controller;
    final lyrics = controller.rawLyrics?.shiftedBy(controller.offset);
    if (lyrics == null || lyrics.isEmpty) {
      setState(() => _saveError = '当前没有可保存的字幕内容');
      return;
    }
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final library = context.read<SubtitleLibraryProvider>();
      final entry = await saveAdjustedLyrics(
        lrcContent: lyrics.toLrc(),
        sourcePath: widget.sourcePath,
        // 在线字幕的 sourcePath 是 URL，basename 出来是一串无意义片段；
        // 那种情况下用音轨显示名，落盘后才匹配得上这条音轨。
        sourceName: widget.sourceName,
        db: library.dbProvider(),
      );
      if (!mounted) return;
      // 落盘成功了才把起点改成当前偏移：否则 dispose 里的回滚会把
      // 用户刚保存的那个轴改回去，屏幕上的字幕与文件内容不一致。
      _enteredAt = controller.offset;
      await widget.persistOffset?.call(controller.offset.inMilliseconds);
      debugPrint('[Subtitle] 调轴结果已另存 → ${entry.relativePath}');
      if (mounted) Navigator.of(context).pop(true);
    } on SubtitleLibraryException catch (e) {
      if (mounted) setState(() => _saveError = e.message);
    } catch (e) {
      if (mounted) setState(() => _saveError = '保存失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      label: Text(label),
      onPressed: onTap,
      visualDensity: VisualDensity.compact,
    );
  }
}
