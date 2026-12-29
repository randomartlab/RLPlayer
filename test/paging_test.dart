import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/utils/paging.dart';

/// 分页导航纯计算（T-E06 / T-D01）。
void main() {
  group('clampPage', () {
    test('夹进 [1, total]', () {
      expect(clampPage(0, 10), 1);
      expect(clampPage(-3, 10), 1);
      expect(clampPage(11, 10), 10);
      expect(clampPage(4, 10), 4);
    });

    test('total 缺失（0/负）时视为 1 页，不会夹出非法页号 0', () {
      // 服务端 pagination 缺失时 totalPages 会推成 0；直接夹会得到 0，
      // 而 page=0 的请求要么失败要么返回空列表 —— 用户看到的是白屏。
      expect(clampPage(1, 0), 1);
      expect(clampPage(5, 0), 1);
      expect(clampPage(3, -1), 1);
    });
  });

  group('pageWindow', () {
    test('页少时全列出，没有省略号', () {
      expect(pageWindow(current: 1, total: 3), [1, 2, 3]);
      expect(pageWindow(current: 2, total: 3), [1, 2, 3]);
    });

    test('首页态：不插无意义省略号（1 与 2 之间没有跳过页）', () {
      expect(pageWindow(current: 1, total: 20), [1, 2, null, 20]);
    });

    test('末页态同理', () {
      expect(pageWindow(current: 20, total: 20), [1, null, 19, 20]);
    });

    test('中间态保留左右邻居 + 首末页', () {
      expect(pageWindow(current: 10, total: 20), [
        1,
        null,
        9,
        10,
        11,
        null,
        20,
      ]);
    });

    test('当前页越界时按夹住后的页号开窗', () {
      expect(pageWindow(current: 99, total: 20), [1, null, 19, 20]);
      expect(pageWindow(current: 0, total: 20), [1, 2, null, 20]);
    });

    test('首末页恒可达（窗宽再窄也不能把它们挤掉）', () {
      for (var page = 1; page <= 30; page++) {
        final window = pageWindow(current: page, total: 30);
        final pages = window.whereType<int>();
        expect(pages.first, 1, reason: '第 $page 页时首页点不到');
        expect(pages.last, 30, reason: '第 $page 页时末页点不到');
      }
    });

    test('total=1 时只有一个页码', () {
      expect(pageWindow(current: 1, total: 1), [1]);
    });

    test('省略号只出现在真有跳页处（不出现连续两个）', () {
      for (var page = 1; page <= 25; page++) {
        final window = pageWindow(current: page, total: 25);
        for (var i = 1; i < window.length; i++) {
          expect(
            window[i] == null && window[i - 1] == null,
            isFalse,
            reason: '第 $page 页出现连续省略号',
          );
        }
      }
    });

    test('radius 可调宽', () {
      expect(pageWindow(current: 5, total: 50, radius: 2), [
        1,
        null,
        3,
        4,
        5,
        6,
        7,
        null,
        50,
      ]);
    });
  });

  group('相邻页可走性', () {
    test('第 1 页没有上一页、最后一页没有下一页', () {
      expect(canGoPrevious(1, 10), isFalse);
      expect(canGoPrevious(2, 10), isTrue);
      expect(canGoNext(10, 10), isFalse);
      expect(canGoNext(9, 10), isTrue);
    });

    test('只有一页时两个方向都禁用', () {
      expect(canGoPrevious(1, 1), isFalse);
      expect(canGoNext(1, 1), isFalse);
    });

    test('total 未知（0）时不许往前翻（否则按钮点了必失败）', () {
      expect(canGoNext(1, 0), isFalse);
    });
  });
}
