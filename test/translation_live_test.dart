import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/translation_service.dart';

/// 真连网回归（**默认跳过**，需要时 `RLPLAYER_LIVE_TEST=1 flutter test`）。
///
/// 存在的理由：v1.7.3 的翻译故障本质是「端点静默返回空」，纯离线单测只能验证
/// 解析形状，验证不了端点今天还活着。这条把它变成可随时跑的实测。
/// 默认跳过是为了离线/弱网环境下 `flutter test` 不会因此红掉。
void main() {
  final enabled = Platform.environment.containsKey('RLPLAYER_LIVE_TEST');
  final skip = enabled ? false : '需要 RLPLAYER_LIVE_TEST=1 才跑（会真连网）';

  setUp(TranslationService.clearCache);

  test('日文标题 → 中文译文（不是 skip 也不是 error）', () async {
    final (tag, payload) = await TranslationService.attemptOne(
      'サークル名 作品タイトル 第01話',
    );
    expect(tag, TranslationService.okTag, reason: '端点返回 $payload');
    expect(payload, isNotEmpty);
  }, skip: skip);

  test('英文长评论 → 分句按顺序全部拼接（旧正则只取一段会截断）', () async {
    final long = List.generate(
      30,
      (i) => 'This is sentence number ${i + 1} of a long review body.',
    );
    final (tag, payload) = await TranslationService.attemptOne(long.join(' '));
    expect(tag, TranslationService.okTag, reason: '端点返回 $payload');
    // 末句必须在结果里：证明拼接完整。
    expect(payload, contains('30'));
  }, skip: skip);

  test('批量 12 条文件树名 → 多数成功且不误判端点故障', () async {
    final names = List.generate(
      12,
      (i) => 'Track ${i + 1} ~English Title~.flac',
    );
    final batch = await TranslationService.translateBatchDetailed(names);
    expect(batch.attempted, 12);
    expect(batch.unavailable, isFalse, reason: batch.firstError ?? '');
    expect(batch.translatedCount, greaterThanOrEqualTo(8));
  }, skip: skip);

  test('日文标题译回中文后不得被当成 skip', () async {
    // 回归保护：一旦拿 isMostlyChinese(译文) 判「无需译」，所有译文（目标
    // 语言就是中文）都会被误判成 skip，表现为「翻译乬了但一句都不显示」。
    final (tag, payload) = await TranslationService.attemptOne('Hello World');
    expect(tag, TranslationService.okTag, reason: '端点返回 $payload');
    expect(
      TranslationService.isMostlyChinese(payload),
      isTrue,
      reason: '译文确实应主要为中文——正因如此不能拿它当 skip 依据',
    );
  }, skip: skip);

  test('超过单次上限只送上限内的条数（不谎称全部完成）', () async {
    // attempted / truncated 由输入规模决定，与网络成败无关；放这里跑
    // 只是为了不在离线套件里白白发请求。
    final names = List.generate(5, (i) => 'Cap item number $i');
    final batch = await TranslationService.translateBatchDetailed(
      names,
      maxItems: 2,
    );
    expect(batch.attempted, 2);
    expect(batch.truncated, isTrue);
  }, skip: skip);
}
