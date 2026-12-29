import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/resumable_download.dart';
import 'package:kiko_local/src/services/network_transport.dart';

void main() {
  test('system proxy routing preserves loopback and configured exclusions', () {
    String route(String url) => proxyForUri(
      Uri.parse(url),
      host: 'proxy.local',
      port: 7890,
      exclusions: ['*.internal', 'example.com'],
    );
    expect(route('https://media.example.net/audio'), 'PROXY proxy.local:7890');
    expect(route('http://127.0.0.1:8899'), 'DIRECT');
    expect(route('http://station.internal'), 'DIRECT');
    expect(route('https://example.com'), 'DIRECT');
  });
  late Directory root;
  late HttpServer server;
  late Dio dio;
  final bytes = Uint8List.fromList(List.generate(512 * 1024, (i) => i % 251));
  setUp(() async {
    HttpOverrides.global = null;
    root = await Directory.systemTemp.createTemp('rl-range-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    dio = Dio();
  });
  tearDown(() async {
    dio.close(force: true);
    await server.close(force: true);
    await root.delete(recursive: true);
  });
  test(
    'truncated connection resumes with validated Range and exact byte result',
    () async {
      final ranges = <String?>[];
      server.listen((r) async {
        final range = r.headers.value('range');
        ranges.add(range);
        final start = range == null
            ? 0
            : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)![1]!);
        r.response.headers.set('etag', '"fixture-v1"');
        r.response.statusCode = start > 0 ? 206 : 200;
        if (start > 0)
          r.response.headers.set(
            'content-range',
            'bytes $start-${bytes.length - 1}/${bytes.length}',
          );
        r.response.contentLength = bytes.length - start;
        if (ranges.length == 1) {
          final s = await r.response.detachSocket(writeHeaders: false);
          s.add(
            'HTTP/1.1 200 OK\r\nContent-Length: ${bytes.length}\r\nETag: "fixture-v1"\r\nConnection: close\r\n\r\n'
                .codeUnits,
          );
          s.add(bytes.sublist(0, 65536));
          await s.flush();
          s.destroy();
        } else {
          r.response.add(bytes.sublist(start));
          await r.response.close();
        }
      });
      final target = File('${root.path}/a.part');
      final size = await ResumableDownload(dio).fetch(
        'http://127.0.0.1:${server.port}/fixture.wav',
        target,
        expectedSize: bytes.length,
      );
      expect(size, bytes.length);
      expect(await target.readAsBytes(), bytes);
      expect(ranges.length, 2);
      expect(ranges.last, 'bytes=65536-');
    },
  );
  test(
    'server ignoring Range restarts cleanly instead of appending 200 body',
    () async {
      final target = File('${root.path}/a.part')
        ..writeAsBytesSync(bytes.sublist(0, 8000));
      final url = 'http://127.0.0.1:${server.port}/f';
      File(
        '${target.path}.resume.json',
      ).writeAsStringSync('{"url":"$url","validator":"v1"}');
      String? requested;
      server.listen((r) async {
        requested = r.headers.value('range');
        r.response.contentLength = bytes.length;
        r.response.add(bytes);
        await r.response.close();
      });
      await ResumableDownload(
        dio,
      ).fetch(url, target, expectedSize: bytes.length);
      expect(requested, 'bytes=8000-');
      expect(await target.readAsBytes(), bytes);
    },
  );
  test('mismatched Content-Range never appends corrupted response', () async {
    var count = 0;
    final target = File('${root.path}/a.part')
      ..writeAsBytesSync(bytes.sublist(0, 8000));
    final url = 'http://127.0.0.1:${server.port}/f';
    File(
      '${target.path}.resume.json',
    ).writeAsStringSync('{"url":"$url","validator":"v1"}');
    server.listen((r) async {
      count++;
      if (count == 1) {
        r.response.statusCode = 206;
        r.response.headers.set('content-range', 'bytes 1-100/1000');
        r.response.contentLength = 100;
        r.response.add(List.filled(100, 0));
      } else {
        r.response.contentLength = bytes.length;
        r.response.add(bytes);
      }
      await r.response.close();
    });
    await ResumableDownload(dio).fetch(url, target, expectedSize: bytes.length);
    expect(count, 2);
    expect(await target.readAsBytes(), bytes);
  });
  test('changed validator discards stale partial before retrying', () async {
    var calls = 0;
    final target = File('${root.path}/changed.part')
      ..writeAsBytesSync(bytes.sublist(0, 8000));
    final url = 'http://127.0.0.1:${server.port}/changed';
    File(
      '${target.path}.resume.json',
    ).writeAsStringSync('{"url":"$url","validator":"old"}');
    server.listen((r) async {
      calls++;
      r.response.headers.set('etag', 'new');
      if (calls == 1) {
        r.response.statusCode = 206;
        r.response.headers.set(
          'content-range',
          'bytes 8000-${bytes.length - 1}/${bytes.length}',
        );
        r.response.contentLength = bytes.length - 8000;
        r.response.add(bytes.sublist(8000));
      } else {
        r.response.contentLength = bytes.length;
        r.response.add(bytes);
      }
      await r.response.close();
    });
    await ResumableDownload(dio).fetch(url, target, expectedSize: bytes.length);
    expect(calls, 2);
    expect(await target.readAsBytes(), bytes);
  });
}
