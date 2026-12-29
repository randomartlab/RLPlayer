import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kiko_local/src/providers/library_provider.dart';
import 'package:kiko_local/src/providers/mirror_provider.dart';
import 'package:kiko_local/src/providers/online_provider.dart';
import 'package:kiko_local/src/services/local_library_database.dart';

class _Request {
  _Request(this.method, this.uri, this.authorization, this.body);

  final String method;
  final Uri uri;
  final String? authorization;
  final String body;
}

class _HeldResponse {
  final arrived = Completer<void>();
  final released = Completer<void>();

  void release() {
    if (!released.isCompleted) released.complete();
  }
}

/// Real loopback HTTP keeps separate account clients observable without
/// replacing MirrorProvider.api or depending on its implementation details.
class _Site {
  _Site(this.server, this.name);

  final HttpServer server;
  final String name;
  final requests = <_Request>[];
  final _holds = <String, _HeldResponse>{};
  final _allHolds = <_HeldResponse>[];
  final _handlers = <Future<void>>[];
  late final StreamSubscription<HttpRequest> _subscription;

  String get host => 'http://127.0.0.1:${server.port}';

  static Future<_Site> start(String name) async {
    final site = _Site(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      name,
    );
    site._subscription = site.server.listen((request) {
      site._handlers.add(site._respond(request));
    });
    return site;
  }

  _HeldResponse holdNext(String method, String path) {
    final held = _HeldResponse();
    _holds['$method $path'] = held;
    _allHolds.add(held);
    return held;
  }

  Future<void> _respond(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    final path = request.uri.path;
    requests.add(
      _Request(
        request.method,
        request.uri,
        request.headers.value(HttpHeaders.authorizationHeader),
        body,
      ),
    );
    final held = _holds.remove('${request.method} $path');
    if (held != null) {
      held.arrived.complete();
      await held.released.future;
    }
    final response = request.response;
    response.headers.contentType = ContentType.json;
    Object payload;
    final work = <String, Object>{
      'id': 42,
      'source_id': 'RJ000042',
      'title': '$name work',
    };
    if (path == '/api/auth/me') {
      if (request.method == 'POST') {
        final credentials = jsonDecode(body) as Map<String, dynamic>;
        payload = {
          'id': 7,
          'name': credentials['name'],
          'token': 'token-$name',
        };
      } else {
        payload = {'id': 7, 'name': '$name user'};
      }
    } else if (path == '/api/works' || path.startsWith('/api/search/')) {
      payload = {
        'works': [work],
        'pagination': {
          'currentPage': int.tryParse(request.uri.queryParameters['page'] ?? '') ?? 1,
          'totalPages': 8,
          'totalCount': 160,
        },
      };
    } else if (path == '/api/work/42') {
      payload = work;
    } else if (path == '/api/tracks/42') {
      payload = [
        {
          'type': 'audio',
          'title': '$name.mp3',
          'hash': '$name-hash',
          'mediaStreamUrl': '/api/media/stream/$name-node/01.mp3',
          'mediaDownloadUrl': '/api/media/download/$name-node/01.mp3',
        },
      ];
    } else if (path.startsWith('/api/media/') || path == '/api/cover/42') {
      response.headers.contentType = ContentType.text;
      response.write('$name:$path');
      await response.close();
      return;
    } else {
      response.statusCode = HttpStatus.notFound;
      payload = {'error': 'Unexpected fixture request: ${request.method} $path'};
    }
    response.write(jsonEncode(payload));
    await response.close();
  }

  Future<void> close() async {
    for (final held in _allHolds) {
      held.release();
    }
    try {
      await Future.wait(_handlers);
    } finally {
      await _subscription.cancel();
      await server.close(force: true);
    }
  }
}

Future<void> _until(ChangeNotifier notifier, bool Function() condition) async {
  if (condition()) return;
  final done = Completer<void>();
  void changed() {
    if (condition() && !done.isCompleted) done.complete();
  }
  notifier.addListener(changed);
  try {
    changed();
    await done.future.timeout(const Duration(seconds: 5));
  } finally {
    notifier.removeListener(changed);
  }
}

Future<String> _readUrl(
  String url, {
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final request = await client.getUrl(Uri.parse(url));
    headers.forEach((key, value) => request.headers.set(key, value));
    final response = await request.close();
    expect(response.statusCode, HttpStatus.ok);
    return await utf8.decoder.bind(response).join();
  } finally {
    client.close(force: true);
  }
}

Future<void> _expectWorksAt(MirrorProvider mirror, _Site site) async {
  final start = site.requests.length;
  final page = await mirror.api.getWorksFiltered(
    page: 2,
    pageSize: 4,
    nsfw: 1,
    subtitle: 1,
  );
  expect(page.works.single.title, '${site.name} work');
  expect(page.currentPage, 2);
  expect((await mirror.api.searchWorks('needle')).single.title, '${site.name} work');
  expect((await mirror.api.getWork(42)).title, '${site.name} work');
  final node = (await mirror.api.getTracks(42, force: true)).single;
  expect(node.title, '${site.name}.mp3');

  final paths = site.requests.skip(start).map((request) => request.uri.path);
  expect(paths, containsAll([
    '/api/works',
    '/api/search/needle',
    '/api/work/42',
    '/api/tracks/42',
  ]));
  final listRequest = site.requests.skip(start).first;
  expect(listRequest.uri.queryParameters, containsPair('page', '2'));
  expect(listRequest.uri.queryParameters, containsPair('nsfw', '1'));
  expect(listRequest.uri.queryParameters, containsPair('subtitle', '1'));

  for (final url in [
    mirror.api.coverUrl(42),
    mirror.api.streamUrl('plain-hash', '01.mp3'),
    mirror.api.downloadUrl('plain-hash', '01.mp3'),
    mirror.api.nodeStreamUrl(node),
    mirror.api.nodeDownloadUrl(node),
  ]) {
    final uri = Uri.parse(url);
    expect(uri.origin, site.host);
    expect(
      await _readUrl(url, headers: mirror.api.mediaHeadersFor(url)),
      '${site.name}:${uri.path}',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late List<MirrorProvider> mirrors;
  late List<_Site> sites;
  HttpOverrides? previousOverrides;

  setUp(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({'mirror_auto_select': false});
    // The plugin's in-memory platform also covers upgrade-status checks;
    // no MethodChannel reaches a real keychain or Android credential store.
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    mirrors = [];
    sites = [];
  });

  tearDown(() async {
    try {
      for (final mirror in mirrors.reversed) {
        mirror.dispose();
        mirror.api.close();
      }
      for (final site in sites.reversed) {
        await site.close();
      }
    } finally {
      HttpOverrides.global = previousOverrides;
    }
  });

  Future<_Site> site(String name) async {
    final value = await _Site.start(name);
    sites.add(value);
    return value;
  }

  Future<MirrorProvider> createMirror() async {
    final mirror = MirrorProvider();
    mirrors.add(mirror);
    await _until(mirror, () => !mirror.initializing);
    // Session restoration uses the asynchronous in-memory storage platform.
    // Drain that initialization before mutating the mirror list or logging in.
    await Future<void>.delayed(Duration.zero);
    expect(mirror.autoSelect, isFalse);
    return mirror;
  }

  void closeMirror(MirrorProvider mirror) {
    mirrors.remove(mirror);
    mirror.dispose();
    mirror.api.close();
  }

  test('works APIs and media follow, freeze, and immediately resume the selected source', () async {
    final a = await site('A');
    final b = await site('B');
    final mirror = await createMirror();
    expect(mirror.followSourceForWorks, isTrue);
    expect(await mirror.addMirror(a.host), isTrue);
    expect(await mirror.addMirror(b.host), isTrue);

    await mirror.pinMirror(a.host);
    await _expectWorksAt(mirror, a);
    await mirror.pinMirror(b.host);
    // Reusing a work ID must not reuse A's cached file tree at B.
    expect((await mirror.api.getTracks(42)).single.title, 'B.mp3');
    await _expectWorksAt(mirror, b);

    await mirror.setFollowSourceForWorks(false);
    await mirror.pinMirror(a.host);
    expect(mirror.activeHost, a.host);
    expect(mirror.worksHost, b.host);
    final aRequests = a.requests.length;
    await _expectWorksAt(mirror, b);
    expect(a.requests.length, aRequests);

    await mirror.setFollowSourceForWorks(true);
    expect(mirror.worksHost, a.host);
    await _expectWorksAt(mirror, a);
  });

  test('frozen source survives restart and deleting it persists a usable selected-source fallback', () async {
    final a = await site('A');
    final b = await site('B');
    final first = await createMirror();
    await first.addMirror(a.host);
    await first.addMirror(b.host);
    await first.pinMirror(a.host);
    await first.setFollowSourceForWorks(false);
    await first.pinMirror(b.host);
    closeMirror(first);

    final restarted = await createMirror();
    expect(restarted.followSourceForWorks, isFalse);
    expect(restarted.activeHost, b.host);
    expect(restarted.worksHost, a.host);
    await _expectWorksAt(restarted, a);
    await restarted.removeMirror(a.host);
    expect(restarted.followSourceForWorks, isFalse);
    expect(restarted.worksHost, b.host);
    expect(restarted.mirrors.any((entry) => entry.host == a.host), isFalse);
    await _expectWorksAt(restarted, b);
    closeMirror(restarted);

    final afterDeletion = await createMirror();
    expect(afterDeletion.followSourceForWorks, isFalse);
    expect(afterDeletion.activeHost, b.host);
    expect(afterDeletion.worksHost, b.host);
    expect(afterDeletion.mirrors.any((entry) => entry.host == a.host), isFalse);
    final aRequests = a.requests.length;
    await _expectWorksAt(afterDeletion, b);
    expect(a.requests.length, aRequests);
    await afterDeletion.setFollowSourceForWorks(true);
    closeMirror(afterDeletion);
    expect((await createMirror()).followSourceForWorks, isTrue);
  });

  test('account login never moves a frozen works client or sends another origin its token', () async {
    final a = await site('A');
    final b = await site('B');
    final mirror = await createMirror();
    await mirror.addMirror(a.host);
    await mirror.addMirror(b.host);
    await mirror.pinMirror(a.host);
    expect((await mirror.login('alice', 'fixture-password-A')).name, 'alice');
    await mirror.api.getWorksFiltered();
    expect(a.requests.last.authorization, 'Bearer token-A');

    await mirror.pinMirror(b.host);
    await mirror.api.getWorksFiltered();
    expect(b.requests.last.authorization, isNull);
    expect(Uri.parse(mirror.api.coverUrl(42)).queryParameters['token'], isNull);

    await mirror.pinMirror(a.host);
    await mirror.setFollowSourceForWorks(false);
    await mirror.pinMirror(b.host);
    final heldLogin = b.holdNext('POST', '/api/auth/me');
    final login = mirror.login('bob', 'fixture-password-B');
    addTearDown(() async {
      heldLogin.release();
      await login;
    });
    await heldLogin.arrived.future.timeout(const Duration(seconds: 5));
    try {
      expect(mirror.activeHost, b.host);
      expect(mirror.worksHost, a.host);
      // Check while B's login is in flight, not just after finally restores A.
      await _expectWorksAt(mirror, a);
      expect(a.requests.last.authorization, 'Bearer token-A');
      expect(Uri.parse(mirror.api.coverUrl(42)).queryParameters['token'], 'token-A');
    } finally {
      heldLogin.release();
      await login;
    }
    await mirror.api.getWorksFiltered();
    expect(a.requests.last.authorization, 'Bearer token-A');
    expect(mirror.worksHost, a.host);

    await mirror.setFollowSourceForWorks(true);
    await mirror.api.getWorksFiltered();
    expect(b.requests.last.authorization, 'Bearer token-B');
    expect(Uri.parse(mirror.api.coverUrl(42)).queryParameters['token'], 'token-B');
    await mirror.pinMirror(a.host);
    await mirror.api.getWork(42);
    expect(a.requests.last.authorization, 'Bearer token-A');
    expect(a.requests.where((request) => request.authorization == 'Bearer token-B'), isEmpty);
    expect(b.requests.where((request) => request.authorization == 'Bearer token-A'), isEmpty);
    final postedLogin = b.requests.singleWhere((request) => request.method == 'POST');
    expect(postedLogin.authorization, isNull);
    expect(jsonDecode(postedLogin.body), {
      'name': 'bob',
      'password': 'fixture-password-B',
    });
  });

  test('a frozen in-flight page cannot replace the new source after follow is reenabled', () async {
    final a = await site('A');
    final b = await site('B');
    final mirror = await createMirror();
    await mirror.addMirror(a.host);
    await mirror.addMirror(b.host);
    await mirror.pinMirror(a.host);
    final raw = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(raw.close);
    await LocalLibraryDatabase.runMigrations(raw, from: 1, to: 16, withBaseTables: true);
    final library = LibraryProvider.forDatabase(LocalLibraryDatabase.fromDatabase(raw));
    addTearDown(library.dispose);
    await library.ready;
    final online = OnlineProvider(mirror: mirror, library: library);
    addTearDown(online.dispose);
    await online.goToPage(1);
    await online.goToPage(4);
    expect((await online.getWorkDetail(42)).title, 'A work');
    await mirror.setFollowSourceForWorks(false);

    final heldPage = a.holdNext('GET', '/api/works');
    final oldPage = online.goToPage(5);
    addTearDown(() async {
      heldPage.release();
      await oldPage;
    });
    await heldPage.arrived.future.timeout(const Duration(seconds: 5));
    final aRequests = a.requests.length;
    await mirror.pinMirror(b.host);
    await Future<void>.delayed(Duration.zero);
    expect(online.currentPage, 4);
    expect(online.works.single.title, 'A work');
    expect(online.loading, isTrue);
    expect(a.requests.length, aRequests);
    expect(b.requests, isEmpty);

    try {
      await mirror.setFollowSourceForWorks(true);
      await _until(online, () => !online.loading && online.works.any((work) => work.title == 'B work'));
      expect(online.currentPage, 1);
      // Same numeric ID at an unrelated server must invalidate detail cache.
      expect((await online.getWorkDetail(42)).title, 'B work');
    } finally {
      heldPage.release();
      await oldPage;
    }
    expect(online.works.single.title, 'B work');
    expect(online.currentPage, 1);
    expect(online.error, isNull);
    expect((await online.getWorkDetail(42)).title, 'B work');
    expect(b.requests.where((request) => request.uri.path == '/api/work/42').length, 1);
  });

  test('API roots deduplicate, reject unsafe addresses, and map official frontends to builtins', () async {
    final mirror = await createMirror();
    expect(await mirror.addMirror('  https://kiko.example:8443/  ', label: 'Private'), isTrue);
    expect(await mirror.addMirror('https://kiko.example:8443'), isFalse);
    expect(await mirror.addMirror('kiko.example:8443/'), isFalse);
    final custom = mirror.mirrors.singleWhere((entry) => entry.label == 'Private');
    expect(custom.host.endsWith('/'), isFalse);
    await mirror.pinMirror(custom.host);
    expect(Uri.parse(mirror.api.coverUrl(42)).origin, 'https://kiko.example:8443');
    expect(await mirror.addMirror('http://kiko.example:8080/'), isTrue);

    for (final invalid in [
      '',
      'ftp://kiko.example',
      'file:///tmp/kiko',
      'https://kiko.example/api',
      'https://kiko.example/?token=secret',
      'https://kiko.example/#section',
      'https://user:secret@kiko.example',
      'https://user@kiko.example',
    ]) {
      final before = mirror.mirrors.length;
      await expectLater(
        mirror.addMirror(invalid),
        throwsA(isA<FormatException>().having((error) => error.message, 'displayable message', isNotEmpty)),
        reason: invalid,
      );
      expect(mirror.mirrors.length, before);
    }

    final count = mirror.mirrors.length;
    for (final frontend in [
      'asmr.one',
      'https://www.asmr.one/',
      'asmr-100.com',
      'https://www.asmr-100.com/',
      'asmr-200.com',
      'https://www.asmr-200.com/',
      'asmr-300.com',
      'https://www.asmr-300.com/',
    ]) {
      expect(await mirror.addMirror(frontend), isFalse, reason: frontend);
    }
    expect(mirror.mirrors.length, count);
  });
}
