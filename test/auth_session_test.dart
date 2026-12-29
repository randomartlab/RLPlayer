import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';

/// 登录态保持（2026-10-05 修复）的确定性回归测试。
///
/// 此前 `switchHost(host)` 省略 token 会把 `_token` 直接置 null，
/// 于是 `withLoginHost` / `fetchWorkReviews` 的
/// `finally { api.switchHost(prev) }` 一执行，会话内后续所有直连
/// `api.*` 的请求都退化成游客；冷启动恢复时又用业务端点
/// `/api/favourites` 校验，401/403 就把有效 token 从加密存储删掉。
void main() {
  test('queued requests keep origin credentials when sources change, including trailing slash roots', () async {
    final requests = <RequestOptions>[];
    final client = Dio();
    final api = KikoeruApiService(client: client)
      ..init('https://source-a.example/', 'token-a');
    addTearDown(api.close);
    client.interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
      requests.add(request);
      handler.resolve(Response(
        requestOptions: request,
        statusCode: 200,
        data: <String, dynamic>{'works': [], 'pagination': <String, dynamic>{}},
      ));
    }));
    final oldRequest = api.getWorks();
    api.switchHost('https://source-b.example/', 'token-b');
    await oldRequest;
    await api.getWorks();
    expect(requests[0].uri.origin, 'https://source-a.example');
    expect(requests[0].headers['Authorization'], 'Bearer token-a');
    expect(requests[1].uri.origin, 'https://source-b.example');
    expect(requests[1].headers['Authorization'], 'Bearer token-b');
    api.forgetToken('https://source-a.example/');
    api.switchHost('https://source-a.example');
    await api.getWorks();
    expect(requests.last.headers.containsKey('Authorization'), isFalse);
  });

  group('会话按 host 记忆', () {
    test('切到未登录过的镜像 = 游客，切回来自动接上原会话', () {
      final api = KikoeruApiService()..init('api.asmr.one', 'tok-one');
      expect(api.token, 'tok-one');

      api.switchHost('api.asmr-100.com');
      expect(api.token, isNull, reason: '该镜像从未登录，应为游客');

      api.switchHost('api.asmr.one');
      expect(api.token, 'tok-one', reason: '记忆过的会话必须自动恢复');
    });

    test('借登录镜像办事后切回原 host，不会把原会话丢掉', () {
      final api = KikoeruApiService()..init('api.asmr.one', 'tok-one');
      final prev = api.host; // withLoginHost 记录的原 host

      api.switchHost(prev, 'tok-one'); // 切到登录镜像（带 token）
      api.switchHost(prev); // finally 恢复：不带 token（旧实现 = 置 null）

      expect(api.token, 'tok-one');
    });

    test('传空串 = 显式以游客身份访问，并忘记该 host 的会话', () {
      final api = KikoeruApiService()..init('api.asmr.one', 'tok-one');
      api.switchHost('api.asmr.one', '');
      expect(api.token, isNull);

      api.switchHost('https://api.asmr.one');
      expect(api.token, isNull, reason: '显式登出后不应再自动接回');
    });

    test('host 规范化不影响记忆（api.x 与 https://api.x 同一会话）', () {
      final api = KikoeruApiService()..init('api.asmr.one', 'tok-one');
      api.switchHost('api.asmr-100.com', 'tok-100');
      expect(api.token, 'tok-100');
      expect(
        KikoeruApiService.normalizeHost('api.asmr.one'),
        'https://api.asmr.one',
      );
      api.switchHost('https://api.asmr.one');
      expect(api.token, 'tok-one');
    });

    test('forgetToken 清除指定 host 的会话', () {
      final api = KikoeruApiService()..init('api.asmr.one', 'tok-one');
      api.forgetToken('api.asmr.one');
      expect(api.token, isNull);
      api.switchHost('api.asmr.one');
      expect(api.token, isNull);
    });

    test('logout 只掉当前 host，不影响其他镜像已登录会话', () {
      final api = KikoeruApiService()..init('api.asmr.one', 'tok-one');
      api.switchHost('api.asmr-200.com', 'tok-200');
      api.logout(); // 当前 host = asmr-200
      expect(api.token, isNull);
      api.switchHost('api.asmr.one');
      expect(api.token, 'tok-one', reason: '另一镜像的会话不能被连带清掉');
    });
  });

  group('官方站判定', () {
    test('api.asmr.* 含镜像，自建/本地不算', () {
      expect(KikoeruApiService.isOfficialHost('https://api.asmr.one'), isTrue);
      expect(KikoeruApiService.isOfficialHost('api.asmr-300.com'), isTrue);
      expect(KikoeruApiService.isOfficialHost('localhost:8888'), isFalse);
      expect(
        KikoeruApiService.isOfficialHost('my-kikoeru.example.com'),
        isFalse,
      );
      expect(KikoeruApiService.isOfficialHost(null), isFalse);
    });
  });
}
