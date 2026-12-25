import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/saver/saver_auth.dart';
import 'package:md3music/saver/saver_favorites.dart';
import 'package:md3music/saver/saver_favorites_query.dart';
import 'package:md3music/saver/saver_favorites_view.dart';
import 'package:md3music/saver/saver_player.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

Song _song(String id, String title, String artist, [String album = '专辑']) {
  return Song(
    id: id,
    title: title,
    artist: artist,
    album: album,
    duration: const Duration(minutes: 4),
    isOnline: true,
  );
}

/// 收藏页 widget test 的固定数据：加载顺序见 [_songs]。
///
/// 按歌手分组后：周杰伦 2 首、林俊杰 2 首、Adele 1 首、陈奕迅 1 首，因此
/// 分组展示顺序为 周杰伦 → 林俊杰 → Adele → 陈奕迅，与加载顺序不同（下方
/// 用于验证点歌队列取的是分组后的可见顺序）。关键词「精选」命中三位歌手的
/// 专辑，三人各 1 首，分组顺序为 Adele → 林俊杰 → 陈奕迅。
const List<Song> _songs = [
  Song(id: 's1', title: '晴天', artist: '周杰伦', album: '叶惠美', duration: Duration(minutes: 4), isOnline: true),
  Song(id: 's2', title: '夜曲', artist: '周杰伦', album: '十一月的萧邦', duration: Duration(minutes: 4), isOnline: true),
  Song(id: 's3', title: '江南', artist: '林俊杰', album: '精选集', duration: Duration(minutes: 4), isOnline: true),
  Song(id: 's4', title: '她说', artist: '林俊杰', album: '她说', duration: Duration(minutes: 4), isOnline: true),
  Song(id: 's5', title: '十年', artist: '陈奕迅', album: '精选集', duration: Duration(minutes: 4), isOnline: true),
  Song(id: 's6', title: 'Hello', artist: 'Adele', album: '精选集', duration: Duration(minutes: 4), isOnline: true),
];

const KugouPlaylistBrief _brief = KugouPlaylistBrief(
  id: 'special-1',
  name: '我喜欢',
  songCount: 6,
  listId: 'list-123',
);

KugouPlaylistSongs _page(List<Song> songs, {required int total}) {
  return KugouPlaylistSongs(
    songs: [
      for (final song in songs)
        KugouSongDetail(
          hash: song.id,
          songName: song.title,
          artistName: song.artist,
          albumName: song.album,
          duration: song.duration.inSeconds,
        ),
    ],
    total: total,
  );
}

/// 只覆盖收藏页用到的登录态快照；不调用 initialize、不访问网络或存储。
class _FakeAuth extends SaverAuthController {
  _FakeAuth({this.accountId = '10001'});

  String? accountId;

  @override
  bool get initializing => false;

  @override
  bool get loggedIn => accountId != null;

  @override
  String? get userid => accountId;

  void switchAccount(String? id) {
    accountId = id;
    notifyListeners();
  }
}

class _FakeSaverAudioEngine implements SaverAudioEngine {
  final StreamController<PlayerState> _state = StreamController<PlayerState>.broadcast(sync: true);
  final StreamController<Duration> _position = StreamController<Duration>.broadcast(sync: true);
  final StreamController<Duration?> _duration = StreamController<Duration?>.broadcast(sync: true);
  final StreamController<PlayerException> _error = StreamController<PlayerException>.broadcast(sync: true);

  @override
  Duration position = Duration.zero;

  @override
  Duration bufferedPosition = Duration.zero;

  @override
  Stream<PlayerState> get playerStateStream => _state.stream;

  @override
  Stream<Duration> get positionStream => _position.stream;

  @override
  Stream<Duration?> get durationStream => _duration.stream;

  @override
  Stream<PlayerException> get errorStream => _error.stream;

  @override
  Future<Duration?> setUrl(String url, {Duration? initialPosition}) async => const Duration(minutes: 4);

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> seek(Duration position) async {
    this.position = position;
  }

  @override
  Future<void> dispose() async {
    await _state.close();
    await _position.close();
    await _duration.close();
    await _error.close();
  }
}

/// 走不到真实解析路径：widget test 只记录 onPlay 入参，由生产页决定是否播放。
class _NoopPlaybackGateway implements SaverPlaybackGateway {
  @override
  bool get isLoggedIn => true;

  @override
  bool get hasVipToken => true;

  @override
  Future<KugouPlayUrl?> resolve(Song song, {required String quality}) async => null;

  @override
  Future<bool> refreshSession() async => true;
}

class _PlayCall {
  _PlayCall(Song song, List<Song> queue, int index)
    : songId = song.id,
      queueIds = [for (final item in queue) item.id],
      index = index;

  final String songId;
  final List<String> queueIds;
  final int index;
}

class _Harness {
  _Harness({required this.auth, required this.favorites, required this.player});

  final _FakeAuth auth;
  final SaverFavoritesController favorites;
  final SaverPlayerController player;
  final List<_PlayCall> playCalls = <_PlayCall>[];
  final List<Song> saved = <Song>[];
  final List<List<Song>> batchSaved = <List<Song>>[];

  void dispose() {
    player.dispose();
    favorites.dispose();
    auth.dispose();
  }
}

Set<bool> _selectedModes(WidgetTester tester) {
  return tester
      .widget<SegmentedButton<bool>>(find.byKey(const Key('saver-favorites-view-mode')))
      .selected;
}

/// 只匹配收藏列表（分组标题/歌曲标题）里的文本，避免把搜索框里的
/// EditableText 输入内容也算作命中（`find.text` 同时匹配 EditableText）。
Finder _inFavoritesList(String text) {
  return find.descendant(of: find.byType(ListView), matching: find.text(text));
}

/// 用注入的控制器回调提供本地假数据，挂载收藏页；不触发任何真实网络请求。
///
/// [pages] 的每一项对应一页收藏歌曲，[pageSize] 与之一致时会产生 hasMore。
Future<_Harness> _pumpFavorites(
  WidgetTester tester, {
  required List<List<Song>> pages,
  int pageSize = 100,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1400));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final auth = _FakeAuth();
  final favorites = SaverFavoritesController(
    pageSize: pageSize,
    resolvePlaylist: () async => _brief,
    fetchPage: (listId, page, size) async {
      if (page < 1 || page > pages.length) return null;
      final total = pages.fold<int>(0, (sum, songs) => sum + songs.length);
      return _page(pages[page - 1], total: total);
    },
  );
  final player = SaverPlayerController(
    engine: _FakeSaverAudioEngine(),
    gateway: _NoopPlaybackGateway(),
  );
  final harness = _Harness(auth: auth, favorites: favorites, player: player);
  addTearDown(harness.dispose);

  await favorites.ensureLoaded();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0F766E)),
      ),
      home: Scaffold(
        body: SaverFavoritesView(
          auth: auth,
          favorites: favorites,
          player: player,
          onLogin: () {},
          onPlay: (song, queue, index) async {
            harness.playCalls.add(_PlayCall(song, queue, index));
          },
          onSave: (song) async {
            harness.saved.add(song);
          },
          onBatchSave: (songs) async {
            harness.batchSaved.add(List<Song>.of(songs));
          },
        ),
      ),
    ),
  );
  await tester.pump();
  return harness;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('saverFavoriteArtistKey', () {
    test('歌手名 trim 后作为分组键，空值与占位歌手统一归为未知歌手', () {
      expect(saverFavoriteArtistKey(' 周杰伦 '), '周杰伦');
      expect(saverFavoriteArtistKey(''), kSaverFavoriteUnknownArtist);
      expect(saverFavoriteArtistKey('   '), kSaverFavoriteUnknownArtist);
      expect(saverFavoriteArtistKey('未知歌手'), kSaverFavoriteUnknownArtist);
      expect(saverFavoriteArtistKey('未知艺术家'), kSaverFavoriteUnknownArtist);
      expect(saverFavoriteArtistKey(null), kSaverFavoriteUnknownArtist);
    });
  });

  group('filterSaverFavoriteSongs', () {
    final songs = [
      _song('1', 'Shape of You', 'Ed Sheeran', '÷'),
      _song('2', '晴天', '周杰伦', '叶惠美'),
      _song('3', 'Hello.mp3', 'Adele', '25'),
      _song('4', '夜曲', '周杰伦', '十一月的萧邦'),
    ];

    test('关键词 trim 后为空时返回全部，入参为空时返回空列表', () {
      expect(filterSaverFavoriteSongs(songs, '').map((s) => s.id), ['1', '2', '3', '4']);
      expect(filterSaverFavoriteSongs(songs, '   ').map((s) => s.id), ['1', '2', '3', '4']);
      expect(filterSaverFavoriteSongs(const [], '晴天'), isEmpty);
    });

    test('不区分大小写地匹配歌名 displayName、歌手与专辑', () {
      expect(filterSaverFavoriteSongs(songs, 'SHAPE').map((s) => s.id), ['1'], reason: '歌名');
      expect(filterSaverFavoriteSongs(songs, 'sheeran').map((s) => s.id), ['1'], reason: '歌手');
      expect(filterSaverFavoriteSongs(songs, '÷').map((s) => s.id), ['1'], reason: '专辑');
      expect(filterSaverFavoriteSongs(songs, '  hello  ').map((s) => s.id), ['3'], reason: '关键词 trim + 歌名大小写不敏感');
      expect(filterSaverFavoriteSongs(songs, 'adele').map((s) => s.id), ['3']);
      expect(filterSaverFavoriteSongs(songs, '25').map((s) => s.id), ['3']);
    });

    test('按原始加载顺序返回全部命中项，支持中文歌名、歌手与专辑', () {
      expect(filterSaverFavoriteSongs(songs, '周杰伦').map((s) => s.id), ['2', '4']);
      expect(filterSaverFavoriteSongs(songs, '天').map((s) => s.id), ['2']);
      expect(filterSaverFavoriteSongs(songs, '萧邦').map((s) => s.id), ['4']);
      expect(filterSaverFavoriteSongs(songs, '不存在的关键词'), isEmpty);
    });

    test('歌名按 displayName 匹配，被剥离的扩展名不参与歌名匹配', () {
      expect(songs[2].displayName, 'Hello');
      expect(filterSaverFavoriteSongs(songs, 'mp3'), isEmpty);
      expect(filterSaverFavoriteSongs(songs, 'hello').map((s) => s.id), ['3']);
    });

    test('返回只读列表且不修改入参', () {
      final all = filterSaverFavoriteSongs(songs, '');
      expect(all, orderedEquals(songs));
      expect(() => all.add(songs.first), throwsUnsupportedError);

      final matched = filterSaverFavoriteSongs(songs, '周杰伦');
      expect(() => matched.removeLast(), throwsUnsupportedError);
      expect(songs, hasLength(4));
    });
  });

  group('groupSaverFavoriteSongs', () {
    final songs = [
      _song('1', '晴天', '周杰伦'),
      _song('2', '江南', '林俊杰'),
      _song('3', '夜曲', ' 周杰伦 '),
      _song('4', '她说', '林俊杰'),
      _song('5', '十年', '陈奕迅'),
      _song('6', 'Hello', 'Adele'),
      _song('7', 'Melody', '   '),
      _song('8', '无声', '未知歌手'),
      _song('9', '无题', '未知艺术家'),
    ];

    test('按 trim 后的歌手分组，空与占位歌手归入未知歌手，组内保持原顺序', () {
      final groups = groupSaverFavoriteSongs(songs);
      final unknown = groups.singleWhere((g) => g.artist == kSaverFavoriteUnknownArtist);
      expect(unknown.songs.map((s) => s.id), ['7', '8', '9']);
      expect(unknown.count, 3);

      final jay = groups.singleWhere((g) => g.artist == '周杰伦');
      expect(jay.songs.map((s) => s.id), ['1', '3']);
      expect(jay.count, 2);

      final jj = groups.singleWhere((g) => g.artist == '林俊杰');
      expect(jj.songs.map((s) => s.id), ['2', '4']);
      expect(jj.count, 2);
    });

    test('分组按歌曲数降序，数量相同按歌手名码元升序，结果稳定可预测', () {
      final groups = groupSaverFavoriteSongs(songs);
      expect(
        groups.map((g) => g.artist).toList(),
        ['未知歌手', '周杰伦', '林俊杰', 'Adele', '陈奕迅'],
      );
      expect(groups.map((g) => g.count).toList(), [3, 2, 2, 1, 1]);
      // 数量为 1 的两组中 'Adele' 的码元小于 '陈奕迅'，与系统语言环境无关。
      expect('Adele'.compareTo('陈奕迅'), lessThan(0));
      expect('周杰伦'.compareTo('林俊杰'), lessThan(0));
    });

    test('空输入返回空列表；结果只读且不改变入参', () {
      expect(groupSaverFavoriteSongs(const []), isEmpty);

      final groups = groupSaverFavoriteSongs(songs);
      expect(groups, hasLength(5));
      expect(() => groups.add(groups.first), throwsUnsupportedError);
      expect(() => groups.first.songs.add(songs.first), throwsUnsupportedError);
      expect(songs, hasLength(9));
    });

    test('与关键词筛选组合时只统计命中的歌曲，分组顺序随命中数量变化', () {
      final filtered = filterSaverFavoriteSongs(songs, '林俊杰');
      final groups = groupSaverFavoriteSongs(filtered);
      expect(groups, hasLength(1));
      expect(groups.single.artist, '林俊杰');
      expect(groups.single.songs.map((s) => s.id), ['2', '4']);

      final jay = groupSaverFavoriteSongs(filterSaverFavoriteSongs(songs, '周杰伦'));
      expect(jay, hasLength(1));
      expect(jay.single.songs.map((s) => s.id), ['1', '3']);
      expect(groupSaverFavoriteSongs(filterSaverFavoriteSongs(songs, '不存在')), isEmpty);
    });
  });

  group('SaverFavoritesView', () {
    testWidgets('默认按歌手分组显示歌手标题与歌曲数，单首保存仍可用，可切换到列表', (tester) async {
      final h = await _pumpFavorites(tester, pages: [_songs]);

      // 搜索框仅在已登录且有收藏时显示，带 hint 与模式切换；无更多页时不显示范围提示。
      expect(find.byKey(const Key('saver-favorites-search')), findsOneWidget);
      expect(find.text('搜索收藏歌曲、歌手或专辑'), findsOneWidget);
      expect(find.text('按歌手'), findsOneWidget);
      expect(find.text('列表'), findsOneWidget);
      expect(_selectedModes(tester), {true});
      expect(find.byKey(const Key('saver-favorites-search-scope-hint')), findsNothing);
      expect(find.byKey(const Key('saver-favorites-clear-search')), findsNothing);

      // 分组标题：歌手名 + 歌曲数徽标。
      expect(find.text('周杰伦'), findsOneWidget);
      expect(find.text('林俊杰'), findsOneWidget);
      expect(find.text('Adele'), findsOneWidget);
      expect(find.text('陈奕迅'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('saver-favorites-group-周杰伦')), findsOneWidget);
      expect(find.text('2 首'), findsNWidgets(2));
      expect(find.text('1 首'), findsNWidgets(2));
      for (final title in ['晴天', '夜曲', '江南', '她说', '十年', 'Hello']) {
        expect(find.text(title), findsOneWidget, reason: '$title 应可见');
      }

      double top(String text) => tester.getTopLeft(find.text(text)).dy;
      // 分组顺序：周杰伦(2) → 林俊杰(2) → Adele(1) → 陈奕迅(1)。
      expect(top('周杰伦'), lessThan(top('林俊杰')));
      expect(top('林俊杰'), lessThan(top('Adele')));
      expect(top('Adele'), lessThan(top('陈奕迅')));
      // 分组标题紧邻组内歌曲，组内保持原顺序。
      expect(top('周杰伦'), lessThan(top('晴天')));
      expect(top('晴天'), lessThan(top('夜曲')));
      expect(top('夜曲'), lessThan(top('林俊杰')));
      expect(top('林俊杰'), lessThan(top('江南')));
      expect(top('江南'), lessThan(top('她说')));
      expect(top('她说'), lessThan(top('Adele')));
      expect(top('Adele'), lessThan(top('Hello')));
      expect(top('Hello'), lessThan(top('陈奕迅')));
      expect(top('陈奕迅'), lessThan(top('十年')));

      // 单首保存回调保持原样，接收被点击的歌曲。
      await tester.tap(find.text('保存').first);
      await tester.pump();
      expect(h.saved.map((s) => s.id).toList(), ['s1']);

      // 切换为列表：不再显示分组标题，按收藏原始加载顺序展示（Adele 在最后）。
      await tester.tap(find.text('列表'));
      await tester.pump();
      expect(_selectedModes(tester), {false});
      expect(find.text('周杰伦'), findsNothing);
      expect(find.text('林俊杰'), findsNothing);
      expect(find.text('Adele'), findsNothing);
      expect(find.text('陈奕迅'), findsNothing);
      expect(find.byKey(const ValueKey<String>('saver-favorites-group-周杰伦')), findsNothing);
      expect(top('晴天'), lessThan(top('夜曲')));
      expect(top('夜曲'), lessThan(top('江南')));
      expect(top('江南'), lessThan(top('她说')));
      expect(top('她说'), lessThan(top('十年')));
      expect(top('十年'), lessThan(top('Hello')));

      // 切回按歌手仍恢复分组显示。
      await tester.tap(find.text('按歌手'));
      await tester.pump();
      expect(_selectedModes(tester), {true});
      expect(find.text('周杰伦'), findsOneWidget);
      expect(top('Hello'), lessThan(top('陈奕迅')));
    });

    testWidgets('搜索即时过滤歌名、歌手与专辑，无匹配显示空态并可清空', (tester) async {
      await _pumpFavorites(tester, pages: [_songs]);
      final search = find.byKey(const Key('saver-favorites-search'));
      final clearButton = find.byKey(const Key('saver-favorites-clear-search'));
      expect(clearButton, findsNothing);

      // 按歌手过滤：只保留林俊杰的歌曲及分组，其他歌手与歌曲不显示。
      await tester.enterText(search, '林俊杰');
      await tester.pump();
      expect(find.text('江南'), findsOneWidget);
      expect(find.text('她说'), findsOneWidget);
      expect(find.text('晴天'), findsNothing);
      expect(find.text('夜曲'), findsNothing);
      expect(find.text('十年'), findsNothing);
      expect(find.text('Hello'), findsNothing);
      expect(find.byKey(const ValueKey<String>('saver-favorites-group-林俊杰')), findsOneWidget);
      expect(_inFavoritesList('林俊杰'), findsOneWidget);
      expect(find.text('周杰伦'), findsNothing);
      expect(find.text('2 首'), findsOneWidget);
      expect(find.text('1 首'), findsNothing);
      expect(clearButton, findsOneWidget);

      // 大小写不敏感地匹配歌名，只展示命中的 Adele 分组。
      await tester.enterText(search, 'hello');
      await tester.pump();
      expect(find.text('Hello'), findsOneWidget);
      expect(find.text('江南'), findsNothing);
      expect(find.text('Adele'), findsOneWidget);
      expect(find.text('林俊杰'), findsNothing);
      expect(find.text('1 首'), findsOneWidget);

      // 专辑匹配：三位歌手的专辑都是「精选集」，各命中 1 首。
      await tester.enterText(search, '精选');
      await tester.pump();
      expect(find.text('Hello'), findsOneWidget);
      expect(find.text('江南'), findsOneWidget);
      expect(find.text('十年'), findsOneWidget);
      expect(find.text('晴天'), findsNothing);
      expect(find.text('夜曲'), findsNothing);
      expect(find.text('她说'), findsNothing);
      expect(find.text('1 首'), findsNWidgets(3));
      expect(find.text('2 首'), findsNothing);
      // 命中数相同的分组按歌手名升序：Adele → 林俊杰 → 陈奕迅。
      double top(String text) => tester.getTopLeft(find.text(text)).dy;
      expect(top('Adele'), lessThan(top('Hello')));
      expect(top('Hello'), lessThan(top('林俊杰')));
      expect(top('林俊杰'), lessThan(top('江南')));
      expect(top('江南'), lessThan(top('陈奕迅')));
      expect(top('陈奕迅'), lessThan(top('十年')));

      // 无匹配：显示空态，保留顶部清空按钮与空态里的清空入口。
      await tester.enterText(search, '不存在的歌曲');
      await tester.pump();
      expect(find.text('没有匹配的收藏歌曲'), findsOneWidget);
      expect(find.text('晴天'), findsNothing);
      expect(find.text('Hello'), findsNothing);
      expect(find.text('周杰伦'), findsNothing);
      expect(find.byKey(const Key('saver-favorites-empty-clear')), findsOneWidget);
      expect(clearButton, findsOneWidget);
      expect(tester.widget<TextField>(search).controller!.text, '不存在的歌曲');

      // 空态中的「清空搜索」恢复全部歌曲与默认分组。
      await tester.tap(find.byKey(const Key('saver-favorites-empty-clear')));
      await tester.pump();
      expect(find.text('没有匹配的收藏歌曲'), findsNothing);
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      expect(clearButton, findsNothing);
      expect(find.byKey(const Key('saver-favorites-empty-clear')), findsNothing);
      for (final title in ['晴天', '夜曲', '江南', '她说', '十年', 'Hello']) {
        expect(find.text(title), findsOneWidget, reason: '$title 应在清空搜索后恢复显示');
      }
      expect(find.text('周杰伦'), findsOneWidget);
      expect(find.text('2 首'), findsNWidgets(2));

      // 搜索框内的清空按钮同样恢复全部歌曲。
      await tester.enterText(search, '十年');
      await tester.pump();
      expect(_inFavoritesList('十年'), findsOneWidget);
      expect(_inFavoritesList('晴天'), findsNothing);
      expect(clearButton, findsOneWidget);
      await tester.tap(clearButton);
      await tester.pump();
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      expect(_inFavoritesList('十年'), findsOneWidget);
      expect(_inFavoritesList('晴天'), findsOneWidget);
      expect(_inFavoritesList('Hello'), findsOneWidget);
      expect(clearButton, findsNothing);
    });

    testWidgets('点歌队列与索引使用当前可见歌曲顺序，不包含被过滤的歌曲', (tester) async {
      final h = await _pumpFavorites(tester, pages: [_songs]);
      final search = find.byKey(const Key('saver-favorites-search'));

      // 无搜索、按歌手：可见队列是分组展平后的顺序，而非收藏原始加载顺序。
      await tester.tap(find.text('Hello'));
      await tester.pump();
      expect(h.playCalls, hasLength(1));
      expect(h.playCalls.last.songId, 's6');
      expect(h.playCalls.last.queueIds, ['s1', 's2', 's3', 's4', 's6', 's5']);
      expect(h.playCalls.last.index, 4);

      // 搜索「精选」过滤掉晴天/夜曲/她说，只点可见歌曲。
      await tester.enterText(search, '精选');
      await tester.pump();
      expect(find.text('晴天'), findsNothing);
      expect(find.text('夜曲'), findsNothing);
      expect(find.text('她说'), findsNothing);
      expect(find.text('Hello'), findsOneWidget);
      expect(find.text('江南'), findsOneWidget);
      expect(find.text('十年'), findsOneWidget);

      // 按歌手 + 搜索：分组顺序 Adele → 林俊杰 → 陈奕迅，十年索引为 2。
      await tester.tap(find.text('十年'));
      await tester.pump();
      expect(h.playCalls, hasLength(2));
      expect(h.playCalls.last.songId, 's5');
      expect(h.playCalls.last.queueIds, ['s6', 's3', 's5']);
      expect(h.playCalls.last.index, 2);
      expect(h.playCalls.last.queueIds[h.playCalls.last.index], 's5');

      // 列表 + 搜索：保持过滤后加载顺序 江南 → 十年 → Hello，十年索引为 1。
      await tester.tap(find.text('列表'));
      await tester.pump();
      await tester.tap(find.text('十年'));
      await tester.pump();
      expect(h.playCalls, hasLength(3));
      expect(h.playCalls.last.songId, 's5');
      expect(h.playCalls.last.queueIds, ['s3', 's5', 's6']);
      expect(h.playCalls.last.index, 1);
      expect(h.playCalls.last.queueIds, isNot(contains('s1')));
      expect(h.playCalls.last.queueIds, isNot(contains('s2')));
      expect(h.playCalls.last.queueIds, isNot(contains('s4')));
    });

    testWidgets('批量选择模式退出搜索与分组，展示全部已加载歌曲，全选并保存所选', (tester) async {
      final h = await _pumpFavorites(tester, pages: [_songs]);
      final search = find.byKey(const Key('saver-favorites-search'));

      await tester.enterText(search, '林俊杰');
      await tester.pump();
      expect(find.text('晴天'), findsNothing);
      expect(find.text('江南'), findsOneWidget);

      // 进入批量选择：清空搜索并切换为全部已加载歌曲的扁平列表。
      await tester.tap(find.text('批量保存'));
      await tester.pump();
      expect(find.byKey(const Key('saver-favorites-search')), findsNothing);
      expect(find.byKey(const Key('saver-favorites-view-mode')), findsNothing);
      expect(find.text('周杰伦'), findsNothing);
      expect(find.text('Adele'), findsNothing);
      for (final title in ['晴天', '夜曲', '江南', '她说', '十年', 'Hello']) {
        expect(find.text(title), findsOneWidget, reason: '$title 应在批量选择中可见');
      }
      expect(find.text('已选 1 首'), findsOneWidget);

      await tester.tap(find.text('全选'));
      await tester.pump();
      expect(find.text('已选 6 首'), findsOneWidget);

      await tester.tap(find.text('保存所选'));
      await tester.pumpAndSettle();
      expect(h.batchSaved, hasLength(1));
      expect(
        h.batchSaved.single.map((s) => s.id).toList(),
        ['s1', 's2', 's3', 's4', 's5', 's6'],
        reason: '批量保存按收藏原始顺序提交全部已选歌曲',
      );

      // 保存后退出选择模式：搜索仍为空，恢复默认按歌手分组且全量歌曲可再次操作。
      expect(find.byKey(const Key('saver-favorites-search')), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(const Key('saver-favorites-search'))).controller!.text, isEmpty);
      expect(_selectedModes(tester), {true});
      expect(find.text('已选 6 首'), findsNothing);
      expect(find.text('周杰伦'), findsOneWidget);
      expect(find.text('Hello'), findsOneWidget);
      expect(find.text('已加载全部 6 首收藏'), findsOneWidget);
    });

    testWidgets('还有未加载收藏时提示仅搜索已加载的 N 首，加载更多后提示消失且可搜索新歌曲', (tester) async {
      final h = await _pumpFavorites(
        tester,
        pages: [
          [_songs[0], _songs[1]],
          [_songs[2]],
        ],
        pageSize: 2,
      );
      final search = find.byKey(const Key('saver-favorites-search'));
      const hintText = '仅搜索已加载的 2 首，可加载更多，或在批量保存时全选全部';
      expect(h.favorites.hasMore, isTrue);
      expect(h.favorites.loadedCount, 2);
      expect(find.text(hintText), findsOneWidget);
      expect(find.byKey(const Key('saver-favorites-search-scope-hint')), findsOneWidget);
      expect(find.text('晴天'), findsOneWidget);
      expect(find.text('夜曲'), findsOneWidget);
      expect(find.text('加载更多收藏'), findsOneWidget);

      // 未加载的「江南」搜不到：明确空态 + 仍提示搜索范围。
      await tester.enterText(search, '江南');
      await tester.pump();
      expect(find.text('没有匹配的收藏歌曲'), findsOneWidget);
      expect(_inFavoritesList('江南'), findsNothing);
      expect(_inFavoritesList('晴天'), findsNothing);
      expect(find.text(hintText), findsOneWidget);

      // 清空空态后加载下一页。
      await tester.tap(find.byKey(const Key('saver-favorites-empty-clear')));
      await tester.pump();
      expect(find.text('晴天'), findsOneWidget);
      expect(find.text('夜曲'), findsOneWidget);
      expect(find.text('加载更多收藏'), findsOneWidget);

      await tester.tap(find.text('加载更多收藏'));
      await tester.pumpAndSettle();
      expect(h.favorites.loadedCount, 3);
      expect(h.favorites.hasMore, isFalse);
      expect(find.byKey(const Key('saver-favorites-search-scope-hint')), findsNothing);
      expect(find.text('已加载全部 3 首收藏'), findsOneWidget);
      expect(find.text('江南'), findsOneWidget);
      expect(find.text('林俊杰'), findsOneWidget);
      expect(find.text('周杰伦'), findsOneWidget);

      // 新加载的歌曲可被搜索到，未命中的已加载歌曲仍被过滤掉。
      await tester.enterText(search, '江南');
      await tester.pump();
      expect(_inFavoritesList('江南'), findsOneWidget);
      expect(_inFavoritesList('林俊杰'), findsOneWidget);
      expect(_inFavoritesList('晴天'), findsNothing);
      expect(_inFavoritesList('夜曲'), findsNothing);
      expect(find.text('2 首'), findsNothing);
    });

    testWidgets('刷新收藏或切换账号时清空搜索状态并恢复默认分组', (tester) async {
      final h = await _pumpFavorites(tester, pages: [_songs]);
      final search = find.byKey(const Key('saver-favorites-search'));

      // 1) 刷新收藏清空关键词，重载后展示全部歌曲并保持默认按歌手。
      await tester.enterText(search, '林俊杰');
      await tester.pump();
      expect(find.text('晴天'), findsNothing);
      expect(find.text('江南'), findsOneWidget);

      await tester.tap(find.byTooltip('刷新收藏'));
      await tester.pumpAndSettle();
      expect(h.favorites.loadedCount, 6);
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      expect(find.byKey(const Key('saver-favorites-clear-search')), findsNothing);
      expect(find.text('晴天'), findsOneWidget);
      expect(find.text('Hello'), findsOneWidget);
      expect(find.text('江南'), findsOneWidget);
      expect(find.text('周杰伦'), findsOneWidget);
      expect(_selectedModes(tester), {true});

      // 2) 搜索 + 列表模式后切换账号（auth 变化，收藏 clear 后重新加载）。
      await tester.enterText(search, '精选');
      await tester.pump();
      await tester.tap(find.text('列表'));
      await tester.pump();
      expect(_selectedModes(tester), {false});
      expect(find.text('晴天'), findsNothing);

      h.auth.switchAccount('10002');
      h.favorites.clear();
      await tester.pump();
      expect(find.byKey(const Key('saver-favorites-search')), findsNothing);
      expect(find.text('正在读取账号收藏…'), findsOneWidget);

      await h.favorites.refresh();
      await tester.pump();
      final searchAfter = find.byKey(const Key('saver-favorites-search'));
      expect(searchAfter, findsOneWidget);
      expect(tester.widget<TextField>(searchAfter).controller!.text, isEmpty);
      expect(find.byKey(const Key('saver-favorites-clear-search')), findsNothing);
      expect(_selectedModes(tester), {true});
      expect(find.text('晴天'), findsOneWidget);
      expect(find.text('Hello'), findsOneWidget);
      expect(find.text('周杰伦'), findsOneWidget);
    });
  });
}
