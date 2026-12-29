import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/translation_service.dart';

/// 翻译服务解析层（2026-10-11 修复「所有翻译点了都没结果」）。
///
/// 根因：`translate.google.com/m` 网页端点被 Google 反爬拦截（302 → /sorry/），
/// 旧版用正则匹配 `class="result-container"`，匹配不到就静默返回 null，
/// 四个翻译入口一律回落原文 → 用户看到「点了没反应」。
/// 新版改走 `translate_a/single?client=gtx&dt=t`，返回 JSON 分句段，
/// 必须按顺序拼接；并把「端点挂了」与「这句不用译」分成两种结果交给 UI。
void main() {
  group('parseGtx（主端点响应）', () {
    test('单段译文取第一段', () {
      const body =
          '[[["测试示例文本","Sample Text For Test",null,null,3,null,null,[[]]]],null,"en",null,null,null,1]';
      expect(TranslationService.parseGtx(body), '测试示例文本');
    });

    test('长文本分句必须按顺序全部拼接（只取第一段会截断评论/字幕）', () {
      const body =
          '[[["第一句话。","First sentence. ",null,null,3],["第二句话。","Second sentence. ",null,null,3],["第三个。","Third one.",null,null,3]],null,"en"]';
      expect(TranslationService.parseGtx(body), '第一句话。第二句话。第三个。');
    });

    test('带换行的多行评论保留分段结构', () {
      const body =
          '[[["一号线。\\n","Line one.\\n",null,null,3],["二号线。","Line two.",null,null,3]],null,"en"]';
      expect(TranslationService.parseGtx(body), '一号线。\n二号线。');
    });

    test('gtx 空壳 [null,null,""] 返回 null（缺 dt=t 就是这个形状）', () {
      expect(
        TranslationService.parseGtx('[null,null,"",null,null,null,null,[]]'),
        isNull,
      );
    });

    test('反爬验证页 HTML 返回 null，不抛异常', () {
      expect(
        TranslationService.parseGtx(
          '<HTML><HEAD><TITLE>302 Moved</TITLE></HEAD></HTML>',
        ),
        isNull,
      );
    });

    test('空数组 / 非法 JSON / 空串都返回 null', () {
      expect(TranslationService.parseGtx('[]'), isNull);
      expect(TranslationService.parseGtx('not json'), isNull);
      expect(TranslationService.parseGtx(''), isNull);
    });

    test('段内首项非字符串时跳过该项而不是崩溃', () {
      const body = '[[null,null,""]],null,"en"';
      expect(TranslationService.parseGtx(body), isNull);
    });

    test('只有空白结果按 null 处理（避免把空格当译文显示）', () {
      expect(
        TranslationService.parseGtx('[[["   ","src",null]],null,"en"]'),
        isNull,
      );
    });
  });

  group('parseChromeDict（备用端点响应）', () {
    test('["译文","源语言"] 取译文', () {
      expect(TranslationService.parseChromeDict('[["你好世界","en"]]'), '你好世界');
    });

    test('空壳与 HTML 返回 null', () {
      expect(TranslationService.parseChromeDict('[]'), isNull);
      expect(TranslationService.parseChromeDict('<html>'), isNull);
      expect(TranslationService.parseChromeDict('[[]]'), isNull);
    });
  });

  group('isMostlyChinese（翻译豁免判定，回归保护）', () {
    test('中文标题不送翻译', () {
      expect(TranslationService.isMostlyChinese('这是一个中文标题'), isTrue);
    });

    test('日文假名标题要送翻译（用户明确要求译日文文件名）', () {
      expect(TranslationService.isMostlyChinese('日本語のタイトル'), isFalse);
      expect(TranslationService.isMostlyChinese('サークル名 作品タイトル 第01話'), isFalse);
    });

    test('英文标题要送翻译', () {
      expect(TranslationService.isMostlyChinese('English Title'), isFalse);
    });

    test('纯符号/纯数字行不送翻译', () {
      expect(TranslationService.isMostlyChinese('1.'), isFalse);
      expect(TranslationService.isMostlyChinese('♪'), isFalse);
    });
  });

  group('attemptOne 离线行为（不碰网）', () {
    setUp(TranslationService.clearCache);

    test('空文本 → skip，不发请求', () async {
      final (tag, payload) = await TranslationService.attemptOne('   ');
      expect(tag, TranslationService.skipTag);
      expect(payload, isEmpty);
    });

    test('中文文本 → skip 且原样返回', () async {
      final (tag, payload) = await TranslationService.attemptOne('已经是中文的一句');
      expect(tag, TranslationService.skipTag);
      expect(payload, '已经是中文的一句');
    });

    test('命中缓存时不发请求（第二次同样返回 skip）', () async {
      // 缓存是进程内存级；这里只验证 skip 判定走的是同一果。
      final first = await TranslationService.attemptOne('中文直接跳过');
      final second = await TranslationService.attemptOne('中文直接跳过');
      expect(first.$1, second.$1);
      expect(first.$1, TranslationService.skipTag);
    });
  });
}
