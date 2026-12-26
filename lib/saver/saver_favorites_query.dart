import '../data/models/song.dart';

/// 按关键词筛选收藏歌曲，保持 [songs] 的原始顺序。
///
/// 收藏页始终是扁平列表，顺序严格保持云端加载顺序；本函数只做过滤，
/// 不按歌手分组、不重排结果。
///
/// - 关键词先 `trim`；空关键词（含纯空白）返回全部歌曲；
/// - 大小写不敏感地匹配 [Song.displayName]（歌名）、[Song.artist]（歌手）、
///   [Song.album]（专辑），任意一项包含关键词即命中；
/// - 返回的列表不可修改，不改变入参和其中的 [Song]。
List<Song> filterSaverFavoriteSongs(Iterable<Song> songs, String keyword) {
  final needle = keyword.trim().toLowerCase();
  if (needle.isEmpty) return List<Song>.unmodifiable(songs);
  return List<Song>.unmodifiable(
    songs.where(
      (song) =>
          song.displayName.toLowerCase().contains(needle) ||
          song.artist.toLowerCase().contains(needle) ||
          song.album.toLowerCase().contains(needle),
    ),
  );
}
