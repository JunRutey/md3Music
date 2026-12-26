import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/saver/saver_favorites.dart';
import 'package:md3music/saver/saver_lyrics.dart';
import 'package:md3music/saver/saver_lyrics_view.dart';
import 'package:md3music/saver/saver_now_playing.dart';
import 'package:md3music/saver/saver_player.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:md3music/services/kugou_api/lyric_lookup_result.dart';

/// LRC 样本：1000ms / 3500ms / 6000ms 三行。
const String _lrcText =
    '[00:01.00]第一句\n'
    '[00:03.50]第二句\n'
    '[00:06.00]第三句';

Song _song(String id, {String title = '一路向北', String artist = '周杰伦'}) {
  return Song(
    id: id,
    title: title,
    artist: artist,
    album: '十一月的萧邦',
    duration: const Duration(minutes: 4, seconds: 54),
    isOnline: true,
  );
}

ThemeData _testTheme({Brightness brightness = Brightness.light}) => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xFF0F766E),
    brightness: brightness,
  ),
);

/// 仅实现 [SaverAudioEngine] 契约的最小假引擎，不触碰 just_audio 的平台通道。
class _FakeSaverAudioEngine implements SaverAudioEngine {
  final StreamController<PlayerState> _state =
      StreamController<PlayerState>.broadcast(sync: true);
  final StreamController<Duration> _position =
      StreamController<Duration>.broadcast(sync: true);
  final StreamController<Duration?> _duration =
      StreamController<Duration?>.broadcast(sync: true);
  final StreamController<PlayerException> _error =
      StreamController<PlayerException>.broadcast(sync: true);

  @override
  Duration position = Duration.zero;

  @override
  Duration bufferedPosition = Duration.zero;

  final List<Duration> seekPositions = <Duration>[];

  @override
  Stream<PlayerState> get playerStateStream => _state.stream;

  @override
  Stream<Duration> get positionStream => _position.stream;

  @override
  Stream<Duration?> get durationStream => _duration.stream;

  @override
  Stream<PlayerException> get errorStream => _error.stream;

  void emitPosition(Duration value) {
    position = value;
    if (!_position.isClosed) _position.add(value);
  }

  @override
  Future<Duration?> setUrl(String url, {Duration? initialPosition}) async {
    final Duration start = initialPosition ?? Duration.zero;
    position = start;
    bufferedPosition = start;
    return const Duration(minutes: 4);
  }

  @override
  Future<void> play() async {
    if (!_state.isClosed) {
      _state.add(PlayerState(true, ProcessingState.ready));
    }
  }

  @override
  Future<void> pause() async {
    if (!_state.isClosed) {
      _state.add(PlayerState(false, ProcessingState.ready));
    }
  }

  @override
  Future<void> stop() async {
    position = Duration.zero;
    bufferedPosition = Duration.zero;
    if (!_state.isClosed) {
      _state.add(PlayerState(false, ProcessingState.idle));
    }
  }

  @override
  Future<void> seek(Duration value) async {
    seekPositions.add(value);
    position = value;
    if (!_position.isClosed) _position.add(value);
  }

  @override
  Future<void> dispose() async {
    await _state.close();
    await _position.close();
    await _duration.close();
    await _error.close();
  }
}

/// 匿名可播放：resolve 返回一个完整音频地址，不访问真实网络。
class _FakeSaverPlaybackGateway implements SaverPlaybackGateway {
  @override
  bool get isLoggedIn => false;

  @override
  bool get hasVipToken => false;

  @override
  Future<KugouPlayUrl?> resolve(Song song, {required String quality}) async =>
      const KugouPlayUrl(
        url: 'https://example.test/audio.mp3',
        quality: 'standard',
      );

  @override
  Future<bool> refreshSession() async => true;
}

class _Harness {
  _Harness({required this.engine, required this.player, required this.favorites});

  final _FakeSaverAudioEngine engine;
  final SaverPlayerController player;
  final SaverFavoritesController favorites;
  final List<Song> saved = <Song>[];
}

/// 挂载真实播放页：注入可离线播放的假引擎、固定 LRC 的歌词控制器，
/// 不访问真实网络/平台插件。
Future<_Harness> _pumpPlayer(
  WidgetTester tester, {
  required SaverLyricsController lyrics,
  List<Song> queue = const <Song>[],
  int index = 0,
  Size size = const Size(393, 873),
  Brightness brightness = Brightness.light,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final engine = _FakeSaverAudioEngine();
  final player = SaverPlayerController(
    engine: engine,
    gateway: _FakeSaverPlaybackGateway(),
    tuning: const SaverPlaybackTuning(watchdogInterval: Duration(hours: 1)),
  );
  final favorites = SaverFavoritesController();
  final harness = _Harness(
    engine: engine,
    player: player,
    favorites: favorites,
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    player.dispose();
    favorites.dispose();
  });

  await tester.pumpWidget(
    MaterialApp(
      theme: _testTheme(brightness: brightness),
      home: SaverNowPlayingPage(
        player: player,
        favorites: favorites,
        lyrics: lyrics,
        onSave: (song) async {
          harness.saved.add(song);
        },
      ),
    ),
  );
  await tester.pump();
  if (queue.isNotEmpty) {
    await player.playFromQueue(queue, index);
    await tester.pump();
    await tester.pumpAndSettle();
  }
  return harness;
}

SaverLyricsController _validLyrics() {
  final controller = SaverLyricsController(
    loader: (song) async =>
        const LyricLookupResult.found(KugouLyric(content: _lrcText)),
  );
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  testWidgets('常规播放页：歌名歌手置顶，封面下紧跟左对齐迷你歌词，不再切换封面/歌词舞台', (tester) async {
    int requests = 0;
    final SaverLyricsController lyrics = SaverLyricsController(
      loader: (song) async {
        requests++;
        return const LyricLookupResult.found(KugouLyric(content: _lrcText));
      },
    );
    addTearDown(lyrics.dispose);
    final harness = await _pumpPlayer(
      tester,
      lyrics: lyrics,
      queue: <Song>[_song('song-1')],
    );

    expect(requests, 1);
    expect(lyrics.status, SaverLyricsStatus.ready);
    expect(find.byType(SaverLyricsView), findsNothing, reason: '常规播放页不再直接铺完整歌词列表');
    expect(find.byType(SaverLyricsMiniView), findsOneWidget);
    expect(find.byKey(const Key('saver-now-playing-stage')), findsNothing);
    expect(find.byType(SegmentedButton<bool>), findsNothing);
    expect(find.text('封面'), findsNothing);
    expect(find.text('一路向北'), findsOneWidget);
    expect(find.text('周杰伦'), findsOneWidget);

    final Rect cover = tester.getRect(
      find.byKey(const Key('saver-now-playing-cover')),
    );
    final Rect preview = tester.getRect(
      find.byKey(const Key('saver-lyrics-preview')),
    );
    expect(preview.top, greaterThan(cover.bottom));
    expect(
      preview.top - cover.bottom,
      inInclusiveRange(16, 60),
      reason: '迷你歌词应紧跟在大封面下方，而不是被切换按钮隔开',
    );
    expect(cover.center.dx, closeTo(393 / 2, 0.5));
    // 歌词左对齐，文字起点与大封面左边缘对齐（椒盐音乐布局）。
    final Offset firstLine = tester.getTopLeft(
      find.byKey(const ValueKey<String>('saver-mini-lyric-0')),
    );
    expect((firstLine.dx - cover.left).abs(), lessThan(24.0));
    expect(firstLine.dy, greaterThan(cover.bottom));

    // 尚未到第一句：前两句都弱化预告，不提前高亮。
    Text first = tester.widget<Text>(
      find.byKey(const ValueKey<String>('saver-mini-lyric-0')),
    );
    Text second = tester.widget<Text>(
      find.byKey(const ValueKey<String>('saver-mini-lyric-1')),
    );
    expect(first.style?.fontWeight, FontWeight.w500);
    expect(second.style?.fontWeight, FontWeight.w500);
    expect(second.style?.color, first.style?.color);

    // 3.6s 时唱到第二句：当前行加粗高亮，下一行弱化，只展示这两行。
    harness.engine.emitPosition(const Duration(milliseconds: 3600));
    await tester.pumpAndSettle();
    final Finder activeFinder = find.byKey(
      const ValueKey<String>('saver-mini-lyric-1'),
    );
    final Finder nextFinder = find.byKey(
      const ValueKey<String>('saver-mini-lyric-2'),
    );
    expect(activeFinder, findsOneWidget);
    expect(nextFinder, findsOneWidget);
    expect(find.text('第一句'), findsNothing);
    final Text active = tester.widget<Text>(activeFinder);
    final Text next = tester.widget<Text>(nextFinder);
    expect(active.data, '第二句');
    expect(next.data, '第三句');
    expect(active.style?.fontWeight, FontWeight.w700);
    expect(next.style?.fontWeight, FontWeight.w500);
    expect(active.style?.color, _testTheme().colorScheme.onSurface);
    expect(next.style?.color, isNot(active.style?.color));
    expect(
      next.style!.color!.a,
      lessThan(active.style!.color!.a),
      reason: '下一行应弱化透明度',
    );

    // 旧版大圆角歌词卡片与「歌词数据异常」占位卡已移除。
    expect(
      find.byKey(const ValueKey<String>('saver-lyrics-stage-song-1')),
      findsNothing,
    );
    expect(find.text(SaverLyricsController.invalidMessage), findsNothing);

    // 保存入口移到椒盐式底部图标行，仍回调原保存逻辑。
    await tester.tap(find.byKey(const Key('saver-now-playing-save')));
    await tester.pump();
    expect(harness.saved.map((song) => song.id).toList(), <String>['song-1']);
  });

  testWidgets('点按迷你歌词进入全屏同步歌词，收起后回到封面，全程共用同一份歌词不重复请求', (tester) async {
    int requests = 0;
    final SaverLyricsController lyrics = SaverLyricsController(
      loader: (song) async {
        requests++;
        return const LyricLookupResult.found(KugouLyric(content: _lrcText));
      },
    );
    addTearDown(lyrics.dispose);
    final harness = await _pumpPlayer(
      tester,
      lyrics: lyrics,
      queue: <Song>[_song('song-1')],
    );
    harness.engine.emitPosition(const Duration(milliseconds: 3600));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('saver-lyrics-preview')), findsOneWidget);
    await tester.tap(find.byKey(const Key('saver-lyrics-preview')));
    await tester.pumpAndSettle();

    // 全屏歌词：封面与迷你歌词让位给完整同步歌词列表，顶部仍显示歌名/歌手和收起按钮。
    expect(find.byKey(const Key('saver-fullscreen-lyrics')), findsOneWidget);
    expect(find.byType(SaverLyricsView), findsOneWidget);
    expect(find.byType(SaverLyricsMiniView), findsNothing);
    expect(find.byKey(const Key('saver-now-playing-cover')), findsNothing);
    expect(find.text('第一句'), findsOneWidget);
    expect(find.text('第二句'), findsOneWidget);
    expect(find.text('第三句'), findsOneWidget);
    expect(find.text('一路向北'), findsOneWidget);
    expect(find.byTooltip('收起歌词'), findsOneWidget);
    expect(requests, 1, reason: '进入全屏歌词复用已有控制器，不应重新请求歌词');
    expect(harness.engine.seekPositions, isEmpty, reason: '点按整块迷你歌词只负责展开，不误触逐行跳转');
    expect(
      tester.widget<Text>(find.text('第二句')).style?.color,
      _testTheme().colorScheme.primary,
    );
    // 全屏歌词下仍保留进度条与三键播控。
    expect(find.byKey(const Key('saver-now-playing-progress')), findsOneWidget);
    expect(find.byTooltip('暂停'), findsOneWidget);
    expect(find.byTooltip('上一首'), findsOneWidget);
    expect(find.byTooltip('下一首'), findsOneWidget);

    // 左上按钮收起：回到封面 + 迷你歌词，控制器与请求次数保持不变。
    await tester.tap(find.byKey(const Key('saver-now-playing-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('saver-fullscreen-lyrics')), findsNothing);
    expect(find.byType(SaverLyricsMiniView), findsOneWidget);
    expect(find.byKey(const Key('saver-now-playing-cover')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey<String>('saver-mini-lyric-1'))).style?.fontWeight,
      FontWeight.w700,
    );
    expect(requests, 1);
  });

  testWidgets('全屏歌词时系统返回键先收起歌词，不直接退出播放页', (tester) async {
    final SaverLyricsController lyrics = _validLyrics();
    await _pumpPlayer(
      tester,
      lyrics: lyrics,
      queue: <Song>[_song('song-1')],
    );
    await tester.tap(find.byKey(const Key('saver-lyrics-preview')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('saver-fullscreen-lyrics')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('saver-fullscreen-lyrics')), findsNothing);
    expect(find.byType(SaverLyricsMiniView), findsOneWidget);
    expect(find.byKey(const Key('saver-now-playing-cover')), findsOneWidget);
    expect(find.byType(SaverNowPlayingPage), findsOneWidget);
  });

  testWidgets('歌词数据异常时常规播放页只显示两行克制提示，进入全屏歌词后才能重试恢复', (tester) async {
    int calls = 0;
    final SaverLyricsController lyrics = SaverLyricsController(
      loader: (song) async {
        calls++;
        if (calls == 1) return const LyricLookupResult.invalidData();
        return const LyricLookupResult.found(KugouLyric(content: _lrcText));
      },
    );
    addTearDown(lyrics.dispose);
    await _pumpPlayer(
      tester,
      lyrics: lyrics,
      queue: <Song>[_song('song-1')],
    );

    expect(calls, 1);
    expect(lyrics.status, SaverLyricsStatus.error);
    expect(find.byType(SaverLyricsMiniView), findsOneWidget);
    expect(find.text(SaverLyricsController.invalidMessage), findsOneWidget);
    expect(find.text('点按查看并重试'), findsOneWidget);
    expect(find.text('重试'), findsNothing, reason: '常规播放页不展开大错误卡片，也不在迷你歌词里放重试按钮');
    expect(find.byType(SaverLyricsView), findsNothing);
    expect(find.byKey(const Key('saver-now-playing-cover')), findsOneWidget);

    // 点按迷你歌词进入全屏歌词：完整错误说明与重试按钮在这里出现。
    await tester.tap(find.byKey(const Key('saver-lyrics-preview')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('saver-fullscreen-lyrics')), findsOneWidget);
    expect(find.text(SaverLyricsController.invalidMessage), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('第一句'), findsNothing);
    expect(calls, 1);

    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(lyrics.status, SaverLyricsStatus.ready);
    expect(find.text(SaverLyricsController.invalidMessage), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(find.text('第一句'), findsOneWidget);

    await tester.tap(find.byKey(const Key('saver-now-playing-back')));
    await tester.pumpAndSettle();
    expect(find.byType(SaverLyricsMiniView), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('saver-mini-lyric-0')), findsOneWidget);
  });

  testWidgets('小屏与深色主题下页面不溢出，播控与底部入口可滚动到达', (tester) async {
    final SaverLyricsController lyrics = _validLyrics();
    await _pumpPlayer(
      tester,
      lyrics: lyrics,
      queue: <Song>[_song('song-1')],
      size: const Size(320, 568),
      brightness: Brightness.dark,
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('saver-now-playing-cover')), findsOneWidget);
    expect(find.byType(SaverLyricsMiniView), findsOneWidget);
    expect(find.byKey(const Key('saver-now-playing-progress')), findsOneWidget);

    final Finder queueButton = find.byKey(const Key('saver-now-playing-queue'));
    await tester.scrollUntilVisible(
      queueButton,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(queueButton.hitTestable(), findsOneWidget);
    expect(find.byKey(const Key('saver-now-playing-favorite')), findsOneWidget);
    expect(find.byKey(const Key('saver-now-playing-save')), findsOneWidget);
    expect(find.byKey(const Key('saver-play-mode-button')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
