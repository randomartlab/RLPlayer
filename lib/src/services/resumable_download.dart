import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';

/// Bounded streaming retry. Resume only when the server supplied a validator,
/// and require an exact Content-Range. A 200 response restarts from byte zero.
class ResumableDownload {
  ResumableDownload(this.dio);
  final Dio dio;
  Future<int> fetch(
    String url,
    File partial, {
    Map<String, String> headers = const {},
    int? expectedSize,
    CancelToken? cancelToken,
    void Function(int, int)? onProgress,
  }) async {
    final metadata = File('${partial.path}.resume.json');
    String? validator;
    if (await partial.exists() && await metadata.exists()) {
      try {
        final m = jsonDecode(await metadata.readAsString()) as Map;
        if (m['url'] == url) validator = m['validator'] as String?;
      } catch (_) {}
    }
    for (var attempt = 0; attempt < 4; attempt++) {
      if (cancelToken?.isCancelled == true)
        throw DioException(
          requestOptions: RequestOptions(path: url),
          type: DioExceptionType.cancel,
        );
      var offset = validator != null && await partial.exists()
          ? await partial.length()
          : 0;
      IOSink? sink;
      try {
        final response = await dio.get<ResponseBody>(
          url,
          options: Options(
            responseType: ResponseType.stream,
            followRedirects: true,
            headers: {
              ...headers,
              'Accept-Encoding': 'identity',
              if (offset > 0) 'Range': 'bytes=$offset-',
              if (offset > 0) 'If-Range': validator,
            },
            validateStatus: (s) => s == 200 || s == 206,
          ),
          cancelToken: cancelToken,
        );
        final body = response.data!;
        final length =
            int.tryParse(
              response.headers.value(Headers.contentLengthHeader) ?? '',
            ) ??
            0;
        var total = length;
        if (response.statusCode == 206) {
          final range = RegExp(
            r'^bytes (\d+)-(\d+)/(\d+)$',
          ).firstMatch(response.headers.value('content-range') ?? '');
          if (range == null ||
              int.parse(range[1]!) != offset ||
              int.parse(range[2]!) < offset ||
              length > 0 && int.parse(range[2]!) - offset + 1 != length) {
            await body.stream.listen((_) {}).cancel();
            validator = null;
            throw StateError('服务器分段响应不一致，未追加内容');
          }
          total = int.parse(range[3]!);
          if (offset > 0 && validator != null) {
            final returned =
                response.headers.value('etag') ??
                response.headers.value('last-modified');
            if (returned != null && returned != validator) {
              await body.stream.listen((_) {}).cancel();
              validator = null;
              throw StateError('资源版本已变化，重新下载');
            }
          }
        } else {
          offset = 0;
        }
        final etag = response.headers.value('etag');
        validator = etag != null && !etag.startsWith('W/')
            ? etag
            : response.headers.value('last-modified');
        if (validator != null)
          await metadata.writeAsString(
            jsonEncode({'url': url, 'validator': validator}),
            flush: true,
          );
        else if (await metadata.exists())
          await metadata.delete();
        sink = partial.openWrite(
          mode: offset > 0 ? FileMode.append : FileMode.write,
        );
        var received = offset;
        await sink.addStream(
          body.stream.timeout(const Duration(seconds: 25)).map((bytes) {
            if (cancelToken?.isCancelled == true)
              throw DioException(
                requestOptions: RequestOptions(path: url),
                type: DioExceptionType.cancel,
              );
            received += bytes.length;
            onProgress?.call(received, total);
            return bytes;
          }),
        );
        await sink.flush();
        await sink.close();
        sink = null;
        final actual = await partial.length();
        if (actual == 0 ||
            total > 0 && actual != total ||
            expectedSize != null &&
                expectedSize > 0 &&
                actual != expectedSize) {
          throw StateError('下载长度不符');
        }
        if (await metadata.exists()) await metadata.delete();
        return actual;
      } catch (e) {
        try {
          await sink?.flush();
          await sink?.close();
        } catch (_) {}
        if (cancelToken?.isCancelled == true ||
            e is DioException && CancelToken.isCancel(e))
          rethrow;
        final status = e is DioException ? e.response?.statusCode : null;
        if (status == 416) {
          validator = null;
          if (await partial.exists()) await partial.delete();
        }
        final retry =
            e is TimeoutException ||
            e is SocketException ||
            e is HttpException ||
            e is StateError ||
            e is DioException &&
                (status == null ||
                    status == 408 ||
                    status == 429 ||
                    status == 416 ||
                    status >= 500);
        if (!retry || attempt == 3) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
      }
    }
    throw StateError('下载未完成');
  }
}
