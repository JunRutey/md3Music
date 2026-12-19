import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/saver/saver_favorites.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';

KugouSongDetail _detail(String id) => KugouSongDetail(
  hash: id,
  songName: '歌曲$id',
  artistName: '歌手',
  albumName: '专辑',
  duration: 240,
  albumId: 'album-$id',
  albumAudioId: 'audio-$id',
);

KugouPlaylistSongs _page(List<String> ids, {int total = 0}) =>
    KugouPlaylistSongs(songs: ids.map(_detail).toList(), total: total);

const _brief = KugouPlaylistBrief(
  id: 'special-1',
  name: '我喜欢',
  songCount: 5,
  listId: 'list-123',
  globalCollectionId: 'gcid-123',
);

void main() {
  group('findSaverFavoritePlaylist', () {
    test('优先认 is_def == 2，不依赖默认歌单名称', () {
      final brief = findSaverFavoritePlaylist({
        'status': 1,
        'data': {
          'info': [
            {'name': '日常循环', 'listid': '11', 'is_def': 0},
            {'name': '改过名字的喜欢', 'listid': '22', 'is_def': '2'},
            {'name': '我喜欢', 'listid': '33'},
          ],
        },
      });
      expect(brief, isNotNull);
      expect(brief!.listId, '22');
    });

    test('没有 is_def 时按默认名称兜底，并兼容 data 直接是列表', () {
      final brief = findSaverFavoritePlaylist({
        'data': [
          {'name': '旅行歌单', 'listid': '11'},
          {'name': '我喜欢', 'listid': '44', 'songcount': 3},
        ],
      });
      expect(brief!.name, '我喜欢');
      expect(brief.listId, '44');
      expect(findSaverFavoritePlaylist(null), isNull);
      expect(findSaverFavoritePlaylist({'data': {'info': []}}), isNull);
    });
  });

  group('SaverFavoritesController', () {
    test('大量收藏按页追加并去重，可批量加载剩余页', () async {
      final pages = <int, KugouPlaylistSongs?>{
        1: _page(['h1', 'h2'], total: 5),
        2: _page(['h2', 'h3'], total: 5),
        3: _page(['h4', 'h5'], total: 5),
      };
      final requested = <String>[];
      final controller = SaverFavoritesController(
        pageSize: 2,
        resolvePlaylist: () async => _brief,
        fetchPage: (listId, page, pageSize) async {
          requested.add('$listId:$page:$pageSize');
          return pages[page];
        },
      );
      addTearDown(controller.dispose);

      await controller.ensureLoaded();
      expect(controller.status, SaverFavoritesStatus.ready);
      expect(controller.loadedCount, 2);
      expect(controller.totalCount, 5);
      expect(controller.hasMore, isTrue);
      expect(controller.songs.map((s) => s.id), ['h1', 'h2']);
      expect(controller.songs.first.title, '歌曲h1');
      expect(controller.songs.first.artist, '歌手');

      await controller.loadMore();
      expect(controller.loadedCount, 3, reason: '跨页重复的 h2 不应重复加入');
      expect(controller.songs.map((s) => s.id), ['h1', 'h2', 'h3']);
      expect(controller.hasMore, isTrue);
      expect(controller.totalCount, 5);

      await controller.loadAll();
      expect(controller.hasMore, isFalse);
      expect(controller.loadingMore, isFalse);
      expect(controller.loadedCount, 5);
      expect(controller.songs.map((s) => s.id), ['h1', 'h2', 'h3', 'h4', 'h5']);
      expect(requested, ['list-123:1:2', 'list-123:2:2', 'list-123:3:2']);
    });

    test('接口不返回 total 且歌单计数未知时，满页仍继续翻页', () async {
      final pages = <int, KugouPlaylistSongs?>{
        1: _page(['a', 'b']),
        2: _page(['c']),
      };
      final controller = SaverFavoritesController(
        pageSize: 2,
        resolvePlaylist: () async => const KugouPlaylistBrief(
          id: '1',
          name: '我喜欢',
          listId: 'list-x',
        ),
        fetchPage: (listId, page, pageSize) async => pages[page],
      );
      addTearDown(controller.dispose);

      await controller.ensureLoaded();
      expect(controller.hasMore, isTrue);
      expect(controller.totalCount, 2);

      await controller.loadMore();
      expect(controller.songs.map((s) => s.id), ['a', 'b', 'c']);
      expect(controller.totalCount, 3);
      expect(controller.hasMore, isFalse);
    });

    test('加载更多失败时保留已加载歌曲，重试成功后清除错误', () async {
      final pages = <int, KugouPlaylistSongs?>{
        1: _page(['h1', 'h2'], total: 4),
        2: null,
      };
      final controller = SaverFavoritesController(
        pageSize: 2,
        resolvePlaylist: () async => _brief,
        fetchPage: (listId, page, pageSize) async => pages[page],
      );
      addTearDown(controller.dispose);

      await controller.ensureLoaded();
      await controller.loadMore();
      expect(controller.loadedCount, 2);
      expect(controller.loadMoreError, isNotNull);
      expect(controller.hasMore, isTrue);
      expect(controller.loadingMore, isFalse);
      expect(controller.status, SaverFavoritesStatus.ready);

      pages[2] = _page(['h3', 'h4'], total: 4);
      await controller.loadMore();
      expect(controller.loadMoreError, isNull);
      expect(controller.loadedCount, 4);
      expect(controller.hasMore, isFalse);
    });

    test('退出或切换账号后，在途的旧收藏响应被丢弃', () async {
      final playlistResponse = Completer<KugouPlaylistBrief?>();
      var fetchCalls = 0;
      final controller = SaverFavoritesController(
        pageSize: 2,
        resolvePlaylist: () => playlistResponse.future,
        fetchPage: (listId, page, pageSize) async {
          fetchCalls++;
          return _page(['h1']);
        },
      );
      addTearDown(controller.dispose);

      final pending = controller.ensureLoaded();
      expect(controller.status, SaverFavoritesStatus.loading);
      controller.clear();
      expect(controller.status, SaverFavoritesStatus.idle);
      expect(controller.loadedCount, 0);

      playlistResponse.complete(_brief);
      await pending;
      expect(controller.status, SaverFavoritesStatus.idle);
      expect(controller.loadedCount, 0);
      expect(fetchCalls, 0);
      expect(controller.error, isNull);
    });

    test('找不到默认收藏歌单或读取第一页失败时给出可重试的错误状态', () async {
      final missing = SaverFavoritesController(
        resolvePlaylist: () async => null,
        fetchPage: (listId, page, pageSize) async => null,
      );
      addTearDown(missing.dispose);
      await missing.refresh();
      expect(missing.status, SaverFavoritesStatus.error);
      expect(missing.error, contains('未找到'));

      final failed = SaverFavoritesController(
        resolvePlaylist: () async => _brief,
        fetchPage: (listId, page, pageSize) async => null,
      );
      addTearDown(failed.dispose);
      await failed.refresh();
      expect(failed.status, SaverFavoritesStatus.error);
      expect(failed.error, contains('读取收藏歌曲失败'));
      expect(failed.loadedCount, 0);
    });

    test('红心取消收藏成功后从已加载列表移除，上游失败时回滚状态', () async {
      final pages = <int, KugouPlaylistSongs?>{
        1: _page(['h1', 'h2'], total: 2),
      };
      final added = <String>[];
      final removed = <String>[];
      var allowRemove = false;
      final controller = SaverFavoritesController(
        pageSize: 2,
        resolvePlaylist: () async => _brief,
        fetchPage: (listId, page, pageSize) async => pages[page],
        addFavorite: (listId, song) async {
          added.add('$listId:${song.id}');
          return true;
        },
        removeFavorite: (listId, song) async {
          removed.add('$listId:${song.id}');
          return allowRemove;
        },
      );
      addTearDown(controller.dispose);

      await controller.ensureLoaded();
      final first = controller.songs.first;
      expect(controller.isFavorite(first.id), isTrue);

      final failed = await controller.toggleFavorite(first);
      expect(failed, isFalse);
      expect(controller.isFavorite(first.id), isTrue);
      expect(controller.loadedCount, 2);
      expect(controller.favoriteError, contains('取消收藏未生效'));
      expect(removed, ['list-123:h1']);
      expect(controller.isFavoriteUpdating(first.id), isFalse);

      allowRemove = true;
      final ok = await controller.toggleFavorite(first);
      expect(ok, isTrue);
      expect(controller.favoriteError, isNull);
      expect(controller.isFavorite(first.id), isFalse);
      expect(controller.songs.map((s) => s.id), ['h2']);
      expect(controller.loadedCount, 1);
      expect(controller.totalCount, 1);

      const newSong = Song(
        id: 'new-song',
        title: '新收藏的歌',
        artist: '歌手',
        album: '专辑',
        duration: Duration(minutes: 3),
        isOnline: true,
        artworkUri: 'http://imge.kugou.com/stdmusic/400/new.jpg',
      );
      final addedOk = await controller.toggleFavorite(newSong);
      expect(addedOk, isTrue);
      expect(added, ['list-123:new-song']);
      expect(controller.isFavorite('new-song'), isTrue);
      expect(controller.songs.map((s) => s.id), ['h2', 'new-song']);
      expect(controller.loadedCount, 2);
      expect(removed, ['list-123:h1', 'list-123:h1']);
    });

    test('收藏页尚未打开时也能通过红心写入/移出账号喜欢，并保留会话状态', () async {
      final added = <String>[];
      final removed = <String>[];
      final controller = SaverFavoritesController(
        resolvePlaylist: () async => _brief,
        fetchPage: (listId, page, pageSize) async => null,
        addFavorite: (listId, song) async {
          added.add('$listId:${song.id}');
          return true;
        },
        removeFavorite: (listId, song) async {
          removed.add('$listId:${song.id}');
          return true;
        },
      );
      addTearDown(controller.dispose);

      const song = Song(
        id: 'search-song',
        title: '搜索到的歌',
        artist: '歌手',
        album: '专辑',
        duration: Duration(minutes: 4),
        isOnline: true,
      );
      expect(controller.status, SaverFavoritesStatus.idle);
      expect(controller.isFavorite(song.id), isFalse);

      expect(await controller.toggleFavorite(song), isTrue);
      expect(added, ['list-123:search-song']);
      expect(controller.isFavorite(song.id), isTrue);
      expect(controller.status, SaverFavoritesStatus.idle);
      expect(controller.loadedCount, 0);

      expect(await controller.toggleFavorite(song), isTrue);
      expect(removed, ['list-123:search-song']);
      expect(controller.isFavorite(song.id), isFalse);

      controller.clear();
      expect(controller.isFavorite(song.id), isFalse);
      expect(controller.favoriteError, isNull);
    });
  });
}
