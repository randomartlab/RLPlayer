import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/providers/update_provider.dart';
import 'package:kiko_local/src/utils/app_constants.dart';

/// 版本号一致性 + 新旧比较（T-D06 的前置）。
void main() {
  test('kAppVersion 与 pubspec.yaml 的 version 一致（防漂移）', () {
    // flutter test 的工作目录是项目根，直接读 pubspec 比对。
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(
      r'^version:\s*v?(\d+\.\d+\.\d+)',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec 里没解析到 version');
    expect(
      kAppVersion,
      match!.group(1),
      reason:
          '发版只改了 pubspec 没改 kAppVersion：'
          '更新红点会拿旧版本比，可能永远提示或永远不提示',
    );
  });

  group('isNewerVersion', () {
    test('逐段比较，不是字符串比较', () {
      // 字符串比较会在 patch 进位时判错：'1.10.0' < '1.9.0'。
      expect(isNewerVersion('1.9.0', '1.10.0'), isTrue);
      expect(
        isNewerVersion('1.9.0', '1.10.0'),
        isTrue,
        reason: '字符串比较会给出 false，这里必须是 true',
      );
      expect(isNewerVersion('1.7.2', '1.7.3'), isTrue);
      expect(isNewerVersion('1.7.2', '1.8.0'), isTrue);
      expect(isNewerVersion('1.7.2', '2.0.0'), isTrue);
      expect(isNewerVersion('1.7.2', '1.7.2'), isFalse, reason: '同版本不算新版');
      expect(isNewerVersion('1.7.2', '1.7.1'), isFalse, reason: '更旧不算新版');
    });

    test('容忍 v 前缀与 build 号（GitHub tag 常写 v1.7.3）', () {
      expect(isNewerVersion('1.7.2', 'v1.7.3'), isTrue);
      expect(isNewerVersion('v1.7.2', '1.7.3'), isTrue);
      expect(isNewerVersion('1.7.2', '1.7.3+61'), isTrue);
    });

    test('任一解析不出时返回 false，不拿猜测值提示用户', () {
      expect(
        isNewerVersion('1.7.2', 'release-1.8'),
        isFalse,
        reason:
            '服务端改了 tag 格式时宁可不提示，也不要误报"有新版"'
            '让用户白跑一趟下载',
      );
      expect(isNewerVersion('', '1.8.0'), isFalse);
      expect(isNewerVersion('1.7.2', ''), isFalse);
      expect(isNewerVersion('1.7', '1.8.0'), isFalse);
    });
  });

  group('AppVersion.tryParse', () {
    test('三种写法都认', () {
      expect(AppVersion.tryParse('1.7.2'), const AppVersion(1, 7, 2));
      expect(AppVersion.tryParse('v1.7.2'), const AppVersion(1, 7, 2));
      expect(AppVersion.tryParse('1.7.2+59'), const AppVersion(1, 7, 2));
    });

    test('解析不出返回 null', () {
      expect(AppVersion.tryParse(''), isNull);
      expect(AppVersion.tryParse('latest'), isNull);
    });
  });
}
