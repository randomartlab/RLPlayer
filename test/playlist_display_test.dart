import 'package:flutter_test/flutter_test.dart';
import 'package:kiko_local/src/utils/playlist_display.dart';

void main() {
  group('账号歌单展示名（v1.7.4 实机反馈：系统歌单露出内部标记）', () {
    test('服务端两个系统歌单标记 → 中文列表名', () {
      expect(playlistDisplayName('__SYS_PLAYLIST_MARKED'), '我标记的');
      expect(playlistDisplayName('__SYS_PLAYLIST_LIKED'), '我喜欢的');
    });

    test('用户自建歌单名原样保留', () {
      expect(playlistDisplayName('ASMR 合集'), 'ASMR 合集');
      expect(playlistDisplayName('my summer picks'), 'my summer picks');
    });

    test('前后空格清掉，不误判成系统歌单', () {
      expect(playlistDisplayName('  我的收藏  '), '我的收藏');
      expect(playlistDisplayName('  __SYS_PLAYLIST_MARKED  '), '我标记的');
    });

    test('缺字段/空串回 fallback，不显示空标题', () {
      expect(playlistDisplayName(null), '未命名');
      expect(playlistDisplayName(''), '未命名');
      expect(playlistDisplayName('   '), '未命名');
      expect(playlistDisplayName(null, fallback: '歌单'), '歌单');
    });

    test('服务端将来新增的系统标记也不露原始串', () {
      expect(playlistDisplayName('__SYS_PLAYLIST_HISTORY'), '播放记录');
      expect(playlistDisplayName('__SYS_PLAYLIST_FAVOURITES'), '我的收藏');
      expect(playlistDisplayName('__SYS_PLAYLIST_BANANA'), '系统歌单（BANANA）');
      // 关键性质：任何 __SYS_PLAYLIST_ 开头的值都不会原样出现在界面上。
      for (final raw in [
        '__SYS_PLAYLIST_MARKED',
        '__SYS_PLAYLIST_LIKED',
        '__SYS_PLAYLIST_HISTORY',
        '__SYS_PLAYLIST_UNKNOWN_X',
      ]) {
        expect(
          playlistDisplayName(raw).contains('__SYS_PLAYLIST_'),
          isFalse,
          reason: '$raw 被原样显示了',
        );
      }
    });

    test('非字符串脏值不崩（服务端字段类型不可信）', () {
      expect(playlistDisplayName(123), '未命名');
      expect(playlistDisplayName(true), '未命名');
    });

    test('isSystemPlaylistName 只认前缀', () {
      expect(isSystemPlaylistName('__SYS_PLAYLIST_MARKED'), isTrue);
      expect(isSystemPlaylistName('系统歌单'), isFalse);
      expect(isSystemPlaylistName(''), isFalse);
    });
  });
}
