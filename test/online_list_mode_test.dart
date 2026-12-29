import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/providers/online_provider.dart';

/// 列表模式可用性（T-D02）。
void main() {
  test('游客可用全部/热门，推荐需登录', () {
    expect(OnlineListMode.all.availableFor(false), isTrue);
    expect(
      OnlineListMode.popular.availableFor(false),
      isTrue,
      reason: '热门端点实测游客 200',
    );
    expect(
      OnlineListMode.recommended.availableFor(false),
      isFalse,
      reason: '该端点实测游客 401，置灰而不是加载出空白列表',
    );
    expect(OnlineListMode.recommended.availableFor(true), isTrue);
  });

  test('三个模式都有中文标签且互不重复（chips 直接渲染这个值）', () {
    final labels = OnlineListMode.values.map((m) => m.label).toList();
    expect(labels, ['全部', '热门', '推荐']);
    expect(labels.toSet().length, labels.length);
  });

  // 注：provider 的默认模式（_mode = all）不在这份单测里断言 ——
  // OnlineProvider 构造要 mirror + library，值本身是一行字面量，
  // 用一个"枚举顺序 == all"的断言去冒充它属于假测试（能过但不测那件事）。
}
