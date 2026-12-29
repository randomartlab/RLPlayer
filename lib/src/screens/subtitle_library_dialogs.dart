/// 字幕库的对话框与动作层（T-H10）。
///
/// 从 Tab 里拆出来的原因：Tab 只管列表与选择状态，导入/改名/移动这些
/// 都要跳页或弹窗，混在一起会让一个文件同时背两套职责。
library;

import 'package:flutter/material.dart';

import '../providers/subtitle_library_provider.dart';
import '../services/subtitle_library_service.dart';
import '../services/subtitle_matcher.dart';
import '../utils/ui_tokens.dart';
import '../widgets/responsive_sheet.dart';
import 'folder_picker_screen.dart';
import 'subtitle_load_actions.dart';
import 'subtitle_preview_screen.dart';

export 'subtitle_load_actions.dart' show confirmDestructive;

/// 导入入口：四种方式。
Future<void> showImportSheet(
  BuildContext context,
  SubtitleLibraryProvider library,
) async {
  await showResponsiveSheet<void>(
    context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.description_outlined),
            title: const Text('字幕文件（可多选）'),
            subtitle: const Text('挑一个 .lrc / .srt / .vtt / .ass 收进库'),
            onTap: () {
              Navigator.of(ctx).pop();
              _pickAndImport(
                context,
                library,
                extensions: {...matchSubtitleExtensions, '.txt'},
                hint: '只列出可导入的字幕文件',
                onPicked: (paths) => library.importFiles(paths),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.folder_copy_outlined),
            title: const Text('整个文件夹'),
            subtitle: const Text('递归读取，自动按作品整理，保留不同字幕版本'),
            onTap: () {
              Navigator.of(ctx).pop();
              _pickDirectoryAndImport(
                context,
                library,
                hint: '选定目录后点下方按钮',
                onPicked: (path) => library.importFolderOf(path),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.inventory_2_outlined),
            title: const Text('ZIP 压缩包（可多选）'),
            subtitle: const Text('支持多个作品、ZIP 内嵌套 ZIP；可暂停后继续'),
            onTap: () {
              Navigator.of(ctx).pop();
              _pickAndImport(
                context,
                library,
                extensions: const {'.zip'},
                hint: '只列出 .zip 压缩包',
                onPicked: (paths) => library.importSources(paths),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.content_paste_outlined),
            title: const Text('粘贴文本'),
            subtitle: const Text('把歌词/字幕文本直接粘进来存成 .lrc'),
            onTap: () {
              Navigator.of(ctx).pop();
              _pasteAndImport(context, library);
            },
          ),
        ],
      ),
    ),
  );
}

/// 更多菜单：优先级、目录、指引。
Future<void> showLibraryMenu(
  BuildContext context,
  SubtitleLibraryProvider library, {
  required void Function(bool) onSelectMode,
}) async {
  final root = await library.currentRoot();
  if (!context.mounted) return;
  await showResponsiveSheet<void>(
    context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SwitchListTile(
            title: const Text('字幕库优先于同目录字幕'),
            subtitle: const Text('关掉则音轨旁边的字幕先用'),
            value: library.libraryFirst,
            onChanged: (v) {
              library.setLibraryFirst(v);
              Navigator.of(ctx).pop();
            },
          ),
          ListTile(
            leading: const Icon(Icons.drive_folder_upload_outlined),
            title: const Text('改保存目录'),
            subtitle: Text(
              '当前：$root',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () {
              Navigator.of(ctx).pop();
              _changeRoot(context, library);
            },
          ),
          ListTile(
            leading: const Icon(Icons.checklist_outlined),
            title: const Text('使用指引'),
            onTap: () {
              Navigator.of(ctx).pop();
              showLibraryGuide(context);
            },
          ),
          ListTile(
            leading: const Icon(Icons.sync),
            title: const Text('安全重建索引'),
            subtitle: const Text('校验成功后切换；失败继续使用原索引'),
            onTap: () {
              Navigator.of(ctx).pop();
              library.rebuild();
            },
          ),
          ListTile(
            leading: const Icon(Icons.select_all_outlined),
            title: const Text('多选删除'),
            onTap: () {
              Navigator.of(ctx).pop();
              onSelectMode(true);
            },
          ),
        ],
      ),
    ),
  );
}

/// 使用指引（T-H10 最后一项）。
Future<void> showLibraryGuide(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: const Text('字幕库怎么用'),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: const [
            _GuideLine(
              '两种字幕都会出现在这里：一类是你导入到字幕库的（可改名、移动、删除）；'
              '另一类是本来就放在音频旁边的（标「音轨同目录」，只索引，'
              '不改动你音频目录里的文件）。',
            ),
            _GuideLine(
              '导入的字幕与音频文件是解耦的：重新扫描、音频改名、换目录都不会丢，'
              '所以散在压缩包里的字幕建议导入进来。',
            ),
            _GuideLine(
              '字幕库的当前保存目录可在「更多 → 更改保存目录」中查看，'
              '你可以直接在系统文件管理器里往里丢文件，回到本页下拉刷新就收得到。'
              '按 RJ 号建子目录，播放时会自动按曲名匹配。',
            ),
            _GuideLine('播放时优先用哪一个，可在「更多」里切换。'),
            _GuideLine('想让某条字幕跟着某首歌：条目菜单里选「加载为字幕」。'),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}

class _GuideLine extends StatelessWidget {
  const _GuideLine(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: UiSpacing.medium),
    child: Text(text, style: Theme.of(context).textTheme.bodySmall),
  );
}

/// 单条字幕的操作。
Future<void> showEntryMenu(
  BuildContext context,
  SubtitleLibraryProvider library,
  SubtitleEntry entry, {
  required VoidCallback onChanged,
}) async {
  final fromLibrary = entry.source == SubtitleSource.library;
  await showResponsiveSheet<void>(
    context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.visibility_outlined),
            title: const Text('预览'),
            onTap: () {
              Navigator.of(ctx).pop();
              openSubtitlePreview(context, entry);
            },
          ),
          loadSubtitleTile(context, path: entry.path, displayName: entry.name),
          if (!fromLibrary)
            ListTile(
              enabled: false,
              leading: const Icon(Icons.lock_outline),
              title: const Text('改名 / 移动 / 删除不可用'),
              subtitle: const Text('它在你的音频目录里，改了会破坏与音轨的同目录关系'),
            ),
          if (fromLibrary)
            ListTile(
              leading: const Icon(Icons.link),
              title: const Text('关联作品 / 设为优先版本'),
              subtitle: Text(entry.workKey ?? '尚未关联作品'),
              onTap: () async {
                Navigator.of(ctx).pop();
                final ctrl = TextEditingController(text: entry.workKey ?? '');
                final value = await showDialog<String>(
                  context: context,
                  builder: (dialog) => AlertDialog(
                    scrollable: true,
                    title: const Text('关联作品'),
                    content: TextField(
                      controller: ctrl,
                      decoration: const InputDecoration(
                        labelText: 'RJ / BJ / VJ 作品号',
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(dialog).pop(),
                        child: const Text('取消'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.of(dialog).pop(ctrl.text),
                        child: const Text('保存'),
                      ),
                    ],
                  ),
                );
                ctrl.dispose();
                if (value != null) {
                  try {
                    await library.bindToWork(entry, value);
                  } catch (e) {
                    if (context.mounted) _toast(context, '$e');
                  }
                }
              },
            ),
          if (fromLibrary)
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('改名'),
              onTap: () {
                Navigator.of(ctx).pop();
                _rename(context, library, entry);
              },
            ),
          if (fromLibrary)
            ListTile(
              leading: const Icon(Icons.drive_file_move_outline),
              title: const Text('移动到…'),
              onTap: () {
                Navigator.of(ctx).pop();
                _move(context, library, entry);
              },
            ),
          if (fromLibrary)
            ListTile(
              leading: Icon(
                Icons.delete_outline,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(
                '删除',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                _deleteOne(context, library, entry);
              },
            ),
        ],
      ),
    ),
  );
  onChanged();
}

Future<void> openSubtitlePreview(
  BuildContext context,
  SubtitleEntry entry,
) async {
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (context) => SubtitlePreviewScreen(
        source: SubtitlePreviewSource(filePath: entry.path, title: entry.name),
      ),
    ),
  );
}

// 「加载为字幕」的实现与确认框都在 subtitle_load_actions.dart（预览页共用）。

// ---- 内部：挑路径 + 执行导入 ----

Future<void> _pickAndImport(
  BuildContext context,
  SubtitleLibraryProvider library, {
  required Set<String> extensions,
  required String hint,
  required Future<SubtitleImportResult> Function(List<String>) onPicked,
}) async {
  final root = await library.currentRoot();
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (ctx) => FolderPickerScreen(
        title: '选择要导入的文件',
        initialPath: _parentOf(root),
        fileExtensions: extensions,
        fileHint: hint,
        onFilesPicked: (paths) {
          Navigator.of(ctx).pop();
          _runImport(context, () => onPicked(paths));
        },
      ),
    ),
  );
}

Future<void> _pickDirectoryAndImport(
  BuildContext context,
  SubtitleLibraryProvider library, {
  required String hint,
  required Future<SubtitleImportResult> Function(String) onPicked,
}) async {
  final root = await library.currentRoot();
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (ctx) => FolderPickerScreen(
        title: '选择字幕文件夹',
        confirmLabel: '把这个目录收进字幕库',
        initialPath: _parentOf(root),
        fileHint: hint,
        onDirectoryPicked: (path) => _runImport(context, () => onPicked(path)),
      ),
    ),
  );
}

/// 执行导入并按**返回值**提示。
///
/// 不能读 provider 的 error 字段：导入内部会 refresh()，那一步把 error
/// 重置成 null，失败也会被提示成「导入完成」。这类静默失败比慢一点更难查。
Future<void> _runImport(
  BuildContext context,
  Future<SubtitleImportResult> Function() body,
) async {
  final SubtitleImportResult result;
  try {
    result = await body();
  } catch (e) {
    if (context.mounted) _toast(context, '导入失败：$e');
    return;
  }
  if (!context.mounted) return;
  _toast(
    context,
    '${result.summary}${result.failed.isEmpty ? '' : ' · ${result.failed.first}'}',
  );
}

Future<void> _pasteAndImport(
  BuildContext context,
  SubtitleLibraryProvider library,
) async {
  final nameCtrl = TextEditingController();
  final bodyCtrl = TextEditingController();
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: const Text('粘贴文本存为字幕'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: nameCtrl,
            decoration: const InputDecoration(labelText: '文件名（可不写扩展）'),
          ),
          const SizedBox(height: UiSpacing.small),
          TextField(
            controller: bodyCtrl,
            maxLines: 8,
            decoration: const InputDecoration(
              labelText: '字幕内容',
              hintText: '[00:01.00]第一句',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('存入字幕库'),
        ),
      ],
    ),
  );
  final name = nameCtrl.text;
  final text = bodyCtrl.text;
  nameCtrl.dispose();
  bodyCtrl.dispose();
  if (confirmed != true) return;
  final result = await library.importText(content: text, name: name);
  if (!context.mounted) return;
  _toast(
    context,
    result.failed.isNotEmpty ? '未存入：${result.failed.first}' : result.summary,
  );
}

Future<void> _changeRoot(
  BuildContext context,
  SubtitleLibraryProvider library,
) async {
  final current = await library.currentRoot();
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (ctx) => FolderPickerScreen(
        title: '选择字幕库目录',
        confirmLabel: '用这个目录',
        initialPath: current,
        fileHint:
            '建议用一个空目录或你已有的字幕目录；'
            '换目录后原目录里的文件不会自动搬走，仍留在原处。',
        onDirectoryPicked: (path) async {
          try {
            await library.changeRoot(path);
            if (!context.mounted) return;
            _toast(context, '字幕库目录已改为 $path');
          } catch (e) {
            if (context.mounted) _toast(context, '切换未完成：$e');
          }
        },
      ),
    ),
  );
}

Future<void> _rename(
  BuildContext context,
  SubtitleLibraryProvider library,
  SubtitleEntry entry,
) async {
  final ctrl = TextEditingController(
    text: entry.name.substring(0, entry.name.length - entry.extension.length),
  );
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: const Text('改名'),
      content: TextField(
        controller: ctrl,
        decoration: InputDecoration(hintText: '扩展名 ${entry.extension} 会保留'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('确定'),
        ),
      ],
    ),
  );
  final value = ctrl.text;
  ctrl.dispose();
  if (confirmed != true) return;
  final renamed = await library.rename(entry, value);
  if (!context.mounted) return;
  _toast(
    context,
    renamed == null ? (library.error ?? '改名失败') : '已改名为 ${renamed.name}',
  );
}

Future<void> _move(
  BuildContext context,
  SubtitleLibraryProvider library,
  SubtitleEntry entry,
) async {
  final folders = await library.folders();
  if (!context.mounted) return;
  final target = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: SizedBox(
        height: 320,
        child: ListView(
          children: [
            ListTile(
              leading: const Icon(Icons.home_outlined),
              title: const Text('字幕库根目录'),
              onTap: () => Navigator.of(ctx).pop(''),
            ),
            for (final folder in folders)
              if (folder != entry.directory)
                ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(folder),
                  onTap: () => Navigator.of(ctx).pop(folder),
                ),
          ],
        ),
      ),
    ),
  );
  if (target == null) return;
  final moved = await library.move(entry, target);
  if (!context.mounted) return;
  _toast(
    context,
    moved == null
        ? (library.error ?? '移动失败')
        : '已移动到 ${target.isEmpty ? '库根' : target}',
  );
}

Future<void> _deleteOne(
  BuildContext context,
  SubtitleLibraryProvider library,
  SubtitleEntry entry,
) async {
  final ok = await confirmDestructive(
    context,
    title: '删除「${entry.name}」',
    body: '真删字幕库目录里的这个文件，删完不可恢复。',
  );
  if (!ok || !context.mounted) return;
  final removed = await library.delete(entry);
  if (!context.mounted) return;
  _toast(context, removed ? '已删除' : '文件已不在，顺手从列表清掉了');
}

String _parentOf(String path) {
  final i = path.lastIndexOf('/');
  return i <= 0 ? '/' : path.substring(0, i);
}

void _toast(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
    );
}
