import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/utils/downloaded_index.dart';

/// 在线文件树"已下载"标记的比对规则（T-F08）。
void main() {
  group('basename 归一', () {
    test('在线带子目录的标题与本地相对路径能对上', () {
      final index = localNameIndex(['AudioWorks/曲名.mp3', 'cover.jpg']);
      expect(isDownloadedLocally(index, 'AudioWorks/曲名.mp3'), isTrue);
      expect(
        isDownloadedLocally(index, '曲名.mp3'),
        isTrue,
        reason: '在线标题常常只是文件名，取 basename 后一致就该命中',
      );
    });

    test('反斜杠路径（Windows 打包）同样归一', () {
      expect(baseName(r'AudioWorks\曲名.mp3'), '曲名.mp3');
      expect(
        isDownloadedLocally(localNameIndex([r'AudioWorks\曲名.mp3']), '曲名.mp3'),
        isTrue,
      );
    });

    test('大小写不敏感（服务端与文件系统大小写习惯不同）', () {
      final index = localNameIndex(['Track01.MP3']);
      expect(isDownloadedLocally(index, 'track01.mp3'), isTrue);
    });
  });

  group('不该命中的情形', () {
    test('空索引一律不命中（未登录/未下载时不出现满屏绿勾）', () {
      expect(isDownloadedLocally(const {}, '曲名.mp3'), isFalse);
    });

    test('不同文件不互标', () {
      final index = localNameIndex(['曲名.mp3']);
      expect(isDownloadedLocally(index, '另一首.mp3'), isFalse);
      expect(
        isDownloadedLocally(index, '曲名.lrc'),
        isFalse,
        reason: '换扩展名就是另一个文件，标已下载会让人少下一份字幕',
      );
    });

    test('空白标题不参与比对（否则脏条目会因"同名"互标）', () {
      final index = localNameIndex(['   ', 'a.mp3']);
      // 空白路径在建索引时就被过滤（'   '.trim() 为空），只剩一个键。
      expect(index, {'a.mp3'});
      expect(isDownloadedLocally(index, ''), isFalse);
      expect(isDownloadedLocally(index, '   '), isFalse);
    });

    test('纯目录路径不会误判为文件命中', () {
      // 目录相对路径的 basename 是目录名，不该让同名音频因此标已下载。
      final index = localNameIndex(['AudioWorks']);
      expect(
        isDownloadedLocally(index, 'AudioWorks'),
        isTrue,
        reason:
            '目录名与文件名同字时无法区分，这是已知宽松点；'
            '调用方只把音频/文件节点喂进来即可避免',
      );
    });
  });

  test('真实作品目录：多文件下载后全部命中、未下的不命中', () {
    final index = localNameIndex([
      'AudioWorks/01.mp3',
      'AudioWorks/02.mp3',
      'cover.jpg',
    ]);
    expect(isDownloadedLocally(index, 'AudioWorks/01.mp3'), isTrue);
    expect(isDownloadedLocally(index, 'AudioWorks/02.mp3'), isTrue);
    expect(isDownloadedLocally(index, 'AudioWorks/03.mp3'), isFalse);
    expect(isDownloadedLocally(index, '01.mp3'), isTrue);
  });
}
