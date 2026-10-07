/// 分页请求竞态闸门（移植 kikoflu `PagedRequestGate` 思路）。
///
/// 解决的问题：快速切筛选/切排序/下拉刷新时，**先发出的旧请求会后返回**，
/// 于是新筛选条件下列表被旧结果覆盖（内容与分析不符），或用
/// `if (_loading) return` 把切换后的新请求直接吞掉（界面永远停在旧页）。
///
/// 用法：每次发起请求前 `final token = gate.begin();`，拿到结果后先判
/// `if (!gate.isCurrent(token)) return;` 再写入状态。任何"用户又变了条件"
/// 或"刷新"都调 `gate.invalidate()` 让在途结果作废。
class PagedRequestGate {
  int _serial = 0;

  /// 开始一次请求，返回本次的令牌。
  int begin() => ++_serial;

  /// 该令牌是否仍是最新一次请求。
  bool isCurrent(int token) => token == _serial;

  /// 主动作废当前在途请求（换条件/刷新/退出页面）。
  void invalidate() => _serial++;
}

/// 按 id 去重合并分页结果：保留已有条目位置，新条目按顺序补在尾部。
///
/// 为什么需要：滚动加载与刷新交错时，同一作品可能出现在两页里
/// （服务端排序在页间变化），列表出现重复卡片与 key 冲突异常。
List<T> mergePagedItems<T>(
  List<T> current,
  List<T> incoming, {
  required Object? Function(T item) idOf,
}) {
  final seen = current.map(idOf).toSet();
  final merged = <T>[...current];
  for (final item in incoming) {
    final id = idOf(item);
    if (id == null) {
      merged.add(item);
      continue;
    }
    if (seen.add(id)) merged.add(item);
  }
  return merged;
}
