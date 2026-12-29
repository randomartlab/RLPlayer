import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/utils/paged_request_gate.dart';

/// 陈旧响应竞态闸门（E-D03）与分页去重合并的回归。
void main() {
  group('PagedRequestGate', () {
    test('最新一次 begin 才是 current', () {
      final gate = PagedRequestGate();
      final first = gate.begin();
      final second = gate.begin();
      expect(gate.isCurrent(first), isFalse);
      expect(gate.isCurrent(second), isTrue);
    });

    test('invalidate 后在途结果一律作废（换条件/刷新）', () {
      final gate = PagedRequestGate();
      final token = gate.begin();
      gate.invalidate();
      expect(gate.isCurrent(token), isFalse);
      expect(gate.isCurrent(gate.begin()), isTrue);
    });

    test('模拟：旧分类请求晚到，不得覆盖新分类结果', () {
      final gate = PagedRequestGate();
      final oldToken = gate.begin(); // 分类 A 第 1 页发出
      gate.invalidate(); // 用户切到分类 B
      final newToken = gate.begin(); // 分类 B 第 1 页发出

      final responses = [newToken, oldToken]; // 网络乱序：B 先回，A 后回
      final accepted = <int>[];
      for (final token in responses) {
        if (gate.isCurrent(token)) accepted.add(token);
      }
      expect(accepted, [newToken]);
    });
  });

  group('mergePagedItems', () {
    test('跨页重复 id 只保留一次，且保持原有位置', () {
      final page1 = ['A', 'B', 'C'];
      final page2 = ['C', 'D', 'E']; // C 因服务端排序漂移交错重复
      final merged = mergePagedItems(page1, page2, idOf: (String item) => item);
      expect(merged, ['A', 'B', 'C', 'D', 'E']);
    });

    test('id 为 null 的条目一律保留（不误删）', () {
      final merged = mergePagedItems<String?>(
        [null],
        [null, 'X'],
        idOf: (item) => item,
      );
      expect(merged, [null, null, 'X']);
    });

    test('空 incoming 不改动原列表', () {
      final merged = mergePagedItems(
        ['A', 'B'],
        <String>[],
        idOf: (String item) => item,
      );
      expect(merged, ['A', 'B']);
    });
  });
}
