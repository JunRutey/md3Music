import '../data/models/song.dart';

/// 收藏页按歌手分组时，空歌手或占位歌手的统一分组名。
const String kSaverFavoriteUnknownArtist = '未知歌手';

/// 收藏页按歌手分组后的一组歌曲，组内保持收藏的原始加载顺序。
class SaverFavoriteGroup {
  SaverFavoriteGroup({required this.artist, required List<Song> songs})
    : songs = List<Song>.unmodifiable(songs);

  /// 分组键：歌手名 trim 后的结果；未知歌手统一为 [kSaverFavoriteUnknownArtist]。
  final String artist;

  /// 该歌手在当前结果中的歌曲（只读，按收藏原始顺序排列）。
  final List<Song> songs;

  int get count => songs.length;
}

/// 计算歌曲所属的歌手分组键。
///
/// 歌手名先 `trim`；空串、`未知歌手`、`未知艺术家` 统一归入
/// [kSaverFavoriteUnknownArtist]，与 [isUnknownArtist] 的判断口径一致。
String saverFavoriteArtistKey(String? artist) {
  if (artist == null || isUnknownArtist(artist)) {
    return kSaverFavoriteUnknownArtist;
  }
  return artist.trim();
}

/// 按关键词筛选收藏歌曲，保持 [songs] 的原始顺序。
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

/// 按歌手把 [songs] 分组，供收藏页「按歌手」视图使用。
///
/// - 分组键为 [saverFavoriteArtistKey]；组内保持 [songs] 中的原始顺序；
/// - 分组按歌曲数量降序排列；数量相同时按歌手名 `compareTo`（UTF-16 码元）
///   升序排列，保证结果稳定可预测（与系统语言环境无关）；
/// - 入参为空时返回空列表；结果是不可修改列表，不改变入参。
List<SaverFavoriteGroup> groupSaverFavoriteSongs(Iterable<Song> songs) {
  final buckets = <String, List<Song>>{};
  for (final song in songs) {
    buckets.putIfAbsent(saverFavoriteArtistKey(song.artist), () => <Song>[]).add(song);
  }
  final groups = <SaverFavoriteGroup>[
    for (final entry in buckets.entries)
      SaverFavoriteGroup(artist: entry.key, songs: entry.value),
  ];
  groups.sort((a, b) {
    final byCount = b.count.compareTo(a.count);
    if (byCount != 0) return byCount;
    return a.artist.compareTo(b.artist);
  });
  return List<SaverFavoriteGroup>.unmodifiable(groups);
}
