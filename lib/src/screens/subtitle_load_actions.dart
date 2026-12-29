/// 字幕相关动作里被多个页面共用的部分（T-B07 手动加载 + 危险操作确认）。
///
/// 单独成文的原因：字幕库 Tab、字幕库对话框、字幕预览页都要用「加载为字幕」
/// 与确认框。放在任一侧都会让另外两侧互相 import。
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/audio_provider.dart';

/// 危险操作确认（删除等）。返回 true = 用户点头。
Future<bool> confirmDestructive(
  BuildContext context, {
  required String title,
  required String body,
  String confirmLabel = '删除',
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// 把某个文件设为当前播放音轨的字幕（T-B07）。
///
/// [path] 必须是本地绝对路径——播放器按路径读，在线预览那种"只有文本内容"
/// 的源走不了这条路（那种本来就有 subtitleUrl 自动加载）。
///
/// 已有字幕时先弹替换确认（kikoflu 同款做法）：静默换掉用户正在看的字幕
/// 是最容易被当成 bug 的交互。
Future<void> loadSubtitleFromFile(
  BuildContext context, {
  required String path,
  required String displayName,
}) async {
  final audio = context.read<AudioPlayerProvider>();
  final track = audio.currentTrack;
  if (track == null) {
    _toast(context, '先在播放页放一首，再选「加载为字幕」');
    return;
  }
  final existing = track.lyricPath ?? track.subtitlePath;
  if (existing != null && existing != path) {
    final replace = await confirmDestructive(
      context,
      title: '替换当前字幕？',
      body:
          '这条音轨已经有关联字幕（${_basename(existing)}）。\n'
          '换成「$displayName」会记住为这条音轨的手动关联，'
          '不改动扫描得到的同目录字幕。',
      confirmLabel: '替换',
    );
    if (!replace) return;
  }
  audio.setManualSubtitle(track.id, path);
  if (!context.mounted) return;
  _toast(context, '已用「$displayName」，并记住为这条音轨的字幕');
}

String _basename(String path) {
  final i = path.lastIndexOf('/');
  return i < 0 ? path : path.substring(i + 1);
}

void _toast(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
    );
}

/// 「加载为字幕」这个菜单项本身（三处入口共用同一段文案）。
Widget loadSubtitleTile(
  BuildContext context, {
  required String path,
  required String displayName,
}) {
  return ListTile(
    leading: const Icon(Icons.play_circle_outline),
    title: const Text('加载为字幕'),
    subtitle: Text(
      '给当前播放的音轨用 $displayName',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    onTap: () {
      Navigator.of(context).pop();
      loadSubtitleFromFile(context, path: path, displayName: displayName);
    },
  );
}
