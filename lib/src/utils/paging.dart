/// 分页导航的纯计算（T-E06 页码条 / T-D01 换成分页）。
///
/// 抽出来单测的理由：页码条最容易错的两处是"当前页越界"和"页多时限窗
/// 算错导致首/末页点不到"，而它们只在特定 totalPages 下出现（第 1 页、
/// 最后一页、总页数正好等于窗宽），装机翻列表很难碰到，必须钉住。
library;

/// 把请求页号夹进 [1, total]。
///
/// total < 1 视为只有 1 页（服务端 pagination 缺失时 totalPages 会推成 0，
/// 直接夹会得到 0，而 0 不是合法页号 —— 请求会失败或返回空）。
int clampPage(int page, int total) {
  final last = total < 1 ? 1 : total;
  if (page < 1) return 1;
  if (page > last) return last;
  return page;
}

/// 页码条要渲染的序列，null 表示省略号。
///
/// 规则：首页、末页、当前页及其左右 [radius] 邻居恒在；其余用省略号占位，
/// 并且**只在真的跳过了页时**才插省略号（否则第 1、2 页之间会出现一个
/// 没有意义的点）。
List<int?> pageWindow({
  required int current,
  required int total,
  int radius = 1,
}) {
  if (total < 1) return const [1];
  final page = clampPage(current, total);
  final wanted = <int>{1, total};
  for (var offset = -radius; offset <= radius; offset++) {
    final candidate = page + offset;
    if (candidate >= 1 && candidate <= total) wanted.add(candidate);
  }
  final sorted = wanted.toList()..sort();
  final out = <int?>[];
  for (var i = 0; i < sorted.length; i++) {
    if (i > 0 && sorted[i] - sorted[i - 1] > 1) out.add(null);
    out.add(sorted[i]);
  }
  return out;
}

/// 相邻页是否可走（上一页/下一页按钮的禁用判据）。
bool canGoPrevious(int current, int total) => clampPage(current, total) > 1;

bool canGoNext(int current, int total) => clampPage(current, total) < total;
