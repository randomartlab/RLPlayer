import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'app_directories.dart';

final defaultStorageRoot = AppDirectories.browseRoot;
const _channel = MethodChannel('dev.rlplayer/storage');

/// A visible directory is not proof of recursive access under scoped storage.
bool requiresAllFilesAccess(
  String path, {
  required int sdk,
  required bool granted,
  Iterable<String> privateRoots = const [],
}) {
  if (sdk < 30 || granted) return false;
  final normalized = path
      .replaceAll(r'\', '/')
      .replaceFirst(RegExp(r'/+$'), '');
  if (privateRoots.any((r) => normalized == r || normalized.startsWith('$r/')))
    return false;
  return normalized == '/sdcard' ||
      normalized.startsWith('/sdcard/') ||
      normalized == '/storage' ||
      normalized.startsWith('/storage/');
}

Future<bool> needsAllFilesAccess(String path) async {
  if (!Platform.isAndroid) return false;
  final info = await _channel.invokeMapMethod<String, dynamic>('accessStatus');
  if (info == null) throw StateError('无法确认存储权限，请重试');
  return requiresAllFilesAccess(
    path,
    sdk: info['sdk'] as int,
    granted: info['allFiles'] == true,
    privateRoots: (info['privateRoots'] as List? ?? []).cast<String>(),
  );
}

Future<bool> canListDirectory(String path) async {
  try {
    await for (final _ in Directory(path).list(followLinks: false)) {
      break;
    }
    return true;
  } catch (e) {
    debugPrint('[Storage] 目录不可读: $path');
    return false;
  }
}

Future<bool> ensureStorageAccess(String path) async {
  if (!Platform.isAndroid) return canListDirectory(path);
  if (await needsAllFilesAccess(path)) {
    await Permission.manageExternalStorage.request();
    if (await needsAllFilesAccess(path)) return false;
  }
  if (await canListDirectory(path)) return true;
  await Permission.storage.request();
  return !await needsAllFilesAccess(path) && await canListDirectory(path);
}

Future<bool> ensureStoragePermission() =>
    ensureStorageAccess(defaultStorageRoot);
