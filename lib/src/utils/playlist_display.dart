/// 账号（服务器）播放列表名的展示处理。
///
/// kikoeru-express 给每个用户预置两个**系统歌单**，`name` 存的是内部标记
/// `__SYS_PLAYLIST_MARKED` / `__SYS_PLAYLIST_LIKED`（服务端与 KikoFlu 同款，
/// 见 KikoFlu `models/playlist.dart` 的 `isSystemPlaylist` / `displayName`）。
/// 直接显示这串内部标记会让人以为「我标记的 / 我喜欢的这两个列表没获取进来」
/// （2026-10-11 实机反馈），所以展示层必须换成真实列表名。
///
/// 只管展示，不改写原始数据：写入/请求仍用服务端给的 name。
library;

/// 系统歌单名前缀（服务端内部标记，不是用户起的名字）。
const String kSystemPlaylistPrefix = '__SYS_PLAYLIST_';

/// 已知系统歌单的中文名。**未知的新标记不在此表时按后缀自行翻译**
/// （见 [playlistDisplayName]），不硬编码死两个就完事。
const Map<String, String> _systemPlaylistNames = {
  '__SYS_PLAYLIST_MARKED': '我标记的',
  '__SYS_PLAYLIST_LIKED': '我喜欢的',
};

/// 是否服务端系统歌单。
bool isSystemPlaylistName(String name) =>
    name.startsWith(kSystemPlaylistPrefix);

/// 账号歌单展示名：系统标记换中文名，普通歌单原样返回。
///
/// [raw] 为服务端 `name`/`title` 字段的原始值；缺字段时传空串，回 [fallback]。
String playlistDisplayName(Object? raw, {String fallback = '未命名'}) {
  // 服务端字段类型不可信（name 可能缺失、为数字或 bool），不能直接 as String。
  final name = raw is String ? raw.trim() : '';
  if (name.isEmpty) return fallback;
  final known = _systemPlaylistNames[name];
  if (known != null) return known;
  if (isSystemPlaylistName(name)) {
    // 服务端后续新增的系统歌单（本表未收录）：MARKED→「标记的」这类
    // 直译至少比露出 `__SYS_PLAYLIST_XXX` 好，也便于反馈时认出是哪个。
    final suffix = name.substring(kSystemPlaylistPrefix.length);
    return switch (suffix.toUpperCase()) {
      'MARKED' => '我标记的',
      'LIKED' => '我喜欢的',
      'FAVOURITES' => '我的收藏',
      'FAVORITES' => '我的收藏',
      'HISTORY' => '播放记录',
      'DOWNLOADED' => '已下载',
      _ => '系统歌单（$suffix）',
    };
  }
  return name;
}

String? playlistId(Map<String, dynamic> pl) =>
    (pl['id'] ?? pl['playlist_id'] ?? pl['playlistId'])?.toString();
int playlistCount(Map<String, dynamic> pl) =>
    int.tryParse(
      '${pl['works_count'] ?? pl['work_count'] ?? pl['workCount'] ?? pl['count']}',
    ) ??
    0;
bool playlistCanEdit(Map<String, dynamic> pl, String? userName) {
  if (pl['is_owner'] == false ||
      pl['isOwner'] == false ||
      pl['can_edit'] == false)
    return false;
  final owner = pl['user_name'] ?? pl['userName'];
  return owner == null || owner == userName;
}
