import 'dart:async';
import 'package:flutter/foundation.dart';
import '../services/download_service.dart';

class DownloadProvider extends ChangeNotifier {
  DownloadProvider(this.service) {
    service.addListener(_onChanged);
  }
  final DownloadService service;
  String? initializationError;
  List<DownloadTask> get tasks => service.tasks;
  bool get isDownloading => tasks.any(
    (t) =>
        t.status == DownloadStatus.queued || t.status == DownloadStatus.running,
  );
  Future<void> initialize() async {
    try {
      await service.initialize();
      initializationError = null;
      notifyListeners();
    } catch (_) {
      initializationError = '下载记录读取失败，请检查存储目录';
      notifyListeners();
    }
  }

  void _onChanged() => notifyListeners();
  void cancel(DownloadTask task) => service.cancel(task);
  void remove(DownloadTask task) => service.remove(task);
  void clearFinished() => service.clearFinished();
  Future<void> retry(DownloadTask task) => service.retry(task);
  @override
  void dispose() {
    service.removeListener(_onChanged);
    unawaited(service.close());
    super.dispose();
  }
}
