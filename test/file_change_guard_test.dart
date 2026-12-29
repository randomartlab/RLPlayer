import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/services/file_change_guard.dart';

void main() {
  test('sampleHash distinguishes same-size content swaps', () async {
    final dir = await Directory.systemTemp.createTemp('guard_test');
    addTearDown(() => dir.delete(recursive: true));
    final a = File('${dir.path}/a.bin');
    await a.writeAsBytes(List<int>.filled(300 * 1024, 1));
    final h1 = await FileChangeGuard.sampleHash(a);
    await a.writeAsBytes(List<int>.filled(300 * 1024, 2));
    final h2 = await FileChangeGuard.sampleHash(a);
    expect(h1, isNot(h2));
  });

  test('sampleHash does not see tail-only-preserved small files', () async {
    final dir = await Directory.systemTemp.createTemp('guard_test');
    addTearDown(() => dir.delete(recursive: true));
    final a = File('${dir.path}/a.bin');
    await a.writeAsBytes(List<int>.filled(1000, 7));
    final h1 = await FileChangeGuard.sampleHash(a);
    final h2 = await FileChangeGuard.sampleHash(a);
    expect(h1, h2);
  });

  test('withinRecentWindow is bounded to the last 10 minutes', () {
    final now = DateTime(2026, 12, 26, 12);
    final recent = now.millisecondsSinceEpoch - 60 * 1000;
    final old = now.millisecondsSinceEpoch - 11 * 60 * 1000;
    final future = now.millisecondsSinceEpoch + 60 * 1000;
    expect(FileChangeGuard.withinRecentWindow(recent, now: now), isTrue);
    expect(FileChangeGuard.withinRecentWindow(old, now: now), isFalse);
    expect(FileChangeGuard.withinRecentWindow(future, now: now), isFalse);
  });

  test('stableStat returns a value for an untouched file', () async {
    final dir = await Directory.systemTemp.createTemp('guard_test');
    addTearDown(() => dir.delete(recursive: true));
    final a = File('${dir.path}/a.bin');
    await a.writeAsBytes(List<int>.filled(10, 1));
    final stable = await FileChangeGuard.stableStat(a);
    expect(stable, isNotNull);
    expect(stable!.size, 10);
  });
}
