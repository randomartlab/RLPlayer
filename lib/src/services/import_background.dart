import 'dart:io';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_log.dart';

/// Runtime requests happen only when the user starts an import. The foreground
/// service and CPU lock end in finally; no permanent background task is enabled.
class ImportBackground {
  static const _channel = MethodChannel('dev.rlplayer/import');
  bool _active = false;
  Future<void> start(void Function() pause) async {
    if (!Platform.isAndroid) return;
    await Permission.notification.request();
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'pauseImport') pause();
    });
    await _channel.invokeMethod<bool>('start');
    _active = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('subtitle_background_exemption_asked') != true &&
          !await Permission.ignoreBatteryOptimizations.isGranted) {
        await prefs.setBool('subtitle_background_exemption_asked', true);
        await Permission.ignoreBatteryOptimizations.request();
      }
    } catch (e) {
      AppLog.instance.warn('Import', '电池优化豁免未授予，使用前台服务继续：${e.runtimeType}');
    }
  }

  void update(String text) {
    if (!_active) return;
    _channel.invokeMethod<void>('progress', {'text': text}).catchError((
      Object e,
    ) {
      AppLog.instance.warn('Import', '通知更新失败：${e.runtimeType}');
    });
  }

  Future<void> stop() async {
    if (!_active) return;
    _active = false;
    _channel.setMethodCallHandler(null);
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {}
  }
}
