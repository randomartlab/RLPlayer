import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/models/subtitle_entry.dart';
import 'package:kiko_local/src/services/subtitle_matcher.dart';
import 'package:kiko_local/src/services/subtitle_resolver.dart';

/// 播放时字幕来源的优先级决策（T-B06 / T-B07 / T-B08）。
///
/// 判错的后果不是崩，而是"用户明明导入了字幕却不显示"——最难自查的一类，
/// 所以顺序的每一级都要能被单独钉住。
void main() {
  SubtitleEntry entry(String name, {String? path, String? matchKey}) =>
      SubtitleEntry(
        path: path ?? '/lib/$name',
        name: name,
        directory: '',
        sizeBytes: 10,
        modifiedAt: DateTime(2026, 10, 7),
        source: SubtitleSource.library,
        workKey: null,
        // 基础名用匹配层那份规则，测试里不再抄一遍实现——抄一份就等于
        // 生产改了口径而测试还绿着（这类假通过最难查）。
        matchKey: matchKey ?? subtitleMatchKey(name),
      );

  group('手动指定最高', () {
    test('manual 盖过字幕库与同目录', () {
      final r = resolveSubtitle(
        manualPath: '/lib/用户选的.lrc',
        audioName: '歌名.mp3',
        libraryEntries: [entry('歌名.mp3.lrc')],
        sidecarPath: '/music/歌名.lrc',
        remoteUrl: 'https://x/歌名.vtt',
      );
      expect(r.origin, SubtitleOrigin.manual);
      expect(r.path, '/lib/用户选的.lrc');
      expect(r.displayName, '用户选的.lrc');
    });

    test('空字符串不算手动指定（不能判成"用了一个空路径"）', () {
      final r = resolveSubtitle(
        manualPath: '',
        audioName: '歌名.mp3',
        libraryEntries: const [],
        sidecarPath: '/music/歌名.lrc',
      );
      expect(r.origin, SubtitleOrigin.sidecar);
    });
  });

  group('默认：字幕库优先', () {
    test('库里有匹配项 → 用库，不用同目录', () {
      final r = resolveSubtitle(
        audioName: '歌名.mp3',
        libraryEntries: [entry('歌名.mp3.lrc')],
        sidecarPath: '/music/歌名.lrc',
      );
      expect(r.origin, SubtitleOrigin.library);
      expect(r.path, '/lib/歌名.mp3.lrc');
    });

    test('库里没有匹配项 → 落回同目录', () {
      final r = resolveSubtitle(
        audioName: '另一首.mp3',
        libraryEntries: [entry('歌名.mp3.lrc')],
        sidecarPath: '/music/另一首.lrc',
      );
      expect(r.origin, SubtitleOrigin.sidecar);
      expect(r.path, '/music/另一首.lrc');
    });

    test('两层都没有 → 在线 URL', () {
      final r = resolveSubtitle(
        audioName: '没人有.mp3',
        libraryEntries: const [],
        remoteUrl: 'https://api.asmr.one/api/file/没人有.mp3',
      );
      expect(r.origin, SubtitleOrigin.remoteUrl);
      expect(r.isRemote, isTrue);
      expect(r.isLocalFile, isFalse);
    });

    test('全都没有 → none，不兜底给一条不相干的', () {
      final r = resolveSubtitle(
        audioName: '什么都没有.mp3',
        libraryEntries: [entry('别的歌.vtt')],
      );
      expect(r.origin, SubtitleOrigin.none);
      expect(r.isNone, isTrue);
      expect(r.path, isNull);
    });
  });

  group('T-B08 关掉：同目录优先', () {
    test('两层都有匹配项时用同目录那份', () {
      final r = resolveSubtitle(
        audioName: '歌名.mp3',
        libraryEntries: [entry('歌名.mp3.lrc')],
        sidecarPath: '/music/歌名.lrc',
        libraryFirst: false,
      );
      expect(r.origin, SubtitleOrigin.sidecar);
    });

    test('同目录没有才用库', () {
      final r = resolveSubtitle(
        audioName: '歌名.mp3',
        libraryEntries: [entry('歌名.mp3.lrc')],
        sidecarPath: null,
        libraryFirst: false,
      );
      expect(r.origin, SubtitleOrigin.library);
    });

    test('手动指定仍然压过这个开关', () {
      final r = resolveSubtitle(
        manualPath: '/lib/手工.lrc',
        audioName: '歌名.mp3',
        libraryEntries: [entry('歌名.mp3.lrc')],
        sidecarPath: '/music/歌名.lrc',
        libraryFirst: false,
      );
      expect(r.origin, SubtitleOrigin.manual);
    });
  });

  group('匹配口径与详情页同源', () {
    test('第〇层：字幕名去扩展 == 音轨完整名', () {
      final r = resolveSubtitle(
        audioName: '歌名.mp3',
        libraryEntries: [entry('歌名.mp3.vtt')],
      );
      expect(r.origin, SubtitleOrigin.library);
    });

    test('第一层：纯字幕名（歌名.vtt 对 歌名.mp3）', () {
      final r = resolveSubtitle(
        audioName: '歌名.mp3',
        libraryEntries: [entry('歌名.vtt')],
      );
      expect(r.origin, SubtitleOrigin.library);
    });

    test('第二层：空格/下划线/括号差异', () {
      final r = resolveSubtitle(
        audioName: 'track 01（首刷）.mp3',
        libraryEntries: [entry('track_01_首刷.srt')],
      );
      expect(r.origin, SubtitleOrigin.library);
    });

    test('不同内容不误命中', () {
      final r = resolveSubtitle(
        audioName: '第一首.mp3',
        libraryEntries: [entry('第二首.lrc')],
      );
      expect(r.origin, SubtitleOrigin.none);
    });

    test('空音轨名不参与匹配（会撞上同样取不到名字的条目）', () {
      final r = resolveSubtitle(
        audioName: '',
        libraryEntries: [entry('随便.lrc', matchKey: '')],
      );
      expect(r.origin, isNot(SubtitleOrigin.library));
    });
  });

  group('在线音轨', () {
    test('在线轨没本地字幕时走 URL', () {
      final r = resolveSubtitle(
        audioName: '在线曲',
        libraryEntries: const [],
        remoteUrl: 'https://api.asmr.one/api/file/在线曲.mp3.vtt',
      );
      expect(r.origin, SubtitleOrigin.remoteUrl);
    });

    test('在线轨有本地字幕时本地优先（本地回填是既定口径）', () {
      final r = resolveSubtitle(
        audioName: '在线曲',
        libraryEntries: [entry('在线曲.vtt')],
        remoteUrl: 'https://api.asmr.one/api/file/在线曲.mp3.vtt',
      );
      expect(r.origin, SubtitleOrigin.library);
    });
  });
}
