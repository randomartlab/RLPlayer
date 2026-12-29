import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets/mini_player_visibility.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../providers/library_provider.dart';
import '../services/storage_permission.dart';
import '../widgets/storage_access_prompt.dart';
import '../utils/ui_tokens.dart';
import '../services/app_directories.dart';

/// MuMu 等模拟器的共享文件夹挂载点（9p，不走 Android FUSE 仲裁，
/// 对任意 App uid 可读写）。Mac 侧对应「MuMu 共享文件夹」。
const String mumuSharedPath = '/mnt/shared/MuMu12Shared';

/// 目录/文件选择器（M2：文件路径直访版；SAF 持久化 URI 随后续版本升级）。
///
/// 模拟器兼容：部分模拟器（MuMu Mac）的标准共享存储 /storage/emulated/0
/// 受 FUSE 限制对 App 不可见；此类环境自动回退到共享文件夹挂载点。
///
/// 两种用法（同一套权限实测与挂载回退，不再写第二份）：
/// - 默认：选一个目录设为扫描根目录（原行为，三处既有调用点不变）。
/// - 传 [onDirectoryPicked] / [onFilePicked]：只回传所选路径，由调用方决定
///   做什么（字幕库的「改保存目录」「导入字幕/压缩包」走这条）。
///   给了 [fileExtensions] 才列出目录里的文件供单选——字幕库导入需要它，
///   扫描根目录选择器不需要。
class FolderPickerScreen extends StatefulWidget {
  const FolderPickerScreen({
    super.key,
    this.title = '选择扫描根目录',
    this.confirmLabel = '将此目录设为扫描根目录',
    this.initialPath,
    this.onDirectoryPicked,
    this.fileExtensions,
    this.onFilePicked,
    this.fileHint,
    this.onFilesPicked,
  });

  final String title;
  final String confirmLabel;
  final String? initialPath;

  /// 非空 → 选定目录后只回调，不写扫描根目录、不触发重扫。
  final void Function(String path)? onDirectoryPicked;

  /// 非空 → 列出当前目录里匹配这些扩展名的文件（小写含点，如 '.zip'）。
  final Set<String>? fileExtensions;

  /// 点文件时的回调（给了 [fileExtensions] 必须给这个，否则列出来点不动）。
  final void Function(String path)? onFilePicked;

  /// 文件列表上方的一行说明（例如「只列出可导入的字幕文件」）。
  final String? fileHint;
  final void Function(List<String> paths)? onFilesPicked;

  @override
  State<FolderPickerScreen> createState() => _FolderPickerScreenState();
}

class _FolderPickerScreenState extends State<FolderPickerScreen> {
  String _currentPath = defaultStorageRoot;
  List<Directory> _subdirs = [];

  /// 当前目录里可挑的文件（只在调用方给了 fileExtensions 时填充）。
  List<File> _files = [];
  final Set<String> _selectedFiles = {};
  String? _error;
  bool _loading = true;

  /// 文件挑选模式：调用方给了扩展名与文件回调（此时底部按钮无意义）。
  bool get _fileMode =>
      widget.fileExtensions != null &&
      (widget.onFilePicked != null || widget.onFilesPicked != null);

  @override
  void initState() {
    super.initState();
    // 本页底部有主操作按钮（设为扫描根目录）→ 隐藏全局迷你条，
    // 防止遮挡确认按钮（2026-09-02 用户反馈）。
    MiniPlayerController.hold();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _detectInitialPath();
    });
  }

  @override
  void dispose() {
    MiniPlayerController.release();
    super.dispose();
  }

  /// 初始路径探测：调用方指定优先 → MuMu 共享文件夹（模拟器环境）→ 标准存储根。
  void _detectInitialPath() {
    final given = widget.initialPath;
    if (given != null && given.isNotEmpty) {
      _currentPath = given;
      while (!Directory(_currentPath).existsSync() && _currentPath != '/') {
        _currentPath = Directory(_currentPath).parent.path;
      }
      _open();
      return;
    }
    try {
      final shared = Directory(mumuSharedPath);
      if (shared.existsSync() &&
          shared.listSync(followLinks: false).isNotEmpty) {
        _currentPath = mumuSharedPath;
      }
    } catch (_) {
      // 共享挂载不存在（真机环境），用默认根目录。
    }
    _open();
  }

  Future<void> _open() async {
    setState(() {
      _error = null;
      _loading = true;
    });
    // 进入选择器前确保对当前目录有实际访问权限（实测而非权限标志位）。
    final granted = await requestStorageAccess(context, _currentPath);
    if (!mounted) return;
    if (!granted) {
      setState(() {
        _error = '无法读取存储目录\n请在系统设置中授予「所有文件访问」权限';
        _loading = false;
      });
      return;
    }
    try {
      final entries = <Directory>[];
      final picked = <File>[];
      // 只有调用方既给了扩展名又给了文件回调才列文件：否则列出来点不动。
      final wantFiles =
          widget.fileExtensions != null &&
          (widget.onFilePicked != null || widget.onFilesPicked != null);
      await for (final entity in Directory(
        _currentPath,
      ).list(followLinks: false)) {
        final base = entity.path.split('/').last;
        if (base.startsWith('.')) continue;
        if (entity is Directory) {
          entries.add(entity);
        } else if (entity is File && wantFiles) {
          final dot = base.lastIndexOf('.');
          final ext = dot < 0 ? '' : base.substring(dot).toLowerCase();
          if (widget.fileExtensions!.contains(ext)) picked.add(entity);
        }
      }
      entries.sort((a, b) => a.path.compareTo(b.path));
      picked.sort((a, b) => a.path.compareTo(b.path));
      debugPrint(
        '[KikoPick] 打开 $_currentPath → ${entries.length} 个子目录'
        '${wantFiles ? ' / ${picked.length} 个可选文件' : ''}',
      );
      setState(() {
        _subdirs = entries;
        _files = picked;
        _loading = false;
      });
    } catch (e) {
      debugPrint('[KikoPick] 读取失败 $_currentPath: $e');
      setState(() {
        _error = '无法读取目录：$e';
        _loading = false;
      });
    }
  }

  void _enter(Directory dir) {
    debugPrint('[KikoPick] 进入: ${dir.path}');
    _currentPath = dir.path;
    _open();
  }

  void _goUp() {
    final parent = Directory(_currentPath).parent.path;
    // 不越过共享挂载点与存储根。
    if (parent.length < _currentPath.length &&
        _currentPath != '/mnt/shared' &&
        (Platform.isMacOS || _currentPath != defaultStorageRoot)) {
      _currentPath = parent;
      _open();
    }
  }

  Future<void> _pickNative() async {
    try {
      final paths = await const MethodChannel('dev.rlplayer/desktop')
          .invokeListMethod<String>('pickPaths', {
            'files': _fileMode,
            'multiple': widget.onFilesPicked != null,
            'initialPath': _currentPath,
            'extensions': widget.fileExtensions
                ?.map((ext) => ext.replaceFirst('.', ''))
                .toList(),
          });
      if (!mounted || paths == null || paths.isEmpty) return;
      if (_fileMode) {
        if (widget.onFilesPicked != null) {
          widget.onFilesPicked!(paths);
        } else {
          widget.onFilePicked?.call(paths.first);
        }
      } else {
        _currentPath = paths.first;
        await _open();
        if (mounted && _error == null) await _selectCurrent();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('无法打开系统选择器：$error')));
      }
    }
  }

  Future<void> _selectCurrent() async {
    if (!await requestStorageAccess(context, _currentPath) || !mounted) return;
    // 回调模式：只把路径交回调用方，不写扫描根目录、不触发重扫。
    final onPicked = widget.onDirectoryPicked;
    if (onPicked != null) {
      onPicked(_currentPath);
      if (mounted) Navigator.of(context).pop();
      return;
    }
    final library = context.read<LibraryProvider>();
    final added = await library.addRoot(_currentPath);
    if (!mounted) return;
    if (!added) {
      final alreadyExists = library.roots.contains(_currentPath);
      if (alreadyExists) {
        // 已存在的根目录 → 直接触发重扫（避免"加了目录却不扫描"的死角）。
        unawaited(library.rescan());
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(alreadyExists ? '该目录已在扫描根目录中，开始重新扫描' : '目录不可用'),
          duration: const Duration(seconds: 2),
        ),
      );
      Navigator.of(context).pop();
      return;
    }
    unawaited(library.rescan());
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已添加 $_currentPath，开始扫描'),
          duration: const Duration(seconds: 2),
        ),
      );
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (Platform.isMacOS)
            TextButton.icon(
              onPressed: _pickNative,
              icon: const Icon(Icons.folder_open),
              label: Text(_fileMode ? '从 Finder 选择文件' : '从 Finder 选择文件夹'),
            ),
          IconButton(
            icon: const Icon(Icons.arrow_upward),
            tooltip: '上一级',
            onPressed: _goUp,
          ),
        ],
      ),
      // 路径栏 + 快捷入口移到 body 顶部（大字体下固定 84 高的
      // AppBar bottom 会溢出挤压列表，实机反馈 2026-09-02：
      // 80 字体缩放下目录列表被挤没且无法上拉）。
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              UiSpacing.medium,
              UiSpacing.small,
              UiSpacing.medium,
              0,
            ),
            child: Text(
              _currentPath,
              style: Theme.of(context).textTheme.bodySmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: UiSpacing.small,
              vertical: UiSpacing.xSmall,
            ),
            child: Wrap(
              spacing: UiSpacing.small,
              runSpacing: UiSpacing.xSmall,
              children: [
                if (Platform.isMacOS) ...[
                  for (final shortcut in [
                    (Icons.home_outlined, '个人目录', AppDirectories.home),
                    (
                      Icons.music_note_outlined,
                      '音乐',
                      p.join(AppDirectories.home, 'Music'),
                    ),
                    (
                      Icons.download_outlined,
                      '下载',
                      p.join(AppDirectories.home, 'Downloads'),
                    ),
                    (Icons.usb_outlined, '外置磁盘', '/Volumes'),
                  ])
                    _QuickChip(
                      icon: shortcut.$1,
                      label: shortcut.$2,
                      active: _currentPath == shortcut.$3,
                      onTap: () {
                        _currentPath = shortcut.$3;
                        _open();
                      },
                    ),
                ] else ...[
                  _QuickChip(
                    icon: Icons.folder_shared_outlined,
                    label: '共享文件夹',
                    active: _currentPath == mumuSharedPath,
                    onTap: () {
                      _currentPath = mumuSharedPath;
                      _open();
                    },
                  ),
                ],
                if (!Platform.isMacOS)
                  _QuickChip(
                    icon: Icons.smartphone,
                    label: '内部存储',
                    active: _currentPath == defaultStorageRoot,
                    onTap: () {
                      _currentPath = defaultStorageRoot;
                      _open();
                    },
                  ),
              ],
            ),
          ),
          Expanded(child: _buildBody(context)),
        ],
      ),
      // 文件挑选模式不显示底部按钮：那一刻没有"选中的目录"可言（用户是在
      // 挑文件），而按钮若仍可点就会走默认分支把当前目录**加成扫描根目录并
      // 触发重扫**——用户只是想导个字幕，不该顺手改了库的扫描范围。
      bottomNavigationBar: widget.onFilesPicked != null
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton.icon(
                  onPressed: _selectedFiles.isEmpty
                      ? null
                      : () => widget.onFilesPicked!(List.of(_selectedFiles)),
                  icon: const Icon(Icons.file_download_outlined),
                  label: Text('导入 ${_selectedFiles.length} 个文件'),
                ),
              ),
            )
          : _fileMode
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(UiSpacing.medium),
                child: Builder(
                  builder: (context) {
                    final blocked =
                        widget.onDirectoryPicked == null &&
                        isWholeStorageRoot(_currentPath);
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (blocked)
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: UiSpacing.small,
                            ),
                            child: Text(
                              '不能把整个内部存储设为扫描根，请进入具体文件夹后再添加',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                        FilledButton.icon(
                          onPressed: (_loading || _error != null || blocked)
                              ? null
                              : _selectCurrent,
                          icon: const Icon(Icons.add),
                          label: Text(widget.confirmLabel),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(UiSpacing.xLarge),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: UiSpacing.medium),
              FilledButton(onPressed: _open, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    // 文件模式：先列可挑的文件，再列子目录（继续下钻）。
    // 空判定必须两个都算：字幕文件常和音频混在一个没有子目录的文件夹里，
    // 只看 _subdirs 会把"有 8 个字幕可挑"显示成"此目录为空"。
    if (_files.isNotEmpty || widget.fileHint != null) {
      return _withFiles(context);
    }
    if (_subdirs.isEmpty) {
      // 空列表引导：模拟器环境下标准存储可能对 App 不可见。
      final isStandardRoot = _currentPath == defaultStorageRoot;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(UiSpacing.xLarge),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.folder_off_outlined,
                size: 48,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: UiSpacing.medium),
              Text(
                isStandardRoot && Platform.isAndroid
                    ? '此目录对应用不可见（模拟器存储限制）\n试试上方「共享文件夹」，或直接扫描当前目录'
                    : '此目录为空',
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    return ListView.builder(
      itemCount: _subdirs.length,
      itemBuilder: (context, index) {
        final dir = _subdirs[index];
        final name = dir.path.split('/').last;
        return ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: Text(name),
          onTap: () => _enter(dir),
        );
      },
    );
  }

  /// 文件模式：先列可挑的文件，再列子目录（要继续下钻）。
  Widget _withFiles(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      children: [
        if (widget.fileHint != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              UiSpacing.medium,
              UiSpacing.small,
              UiSpacing.medium,
              0,
            ),
            child: Text(
              widget.fileHint!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (_files.isEmpty && _subdirs.isEmpty)
          Padding(
            padding: const EdgeInsets.all(UiSpacing.xLarge),
            child: Text(
              '此目录没有可导入的文件',
              style: Theme.of(context).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ),
        for (final file in _files)
          ListTile(
            dense: true,
            leading: Icon(
              Icons.subtitles_outlined,
              size: 20,
              color: scheme.tertiary,
            ),
            title: Text(
              p.basename(file.path),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: widget.onFilesPicked == null
                ? null
                : Checkbox(
                    value: _selectedFiles.contains(file.path),
                    onChanged: (value) => setState(() {
                      value == true
                          ? _selectedFiles.add(file.path)
                          : _selectedFiles.remove(file.path);
                    }),
                  ),
            onTap: () {
              if (widget.onFilesPicked != null) {
                setState(() {
                  _selectedFiles.contains(file.path)
                      ? _selectedFiles.remove(file.path)
                      : _selectedFiles.add(file.path);
                });
              } else {
                widget.onFilePicked?.call(file.path);
              }
            },
          ),
        for (final dir in _subdirs)
          ListTile(
            dense: true,
            leading: const Icon(Icons.folder_outlined),
            title: Text(dir.path.split('/').last),
            onTap: () => _enter(dir),
          ),
      ],
    );
  }
}

class _QuickChip extends StatelessWidget {
  const _QuickChip({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ActionChip(
      avatar: Icon(
        icon,
        size: UiIconSize.small,
        color: active ? scheme.onPrimary : scheme.primary,
      ),
      label: Text(label),
      visualDensity: VisualDensity.compact,
      backgroundColor: active ? scheme.primary : null,
      labelStyle: TextStyle(color: active ? scheme.onPrimary : null),
      onPressed: onTap,
    );
  }
}
