import 'package:flutter/services.dart';

/// 复制（T-D07）与重复触发防抖（T-D09）的纯逻辑件。
///
/// 长按复制的 widget 在 `widgets/copyable_text.dart`：那个需要 ScaffoldMessenger
/// 与 SnackBar，留在 utils 会把这层（本应只依赖 services）拖进 material。

/// 复制到剪贴板。返回 false = 内容为空（调用方据此不提示"已复制"骗人）。
Future<bool> copyText(String? value) async {
  if (value == null || value.trim().isEmpty) return false;
  await Clipboard.setData(ClipboardData(text: value));
  return true;
}

/// 防抖标志：弹窗/网络动作"开过了就别再开"。
///
/// 对齐 KikoFlu `work_detail_screen.dart:61-62,262-266` 的 `_isOpening*`。
/// 要解决的问题不是"性能"，是**秒关**：连点两次会把同一个 sheet 开两层，
/// 用户看到的现象是"弹出又立刻消失"，且第二次点击的 sheet 关不掉。
class OpeningGuard {
  bool _busy = false;

  bool get busy => _busy;

  /// 占到令牌就执行；已被占用返回 null（不执行、不排队）。
  Future<T?> run<T>(Future<T> Function() body) async {
    if (_busy) return null;
    _busy = true;
    try {
      return await body();
    } finally {
      _busy = false;
    }
  }

  /// 同步版：返回 false 表示"已经在跑，这次忽略"。
  bool tryEnter() {
    if (_busy) return false;
    _busy = true;
    return true;
  }

  void exit() => _busy = false;
}
