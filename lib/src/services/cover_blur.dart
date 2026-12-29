import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 封面高斯模糊（T-H03 通知栏封面的模糊版）。
///
/// **失败模式必须是"没图"，不是"清晰图"**：防社死一旦糊不住还照原样显示，
/// 比没有封面严重得多（用户开这个功能就是为了不让别人瞥见封面内容）。
/// 所以下面任何一步出错都返回 null，调用方据此不挂 artUri。
///
/// 为什么不用 flutter_blur：通知栏是系统视图，只吃一张图片 URI，
/// BackdropFilter/ImageFiltered 那类渲染期模糊对它无效。
abstract final class CoverBlur {
  /// 通知栏封面缩到这条边长再模糊：通知栏显示尺寸很小，
  /// 原图（常见 1000px+ 封面）在手机上解码+高斯会卡主线程。
  static const int _maxEdge = 320;
  static const int _radius = 14;

  static final Map<String, String?> _cache = {};

  /// 输入本地封面路径或 http URL（URL 由调用方先落到本地），输出模糊后的本地文件。
  static Future<String?> blurFile(String sourcePath) async {
    final cached = _cache[sourcePath];
    if (cached != null) return cached;
    try {
      final file = File(sourcePath);
      if (!await file.exists()) return _remember(sourcePath, null);
      final bytes = await file.readAsBytes();
      final out = await compute(_blurBytes, _BlurJob(bytes, _maxEdge, _radius));
      if (out == null) return _remember(sourcePath, null);
      final dir = await _cacheDir();
      // 文件名只由源路径决定：同一张封面永远落到同一个文件（天然幂等覆盖）。
      // 之前掺进 DateTime.now().minute 会让每过一分钟就多出一个新文件，
      // 缓存目录只增不减，而临时目录里的旧模糊图没人清。
      final target = File(p.join(dir.path, 'blur-${sourcePath.hashCode}.png'));
      await target.writeAsBytes(out, flush: true);
      return _remember(sourcePath, target.path);
    } catch (e) {
      debugPrint('[Privacy] 封面模糊失败（按无封面处理）：$e');
      return _remember(sourcePath, null);
    }
  }

  static String? _remember(String key, String? value) {
    if (_cache.length > 60) _cache.clear(); // 只在增长时清理。
    _cache[key] = value;
    return value;
  }

  static Future<Directory> _cacheDir() async {
    final base = await getTemporaryDirectory();
    final dir = Directory(p.join(base.path, 'privacy_blur'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  @visibleForTesting
  static Uint8List? blurBytesForTest(
    List<int> bytes, {
    int maxEdge = _maxEdge,
    int radius = _radius,
  }) => _blurBytes(_BlurJob(bytes, maxEdge, radius));

  /// 缓存清空（测试与"重新登录换库"时用）。
  ///
  /// 原先这里还挂过一个 `blurFilter()`（返回 ImageFilter 给应用内封面用），
  /// 是死代码：应用内那层模糊直接在组件里写 ImageFiltered 就行，
  /// 服务层也不该 import dart:ui。
  static void clearCache() => _cache.clear();
}

class _BlurJob {
  const _BlurJob(this.bytes, this.maxEdge, this.radius);
  final List<int> bytes;
  final int maxEdge;
  final int radius;
}

/// 后台 isolate 里跑：解码 → 缩边 → 高斯 → 编 PNG。
Uint8List? _blurBytes(_BlurJob job) {
  try {
    final decoded = img.decodeImage(Uint8List.fromList(job.bytes));
    if (decoded == null) return null;
    var image = decoded;
    final longest = image.width > image.height ? image.width : image.height;
    if (longest > job.maxEdge) {
      final scale = job.maxEdge / longest;
      image = img.copyResize(
        image,
        width: (image.width * scale).round().clamp(1, job.maxEdge),
        height: (image.height * scale).round().clamp(1, job.maxEdge),
      );
    }
    image = img.gaussianBlur(image, radius: job.radius);
    return img.encodePng(image);
  } catch (_) {
    // 与外层一致：失败就返回 null，让调用方走"无封面"分支。
    return null;
  }
}
