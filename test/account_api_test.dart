import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/online_models.dart';
import 'package:kiko_local/src/services/kikoeru_api_service.dart';

Dio client(Future<Object?> Function(RequestOptions) handler) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (o, h) async {
        try {
          h.resolve(
            Response(
              requestOptions: o,
              data: await handler(o),
              statusCode: 200,
            ),
          );
        } catch (e) {
          h.reject(DioException(requestOptions: o, error: e));
        }
      },
    ),
  );
  return dio;
}

void main() {
  test(
    'file tree cache shares requests only within the same host and session',
    () async {
      var requests = 0;
      final api = KikoeruApiService(
        client: client((o) async {
          requests++;
          return [
            {
              'type': 'audio',
              'title': 'track-$requests.wav',
              'hash': '$requests',
            },
          ];
        }),
      )..init('http://cache.test', 'session-a');
      final first = api.getTracks(42);
      expect(identical(first, api.getTracks(42)), isTrue);
      expect((await first).single.title, 'track-1.wav');
      api.init('http://cache.test', 'session-b');
      expect((await api.getTracks(42)).single.title, 'track-2.wav');
      api.init('http://cache.test', 'session-a');
      expect((await api.getTracks(42)).single.title, 'track-1.wav');
      expect(
        (await api.getTracks(42, force: true)).single.title,
        'track-3.wav',
      );
      api.logout();
      expect((await api.getTracks(42)).single.title, 'track-4.wav');
      api.init('http://other.test', 'session-a');
      expect((await api.getTracks(42)).single.title, 'track-5.wav');
      api.close();
    },
  );
  test(
    'an obsolete failed file tree request cannot evict a newer refresh',
    () async {
      final old = Completer<Object?>();
      var requests = 0;
      final api = KikoeruApiService(
        client: client((o) async {
          if (++requests == 1) return old.future;
          return [
            {'type': 'audio', 'title': 'fresh.wav', 'hash': 'fresh'},
          ];
        }),
      )..init('http://cache.test');
      final first = api.getTracks(42);
      final failure = expectLater(first, throwsA(isA<DioException>()));
      expect((await api.getTracks(42, force: true)).single.title, 'fresh.wav');
      old.completeError(StateError('old request failed'));
      await failure;
      expect((await api.getTracks(42)).single.title, 'fresh.wav');
      expect(requests, 2);
      api.close();
    },
  );
  test(
    'reviews and playlists consume all server-capped pages, string totalCount',
    () async {
      final calls = <RequestOptions>[];
      final api = KikoeruApiService(
        client: client((o) async {
          calls.add(o);
          final page = o.queryParameters['page'] as int;
          final total = o.path.contains('get-playlists') ? 27 : 35;
          final start = (page - 1) * 12;
          return {
            o.path.contains('get-playlists') ? 'playlists' : 'works': [
              for (var n = start; n < start + 12 && n < total; n++)
                {'id': n + 1, 'title': 'work $n'},
            ],
            'pagination': {'pageSize': 12, 'totalCount': '$total'},
          };
        }),
      )..init('http://contract.test', 'test-session');
      expect((await api.getPlaylistWorks('saved')).length, 35);
      expect((await api.getAccountPlaylists()).length, 27);
      expect((await api.getMyReviewsAll()).length, 35);
      expect(
        calls.where((o) => o.path.endsWith('get-playlist-works')).length,
        3,
      );
    },
  );
  test(
    'unpaged metadata absence still requests later short pages; repeating page fails visibly',
    () async {
      final api = KikoeruApiService(
        client: client(
          (o) async => {
            'works': [
              {'id': 1},
            ],
          },
        ),
      )..init('contract.test');
      await expectLater(
        api.getPlaylistWorks('p'),
        throwsA(isA<KikoeruApiException>()),
      );
    },
  );
  test(
    'created ID is authoritative; add preserves prefixed work IDs; server failure is not success',
    () async {
      final calls = <RequestOptions>[];
      final api = KikoeruApiService(
        client: client((o) async {
          calls.add(o);
          if (o.path.endsWith('create-playlist'))
            return {
              'playlist': {'id': 'new-id'},
            };
          if (o.path.endsWith('add-works-to-playlist'))
            return {'success': false, 'error': 'forbidden'};
          return {};
        }),
      )..init('contract.test');
      expect(await api.createPlaylist(' New '), 'new-id');
      expect((calls.single.data as Map)['name'], 'New');
      await expectLater(
        api.addWorksToPlaylist('new-id', ['RJ123456']),
        throwsA(isA<KikoeruApiException>()),
      );
      expect(jsonDecode(jsonEncode(calls.last.data)), {
        'id': 'new-id',
        'works': ['RJ123456'],
      });
    },
  );
  test(
    'review snapshot explicitly clears one field while preserving other fields; self-host flags',
    () async {
      final calls = <RequestOptions>[];
      final api = KikoeruApiService(
        client: client((o) async {
          calls.add(o);
          return {'message': 'ok'};
        }),
      )..init('contract.test');
      await api.saveReviewProgress(
        31,
        progress: null,
        rating: 4,
        reviewText: 'keep',
      );
      expect(calls.single.data, {
        'work_id': 31,
        'progress': null,
        'rating': 4,
        'review_text': 'keep',
      });
      expect(calls.single.queryParameters, {
        'starOnly': false,
        'progressOnly': false,
      });
      calls.clear();
      api.init('api.asmr.one');
      await api.saveReviewProgress(
        31,
        progress: 'listening',
        rating: null,
        reviewText: 'keep',
      );
      expect(calls.single.queryParameters, isEmpty);
      expect((calls.single.data as Map)['progress'], 'listening');
      expect((calls.single.data as Map).containsKey('rating'), isTrue);
    },
  );
  test(
    'source identity and server work ID remain independent; userRating is personal rating',
    () {
      final w = OnlineWork.fromJson({
        'id': '998',
        'title': 'work',
        'source_id': 'BJ00123456',
        'userRating': 4,
        'rating': 2,
      });
      expect(w.id, 998);
      expect(w.rjCode, 'BJ123456');
      expect(w.myRating, 4);
    },
  );
  test(
    'download headers preserve official browser requirements without leaking credentials to raw hosts',
    () {
      final api = KikoeruApiService()
        ..init('https://api.asmr.one', 'test-session');
      expect(
        api.mediaHeadersFor(
          'https://api.asmr.one/api/cover/31',
        )['Authorization'],
        'Bearer test-session',
      );
      final raw = api.mediaHeadersFor('https://raw.kiko.example/media/file');
      expect(raw['User-Agent'], contains('Mozilla'));
      expect(raw['Referer'], 'https://www.asmr.one/');
      expect(raw.containsKey('Authorization'), isFalse);
      api.init('http://localhost:8888', 'local-session');
      expect(
        api.mediaHeadersFor('http://localhost:8888/api/media')['Authorization'],
        'Bearer local-session',
      );
      expect(api.mediaHeadersFor('http://localhost:8889/api/media'), isEmpty);
    },
  );
}
