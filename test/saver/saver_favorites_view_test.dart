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

/// 收藏页 widget test 的固定数据：云端加载顺序为
/// 晴天(s1) → 夜曲(s2) → 江南(s3) → 她说(s4) → 十年(s5) → Hello(s6)。
///
/// 歌手与加载顺序刻意交错（周杰伦 2 首、林俊杰 2 首、陈奕迅 1 首、Adele 1 首）。
/// 若按歌手分组重排，顺序会变成 周杰伦 → 林俊杰 → Adele → 陈奕迅；关键词
/// 「精选」命中 s3、s5、s6，分组重排后会变成 Hello → 江南 → 十年。下面的
/// 断言用这些差异证明列表始终扁平并严格保持原始加载顺序。
const List<Song> _songs = [
  Song(id: 's1', title: '晴天', artist: '周杰伦', album: '叶惠美', duration: Duration(minutes: 4), isOnline: true),
  Song(id: 's2', title: '夜曲', artist: '周杰伦', album: '十一月的萧邦', duration: Duration(minutes: 4), isOnline: true),
  Song(id: 's3', title: '江南', artist: '林俊杰', album: '精选集', duration: Duration(minutes: 4), isOnline: true),
  Song(id: 's4', title: '她说', artist: '林俊杰', album: '她说', duration: Duration(minutes: 4), isOnline: true),
  Song(id: 's5', title: '十年', artist: '陈奕迅', album: '精选集', duration: Duration(minutes: 4), isOnline: true),
  Song(id: 's6', title: 'Hello', artist: 'Adele', album: '精选集', duration: Duration(minutes: 4), isOnline: true),
];

/// [_songs] 按原始加载顺序对应的歌名（即 [Song.displayName]）。
const List<String> _allTitles = ['晴天', '夜曲', '江南', '她说', '十年', 'Hello'];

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

/// 只匹配收藏列表里的文本，避免把搜索框里的 EditableText 输入内容也算作命中
/// （`find.text` 同时匹配 EditableText）。
Finder _inFavoritesList(String text) {
  return find.descendant(of: find.byType(ListView), matching: find.text(text));
}

/// 当前列表实际构建出的 [ListTile] 标题，顺序即收藏行（[ListView]）的构建顺序。
///
/// 批量选择模式使用勾选行而不是 [ListTile]，此时返回空列表，应改用
/// [_expectTopToBottom] 校验勾选行顺序。
List<String> _visibleListTitles(WidgetTester tester) {
  return [
    for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
      (tile.title as Text).data!,
  ];
}

/// 收藏列表内勾选框的选中状态，顺序与列表行（原始加载顺序）一致。
List<bool?> _checkboxValues(WidgetTester tester) {
  return [
    for (final checkbox in tester.widgetList<Checkbox>(find.byType(Checkbox)))
      checkbox.value,
  ];
}

/// 断言 [titles] 都作为收藏行标题可见，并按给定顺序自上而下排列。
void _expectTopToBottom(WidgetTester tester, List<String> titles) {
  for (final title in titles) {
    final finder = _inFavoritesList(title);
    expect(finder, findsOneWidget, reason: '$title 应在当前列表中可见且只出现一次');
  }
  for (var i = 0; i + 1 < titles.length; i++) {
    expect(
      tester.getTopLeft(_inFavoritesList(titles[i])).dy,
      lessThan(tester.getTopLeft(_inFavoritesList(titles[i + 1])).dy),
      reason: '${titles[i]} 应排在 ${titles[i + 1]} 之前',
    );
  }
}

/// 断言界面没有任何「按歌手 / 列表」视图切换，也没有旧分组标题或分组计数控件。
void _expectNoGroupingUi(WidgetTester tester) {
  expect(find.byKey(const Key('saver-favorites-view-mode')), findsNothing);
  expect(find.byType(SegmentedButton<bool>), findsNothing);
  expect(
    find.byWidgetPredicate((widget) {
      final key = widget.key;
      return key is ValueKey<String> && key.value.startsWith('saver-favorites-group-');
    }),
    findsNothing,
    reason: '不应再构建 saver-favorites-group-* 分组控件',
  );
  expect(find.text('按歌手'), findsNothing);
  expect(find.text('列表'), findsNothing);
  // 旧分组标题会把歌手名单独作为一行文本，并附带「N 首」计数徽标。
  // 用 _inFavoritesList 排除搜索框输入；扁平行只会在副标题里组合显示「歌手 · 专辑」。
  for (final artist in const ['周杰伦', '林俊杰', '陈奕迅', 'Adele']) {
    expect(_inFavoritesList(artist), findsNothing, reason: '不应出现歌手分组标题 $artist');
  }
  expect(find.text('2 首'), findsNothing);
  expect(find.text('1 首'), findsNothing);
  expect(find.byIcon(Icons.person_rounded), findsNothing);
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

    test('收藏页固定数据：专辑「精选」命中 s3、s5、s6 并保持原始加载顺序，不按歌手重排', () {
      expect(filterSaverFavoriteSongs(_songs, '精选').map((s) => s.id), ['s3', 's5', 's6']);
      expect(filterSaverFavoriteSongs(_songs, '周杰伦').map((s) => s.id), ['s1', 's2']);
      expect(filterSaverFavoriteSongs(_songs, 'hello').map((s) => s.id), ['s6']);
      expect(filterSaverFavoriteSongs(_songs, '').map((s) => s.id), ['s1', 's2', 's3', 's4', 's5', 's6']);
    });
  });

  group('SaverFavoritesView', () {
    testWidgets('默认按原始加载顺序扁平展示全部歌曲，不存在分组或视图切换控件，单首保存仍回调正确歌曲', (tester) async {
      final h = await _pumpFavorites(tester, pages: [_songs]);

      // 搜索框与提示保留；分组切换控件、分组键与未加载范围提示都不应出现。
      expect(find.byKey(const Key('saver-favorites-search')), findsOneWidget);
      expect(find.text('搜索收藏歌曲、歌手或专辑'), findsOneWidget);
      expect(find.byKey(const Key('saver-favorites-search-scope-hint')), findsNothing);
      expect(find.byKey(const Key('saver-favorites-clear-search')), findsNothing);
      _expectNoGroupingUi(tester);

      // 六首都可见：ListTile 构建顺序与自上而下的位置都等于云端加载顺序。
      expect(h.favorites.songs.map((s) => s.title).toList(), _allTitles, reason: '控制器保持云端加载顺序');
      expect(_visibleListTitles(tester), _allTitles);
      _expectTopToBottom(tester, _allTitles);
      expect(find.text('已加载全部 6 首收藏'), findsOneWidget);

      // 单首保存仍回调被点击行的歌曲：第一行是晴天，第四行是她说。
      await tester.tap(find.text('保存').at(0));
      await tester.pump();
      await tester.tap(find.text('保存').at(3));
      await tester.pump();
      expect(h.saved.map((s) => s.id).toList(), ['s1', 's4']);
      expect(h.saved.map((s) => s.displayName).toList(), ['晴天', '她说']);
      expect(h.playCalls, isEmpty);
      expect(h.batchSaved, isEmpty);
    });

    testWidgets('搜索即时按歌名、歌手与专辑扁平过滤并保持原始顺序，无匹配显示空态且可清空', (tester) async {
      await _pumpFavorites(tester, pages: [_songs]);
      final search = find.byKey(const Key('saver-favorites-search'));
      final clearButton = find.byKey(const Key('saver-favorites-clear-search'));
      expect(clearButton, findsNothing);

      // 按歌手过滤：只剩林俊杰的江南→她说，顺序与加载顺序一致，不出现歌手分组标题。
      await tester.enterText(search, '林俊杰');
      await tester.pump();
      expect(_visibleListTitles(tester), ['江南', '她说']);
      _expectTopToBottom(tester, ['江南', '她说']);
      expect(_inFavoritesList('江南'), findsOneWidget);
      expect(_inFavoritesList('她说'), findsOneWidget);
      expect(_inFavoritesList('晴天'), findsNothing);
      expect(_inFavoritesList('夜曲'), findsNothing);
      expect(_inFavoritesList('十年'), findsNothing);
      expect(_inFavoritesList('Hello'), findsNothing);
      expect(clearButton, findsOneWidget);
      _expectNoGroupingUi(tester);

      // 歌名大小写不敏感：输入 hello 命中 Hello。
      await tester.enterText(search, 'hello');
      await tester.pump();
      expect(_visibleListTitles(tester), ['Hello']);
      expect(_inFavoritesList('江南'), findsNothing);
      expect(_inFavoritesList('Adele'), findsNothing);
      _expectNoGroupingUi(tester);

      // 专辑「精选集」命中三位歌手的歌：仍是扁平原序 江南→十年→Hello，
      // 而不是按歌手重排后的 Hello→江南→十年。
      await tester.enterText(search, '精选');
      await tester.pump();
      expect(_visibleListTitles(tester), ['江南', '十年', 'Hello']);
      _expectTopToBottom(tester, ['江南', '十年', 'Hello']);
      expect(_inFavoritesList('晴天'), findsNothing);
      expect(_inFavoritesList('夜曲'), findsNothing);
      expect(_inFavoritesList('她说'), findsNothing);
      _expectNoGroupingUi(tester);

      // 专辑名部分匹配也命中。
      await tester.enterText(search, '萧邦');
      await tester.pump();
      expect(_visibleListTitles(tester), ['夜曲']);
      expect(clearButton, findsOneWidget);

      // 无匹配：空态说明与两个清空入口都在，搜索框保留输入。
      await tester.enterText(search, '不存在的歌曲');
      await tester.pump();
      expect(find.text('没有匹配的收藏歌曲'), findsOneWidget);
      expect(find.text('换一个歌名、歌手或专辑关键词试试'), findsOneWidget);
      expect(_visibleListTitles(tester), isEmpty);
      expect(find.byKey(const Key('saver-favorites-empty-clear')), findsOneWidget);
      expect(clearButton, findsOneWidget);
      expect(tester.widget<TextField>(search).controller!.text, '不存在的歌曲');
      _expectNoGroupingUi(tester);

      // 空态中的「清空搜索」恢复全部六首，仍是原加载顺序的扁平列表。
      await tester.tap(find.byKey(const Key('saver-favorites-empty-clear')));
      await tester.pump();
      expect(find.text('没有匹配的收藏歌曲'), findsNothing);
      expect(find.byKey(const Key('saver-favorites-empty-clear')), findsNothing);
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      expect(clearButton, findsNothing);
      expect(_visibleListTitles(tester), _allTitles);
      _expectTopToBottom(tester, _allTitles);
      _expectNoGroupingUi(tester);

      // 搜索框内的清空按钮同样恢复全部歌曲并保持原顺序。
      await tester.enterText(search, '十年');
      await tester.pump();
      expect(_visibleListTitles(tester), ['十年']);
      expect(_inFavoritesList('十年'), findsOneWidget, reason: '搜索框里的输入不算列表命中');
      expect(_inFavoritesList('晴天'), findsNothing);
      expect(clearButton, findsOneWidget);
      await tester.tap(clearButton);
      await tester.pump();
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      expect(clearButton, findsNothing);
      expect(_visibleListTitles(tester), _allTitles);
      _expectTopToBottom(tester, _allTitles);
      _expectNoGroupingUi(tester);
    });

    testWidgets('点歌队列与索引严格取自当前可见歌曲，扁平过滤后不包含被隐藏的歌曲', (tester) async {
      final h = await _pumpFavorites(tester, pages: [_songs]);
      final search = find.byKey(const Key('saver-favorites-search'));

      // 默认未搜索：可见顺序即加载顺序，Hello 是第 6 首（索引 5）。
      await tester.tap(find.text('Hello'));
      await tester.pump();
      expect(h.playCalls, hasLength(1));
      expect(h.playCalls.last.songId, 's6');
      expect(h.playCalls.last.queueIds, ['s1', 's2', 's3', 's4', 's5', 's6']);
      expect(h.playCalls.last.index, 5);
      expect(h.playCalls.last.queueIds[h.playCalls.last.index], 's6');

      // 搜索「精选」后只可见 s3、s5、s6，点十年时索引按可见列表从 0 计为 1。
      await tester.enterText(search, '精选');
      await tester.pump();
      expect(_visibleListTitles(tester), ['江南', '十年', 'Hello']);
      expect(_inFavoritesList('晴天'), findsNothing);
      expect(_inFavoritesList('夜曲'), findsNothing);
      expect(_inFavoritesList('她说'), findsNothing);

      await tester.tap(find.text('十年'));
      await tester.pump();
      expect(h.playCalls, hasLength(2));
      expect(h.playCalls.last.songId, 's5');
      expect(h.playCalls.last.queueIds, ['s3', 's5', 's6']);
      expect(h.playCalls.last.index, 1);
      expect(h.playCalls.last.queueIds[h.playCalls.last.index], 's5');
      expect(h.playCalls.last.queueIds, isNot(contains('s1')));
      expect(h.playCalls.last.queueIds, isNot(contains('s2')));
      expect(h.playCalls.last.queueIds, isNot(contains('s4')));

      // 同一过滤结果里点第一首江南：同一可见队列，索引为 0。
      await tester.tap(find.text('江南'));
      await tester.pump();
      expect(h.playCalls, hasLength(3));
      expect(h.playCalls.last.songId, 's3');
      expect(h.playCalls.last.queueIds, ['s3', 's5', 's6']);
      expect(h.playCalls.last.index, 0);

      // 清空搜索后恢复完整可见队列：Hello 回到索引 5。
      await tester.tap(find.byKey(const Key('saver-favorites-clear-search')));
      await tester.pump();
      await tester.tap(find.text('Hello'));
      await tester.pump();
      expect(h.playCalls, hasLength(4));
      expect(h.playCalls.last.songId, 's6');
      expect(h.playCalls.last.queueIds, ['s1', 's2', 's3', 's4', 's5', 's6']);
      expect(h.playCalls.last.index, 5);
    });

    testWidgets('批量选择清空搜索并展示全部已加载歌曲，全选后按原始顺序保存，退出后恢复扁平全列表', (tester) async {
      final h = await _pumpFavorites(tester, pages: [_songs]);
      final search = find.byKey(const Key('saver-favorites-search'));

      await tester.enterText(search, '林俊杰');
      await tester.pump();
      expect(_visibleListTitles(tester), ['江南', '她说']);

      // 进入批量选择：清空搜索，展示全部已加载歌曲的扁平列表（非分组）。
      await tester.tap(find.text('批量保存'));
      await tester.pump();
      expect(find.byKey(const Key('saver-favorites-search')), findsNothing);
      expect(find.byKey(const Key('saver-favorites-clear-search')), findsNothing);
      _expectNoGroupingUi(tester);
      expect(_visibleListTitles(tester), isEmpty, reason: '勾选行不是收藏 ListTile');
      expect(find.byType(Checkbox), findsNWidgets(6));
      _expectTopToBottom(tester, _allTitles);
      expect(find.text('已选 1 首'), findsOneWidget);
      expect(_checkboxValues(tester), [true, false, false, false, false, false]);
      expect(h.batchSaved, isEmpty);

      // 全选：所有勾选行都被选中。
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(find.text('已选 6 首'), findsOneWidget);
      expect(find.text('取消全选'), findsOneWidget);
      expect(_checkboxValues(tester), [true, true, true, true, true, true]);
      expect(h.batchSaved, isEmpty);

      // 保存所选：按收藏原始顺序提交全部六首，而不是按歌手或选择顺序。
      await tester.tap(find.text('保存所选'));
      await tester.pumpAndSettle();
      expect(h.batchSaved, hasLength(1));
      expect(
        h.batchSaved.single.map((s) => s.id).toList(),
        ['s1', 's2', 's3', 's4', 's5', 's6'],
        reason: '批量保存按收藏原始顺序提交全部已选歌曲',
      );
      expect(h.batchSaved.single.map((s) => s.title).toList(), _allTitles);

      // 保存后自动退出选择模式：搜索保持为空，恢复扁平全列表且没有分组控件。
      final searchAfter = find.byKey(const Key('saver-favorites-search'));
      expect(searchAfter, findsOneWidget);
      expect(tester.widget<TextField>(searchAfter).controller!.text, isEmpty);
      expect(find.byKey(const Key('saver-favorites-clear-search')), findsNothing);
      expect(find.text('已选 6 首'), findsNothing);
      expect(find.byType(Checkbox), findsNothing);
      expect(_visibleListTitles(tester), _allTitles);
      _expectTopToBottom(tester, _allTitles);
      expect(find.text('已加载全部 6 首收藏'), findsOneWidget);
      _expectNoGroupingUi(tester);
    });

    testWidgets('长按歌曲进入批量选择会清空搜索并定位到该歌曲，手动退出后恢复空搜索的扁平全列表', (tester) async {
      final h = await _pumpFavorites(tester, pages: [_songs]);
      final search = find.byKey(const Key('saver-favorites-search'));

      // 搜索「精选」只剩 s3、s5、s6；长按十年进入批量选择：搜索被清空并展示全部六首，
      // 初始只勾选被长按的十年（原始列表第 5 行）。
      await tester.enterText(search, '精选');
      await tester.pump();
      expect(_visibleListTitles(tester), ['江南', '十年', 'Hello']);

      await tester.longPress(find.text('十年'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('saver-favorites-search')), findsNothing);
      _expectNoGroupingUi(tester);
      expect(_visibleListTitles(tester), isEmpty);
      _expectTopToBottom(tester, _allTitles);
      expect(find.text('已选 1 首'), findsOneWidget);
      expect(_checkboxValues(tester), [false, false, false, false, true, false]);
      expect(h.batchSaved, isEmpty);

      // 手动退出：只清空搜索与选择，回到搜索为空的扁平全列表，不恢复任何分组。
      await tester.tap(find.byTooltip('退出批量选择'));
      await tester.pump();
      expect(find.byTooltip('退出批量选择'), findsNothing);
      expect(find.byType(Checkbox), findsNothing);
      _expectNoGroupingUi(tester);
      final searchAfter = find.byKey(const Key('saver-favorites-search'));
      expect(searchAfter, findsOneWidget);
      expect(tester.widget<TextField>(searchAfter).controller!.text, isEmpty);
      expect(find.byKey(const Key('saver-favorites-clear-search')), findsNothing);
      expect(find.text('已选 1 首'), findsNothing);
      expect(_visibleListTitles(tester), _allTitles);
      _expectTopToBottom(tester, _allTitles);
      expect(find.text('已加载全部 6 首收藏'), findsOneWidget);
      expect(h.batchSaved, isEmpty);
    });

    testWidgets('还有未加载收藏时提示仅搜索已加载的 N 首，加载更多后新歌可见且列表保持扁平', (tester) async {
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
      expect(find.text('已加载 2 / 3 首'), findsOneWidget);
      expect(_visibleListTitles(tester), ['晴天', '夜曲']);
      _expectTopToBottom(tester, ['晴天', '夜曲']);
      expect(find.text('加载更多收藏'), findsOneWidget);
      _expectNoGroupingUi(tester);

      // 未加载的「江南」搜不到：明确空态，同时仍提示搜索范围仅覆盖已加载歌曲。
      await tester.enterText(search, '江南');
      await tester.pump();
      expect(find.text('没有匹配的收藏歌曲'), findsOneWidget);
      expect(_inFavoritesList('江南'), findsNothing);
      expect(_inFavoritesList('晴天'), findsNothing);
      expect(_visibleListTitles(tester), isEmpty);
      expect(find.text(hintText), findsOneWidget);
      expect(find.byKey(const Key('saver-favorites-search-scope-hint')), findsOneWidget);
      _expectNoGroupingUi(tester);

      // 清空空态后加载下一页：新歌江南追加在列表末尾，仍按加载顺序扁平展示。
      await tester.tap(find.byKey(const Key('saver-favorites-empty-clear')));
      await tester.pump();
      expect(_visibleListTitles(tester), ['晴天', '夜曲']);
      expect(find.text('加载更多收藏'), findsOneWidget);

      await tester.tap(find.text('加载更多收藏'));
      await tester.pumpAndSettle();
      expect(h.favorites.loadedCount, 3);
      expect(h.favorites.hasMore, isFalse);
      expect(find.byKey(const Key('saver-favorites-search-scope-hint')), findsNothing);
      expect(find.text('已加载全部 3 首收藏'), findsOneWidget);
      expect(find.text('加载更多收藏'), findsNothing);
      expect(_visibleListTitles(tester), ['晴天', '夜曲', '江南']);
      _expectTopToBottom(tester, ['晴天', '夜曲', '江南']);
      _expectNoGroupingUi(tester);

      // 新加载的歌曲可立即被搜索命中；结果仍是扁平列表，不出现歌手分组标题。
      await tester.enterText(search, '江南');
      await tester.pump();
      expect(_visibleListTitles(tester), ['江南']);
      expect(_inFavoritesList('江南'), findsOneWidget);
      expect(_inFavoritesList('晴天'), findsNothing);
      expect(_inFavoritesList('夜曲'), findsNothing);
      expect(_inFavoritesList('林俊杰'), findsNothing);
      expect(find.text('林俊杰'), findsNothing);
      expect(find.text('周杰伦'), findsNothing);
      _expectNoGroupingUi(tester);
    });

    testWidgets('刷新收藏、批量选择中刷新与切换账号都会清空搜索和选择，列表始终扁平且无分组控件', (tester) async {
      final h = await _pumpFavorites(tester, pages: [_songs]);
      final search = find.byKey(const Key('saver-favorites-search'));

      // 1) 刷新：先搜索过滤，再点刷新，关键词被清空并恢复按原始顺序的扁平全列表。
      await tester.enterText(search, '林俊杰');
      await tester.pump();
      expect(_visibleListTitles(tester), ['江南', '她说']);
      expect(find.byKey(const Key('saver-favorites-clear-search')), findsOneWidget);

      await tester.tap(find.byTooltip('刷新收藏'));
      await tester.pumpAndSettle();
      expect(h.favorites.loadedCount, 6);
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      expect(find.byKey(const Key('saver-favorites-clear-search')), findsNothing);
      expect(_visibleListTitles(tester), _allTitles);
      _expectTopToBottom(tester, _allTitles);
      expect(find.text('已加载全部 6 首收藏'), findsOneWidget);
      _expectNoGroupingUi(tester);

      // 2) 批量选择中刷新：退出选择、清空选择，回到空搜索的扁平全列表。
      await tester.tap(find.text('批量保存'));
      await tester.pump();
      expect(find.text('已选 1 首'), findsOneWidget);
      expect(find.byType(Checkbox), findsNWidgets(6));
      await tester.tap(find.byTooltip('刷新收藏'));
      await tester.pumpAndSettle();
      expect(h.favorites.loadedCount, 6);
      expect(find.byType(Checkbox), findsNothing);
      expect(find.text('已选 1 首'), findsNothing);
      final searchAfterRefresh = find.byKey(const Key('saver-favorites-search'));
      expect(searchAfterRefresh, findsOneWidget);
      expect(tester.widget<TextField>(searchAfterRefresh).controller!.text, isEmpty);
      expect(_visibleListTitles(tester), _allTitles);
      _expectTopToBottom(tester, _allTitles);
      _expectNoGroupingUi(tester);

      // 3) 切换账号：auth 变化 + favorites.clear() 后先显示加载态；重新加载完成，
      // 搜索为空，列表仍是按云端顺序的扁平全列表，不恢复任何分组。
      await tester.enterText(search, '精选');
      await tester.pump();
      expect(_visibleListTitles(tester), ['江南', '十年', 'Hello']);
      expect(find.byKey(const Key('saver-favorites-clear-search')), findsOneWidget);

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
      expect(_visibleListTitles(tester), _allTitles);
      _expectTopToBottom(tester, _allTitles);
      expect(find.text('已加载全部 6 首收藏'), findsOneWidget);
      _expectNoGroupingUi(tester);
    });
  });
}
