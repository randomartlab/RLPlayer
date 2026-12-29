import 'dart:io';
import 'package:flutter/services.dart';

String proxyForUri(
  Uri uri, {
  required String host,
  required int port,
  List<String> exclusions = const [],
}) {
  if (host.isEmpty ||
      port <= 0 ||
      uri.host == 'localhost' ||
      uri.host == '127.0.0.1' ||
      uri.host == '::1')
    return 'DIRECT';
  final target = uri.host.toLowerCase();
  for (final pattern in exclusions) {
    final escaped = RegExp.escape(
      pattern.toLowerCase(),
    ).replaceAll(r'\*', '.*');
    if (RegExp('^$escaped\$').hasMatch(target)) return 'DIRECT';
  }
  return 'PROXY $host:$port';
}

class SystemNetworkOverrides extends HttpOverrides {
  static String proxyHost = '';
  static int proxyPort = 0;
  static List<String> exclusions = [];
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionTimeout = const Duration(seconds: 15);
    client.idleTimeout = const Duration(seconds: 30);
    client.maxConnectionsPerHost = 6;
    client.findProxy = (uri) => proxyForUri(
      uri,
      host: proxyHost,
      port: proxyPort,
      exclusions: exclusions,
    );
    return client;
  }
}

Future<void> configureSystemNetwork() async {
  if (!Platform.isAndroid && !Platform.isMacOS) return;
  try {
    final info = await const MethodChannel(
      'dev.rlplayer/storage',
    ).invokeMapMethod<String, dynamic>('networkProxy');
    SystemNetworkOverrides.proxyHost = info?['host'] as String? ?? '';
    SystemNetworkOverrides.proxyPort = info?['port'] as int? ?? 0;
    SystemNetworkOverrides.exclusions = (info?['exclusions'] as List? ?? [])
        .cast<String>();
    HttpOverrides.global = SystemNetworkOverrides();
  } catch (_) {
    /* Native media keeps its own system ProxySelector. */
  }
}
