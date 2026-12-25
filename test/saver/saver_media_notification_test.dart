import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:md3music/core/services/media_notification_service.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/saver/saver_favorites.dart';
import 'package:md3music/saver/saver_media_notification.dart';
import 'package:md3music/saver/saver_player.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';

const _coverA = 'http://imge.kugou.com/stdmusic/400/20260101/cover-a.jpg';
const _coverAHigh = 'http://imge.kugou.com/stdmusic/1440/20260101/cover-a.jpg';
const _coverB = 'https://imgessl.kugou.com/stdmusic/240/20260101/cover-b.jpg';
const _coverBHigh =
    'https://imgessl.kugou.com/stdmusic/1440/20260101/cover-b.jpg';

const _favoriteBrief = KugouPlaylistBrief(
  id: 'special-1',
  name: '我喜欢',
  songCount: 5,
  listId: 'list-123',
  globalCollectionId: 'gcid-123',
);

Song _song(
  String id, {
  String? title,
  String artist = '歌手',
  String album = '专辑',
  Duration duration = const Duration(minutes: 4),
  String? artworkUri,
  bool isOnline = true,
}) {
  return Song(
    id: id,
    title: title ?? '歌曲$id',
    artist: artist,
    album: album,
    duration: duration,
    artworkUri: artworkUri,
    isOnline: isOnline,
    albumId: 'album-$id',
    albumAudioId: 'audio-$id',
  );
}

/// 保存器单测同款最小音频引擎替身；同步广播状态/位置，便于测试即时观察。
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

  Duration? loadedDuration = const Duration(minutes: 4);
  int playCalls = 0;
  int pauseCalls = 0;
  int seekCalls = 0;
  final List<String> loadedUrls = <String>[];
  final List<Duration> seekPositions = <Duration>[];

  @override
  Stream<PlayerState> get playerStateStream => _state.stream;

  @override
  Stream<Duration> get positionStream => _position.stream;

  @override
  Stream<Duration?> get durationStream => _duration.stream;

  @override
  Stream<PlayerException> get errorStream => _error.stream;

  void emitState(bool playing, ProcessingState processingState) {
    if (!_state.isClosed) _state.add(PlayerState(playing, processingState));
  }

  void emitPosition(Duration value) {
    position = value;
    if (!_position.isClosed) _position.add(value);
  }

  @override
  Future<Duration?> setUrl(String url, {Duration? initialPosition}) async {
    loadedUrls.add(url);
    final start = initialPosition ?? Duration.zero;
    position = start;
    bufferedPosition = start;
    final value = loadedDuration;
    if (value != null && !_duration.isClosed) _duration.add(value);
    return value;
  }

  @override
  Future<void> play() async {
    playCalls++;
    emitState(true, ProcessingState.ready);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    emitState(false, ProcessingState.ready);
  }

  @override
  Future<void> stop() async {
    position = Duration.zero;
    bufferedPosition = Duration.zero;
    emitState(false, ProcessingState.idle);
  }

  @override
  Future<void> seek(Duration value) async {
    seekCalls++;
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

/// 所有歌曲都解析为完整无损音源，不访问网络。
class _FakeSaverPlaybackGateway implements SaverPlaybackGateway {
  @override
  bool isLoggedIn = true;

  @override
  bool hasVipToken = true;

  @override
  Future<KugouPlayUrl?> resolve(Song song, {required String quality}) async {
    return KugouPlayUrl(
      url: 'https://cdn.example/${song.id}.flac',
      quality: quality,
      isTrial: false,
    );
  }

  @override
  Future<bool> refreshSession() async => true;
}

class _BridgeHarness {
  _BridgeHarness({
    bool attachSystemCallbacks = false,
    DateTime? now,
    Duration positionRefreshInterval = const Duration(seconds: 5),
    Duration positionJumpThreshold = const Duration(seconds: 5),
  }) : now = now ?? DateTime(2026, 5, 1, 9, 30),
       engine = _FakeSaverAudioEngine(),
       gateway = _FakeSaverPlaybackGateway() {
    favorites = SaverFavoritesController(
      resolvePlaylist: () async => _favoriteBrief,
      addFavorite: (listId, song) async => true,
      removeFavorite: (listId, song) async => true,
    );
    player = SaverPlayerController(engine: engine, gateway: gateway);
    bridge = SaverMediaNotificationBridge(
      player: player,
      favorites: favorites,
      updateNotification: (payload) async {
        updates.add(payload);
        if (throwOnUpdate) throw StateError('update failed');
        final handler = onUpdate;
        if (handler != null) await handler(payload);
      },
      hideNotification: () async {
        hideCalls++;
        if (throwOnHide) throw StateError('hide failed');
      },
      notifyReady: () async {
        readyCalls++;
        if (throwOnReady) throw StateError('ready failed');
      },
      attachSystemCallbacks: attachSystemCallbacks,
      positionRefreshInterval: positionRefreshInterval,
      positionJumpThreshold: positionJumpThreshold,
      clock: () => this.now,
    );
  }

  final _FakeSaverAudioEngine engine;
  final _FakeSaverPlaybackGateway gateway;
  late final SaverFavoritesController favorites;
  late final SaverPlayerController player;
  late final SaverMediaNotificationBridge bridge;
  final List<SaverMediaNotificationPayload> updates =
      <SaverMediaNotificationPayload>[];
  DateTime now;
  int hideCalls = 0;
  int readyCalls = 0;
  bool throwOnUpdate = false;
  bool throwOnHide = false;
  bool throwOnReady = false;
  Future<void> Function(SaverMediaNotificationPayload payload)? onUpdate;

  Future<void> dispose() async {
    bridge.dispose();
    player.dispose();
    favorites.dispose();
    await _pumpEventQueue();
  }
}

/// 等待 unawaited 链上的微任务全部完成（不发送任何平台消息）。
Future<void> _pumpEventQueue() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

typedef _SystemCallbackSnapshot = ({
  void Function()? previous,
  void Function()? next,
  void Function()? togglePlayPause,
  void Function()? play,
  void Function()? pause,
  void Function()? toggleFavorite,
  void Function(int)? seekTo,
  void Function(String)? setLoopMode,
  void Function(bool)? setShuffle,
  void Function()? cyclePlayMode,
});

_SystemCallbackSnapshot _readSystemCallbacks() {
  return (
    previous: MediaNotificationService.onPrevious,
    next: MediaNotificationService.onNext,
    togglePlayPause: MediaNotificationService.onTogglePlayPause,
    play: MediaNotificationService.onPlay,
    pause: MediaNotificationService.onPause,
    toggleFavorite: MediaNotificationService.onToggleFavorite,
    seekTo: MediaNotificationService.onSeekTo,
    setLoopMode: MediaNotificationService.onSetLoopMode,
    setShuffle: MediaNotificationService.onSetShuffle,
    cyclePlayMode: MediaNotificationService.onCyclePlayMode,
  );
}

void _clearSystemCallbacks() {
  MediaNotificationService.onPrevious = null;
  MediaNotificationService.onNext = null;
  MediaNotificationService.onTogglePlayPause = null;
  MediaNotificationService.onPlay = null;
  MediaNotificationService.onPause = null;
  MediaNotificationService.onToggleFavorite = null;
  MediaNotificationService.onSeekTo = null;
  MediaNotificationService.onSetLoopMode = null;
  MediaNotificationService.onSetShuffle = null;
  MediaNotificationService.onCyclePlayMode = null;
}

void _restoreSystemCallbacks(_SystemCallbackSnapshot snapshot) {
  MediaNotificationService.onPrevious = snapshot.previous;
  MediaNotificationService.onNext = snapshot.next;
  MediaNotificationService.onTogglePlayPause = snapshot.togglePlayPause;
  MediaNotificationService.onPlay = snapshot.play;
  MediaNotificationService.onPause = snapshot.pause;
  MediaNotificationService.onToggleFavorite = snapshot.toggleFavorite;
  MediaNotificationService.onSeekTo = snapshot.seekTo;
  MediaNotificationService.onSetLoopMode = snapshot.setLoopMode;
  MediaNotificationService.onSetShuffle = snapshot.setShuffle;
  MediaNotificationService.onCyclePlayMode = snapshot.cyclePlayMode;
}

/// 所有媒体命令都抛错的播放器：验证桥接吞掉异常、不向原生回调泄露。
class _ThrowingMediaPlayer extends SaverPlayerController {
  _ThrowingMediaPlayer({required super.engine, required super.gateway});

  @override
  bool get playing => true;

  @override
  Future<void> previous() async => throw StateError('previous failed');

  @override
  Future<void> next() async => throw StateError('next failed');

  @override
  Future<void> togglePlayback() async => throw StateError('toggle failed');

  @override
  Future<void> seek(Duration target) async => throw StateError('seek failed');

  @override
  Future<void> setPlayMode(SaverPlayMode mode) async =>
      throw StateError('setPlayMode failed');

  @override
  Future<void> cyclePlayMode() async => throw StateError('cycle failed');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SaverMediaNotificationBridge 通知快照与刷新', () {
    test('init 启动时调用一次 ready 并立即推送当前歌曲的完整快照', () async {
      final h = _BridgeHarness(now: DateTime(2026, 5, 1, 9, 30));
      addTearDown(h.dispose);
      h.engine.loadedDuration = const Duration(minutes: 4, seconds: 12);
      final song = _song(
        'h1',
        title: '晴天.mp3',
        artist: '周杰伦',
        album: '叶惠美',
        duration: const Duration(minutes: 4),
        artworkUri: _coverA,
      );
      await h.player.playFromQueue([song], 0);
      expect(h.player.playing, isTrue);

      await h.bridge.init();

      expect(h.readyCalls, 1);
      expect(h.updates, hasLength(1));
      expect(h.hideCalls, 0);
      final payload = h.updates.single;
      expect(payload.songId, 'h1');
      expect(payload.title, '晴天');
      expect(payload.artist, '周杰伦');
      expect(payload.album, '叶惠美');
      expect(payload.albumArtist, '周杰伦');
      expect(payload.artUrl, _coverAHigh);
      expect(payload.isPlaying, isTrue);
      expect(payload.position, Duration.zero);
      expect(payload.duration, const Duration(minutes: 4, seconds: 12));
      expect(payload.isFavorited, isFalse);
      expect(payload.loopMode, 'off');
      expect(payload.shuffleEnabled, isFalse);
      expect(payload.playbackRate, 1.0);
      expect(payload.desktopLyricEnabled, isFalse);
    });

    test('无封面时 artUrl 为 null；播放器未给时长时回落歌曲时长', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      h.engine.loadedDuration = null;
      final song = _song(
        'h2',
        title: '没有封面.flac',
        duration: const Duration(minutes: 3, seconds: 5),
      );
      await h.player.playFromQueue([song], 0);

      h.bridge.start();

      expect(h.updates, hasLength(1));
      expect(h.updates.single.title, '没有封面');
      expect(h.updates.single.artUrl, isNull);
      expect(h.updates.single.duration, const Duration(minutes: 3, seconds: 5));
    });

    test('start 幂等：重复调用不重复监听、不重复 ready、不重复首推', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      await h.player.playFromQueue([_song('a')], 0);

      h.bridge.start();
      h.bridge.start();
      await h.bridge.init();
      await _pumpEventQueue();
      expect(h.readyCalls, 1);
      expect(h.updates, hasLength(1));

      h.now = h.now.add(const Duration(milliseconds: 500));
      h.engine.emitPosition(const Duration(seconds: 1));
      expect(h.updates, hasLength(1));
    });

    test('暂停/恢复立即刷新 isPlaying 与当前位置；大幅位置跳变立即同步', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      await h.player.playFromQueue([_song('a')], 0);
      h.bridge.start();
      expect(h.updates, hasLength(1));

      // 37s 相对上次推送 0s 为大幅跳变（seek/恢复），不等 5s 窗口立即同步。
      h.engine.emitPosition(const Duration(seconds: 37));
      expect(h.updates, hasLength(2));
      expect(h.updates.last.position, const Duration(seconds: 37));

      await h.player.togglePlayback();
      expect(h.player.playing, isFalse);
      expect(h.updates, hasLength(3));
      expect(h.updates.last.isPlaying, isFalse);
      expect(h.updates.last.position, const Duration(seconds: 37));

      h.now = h.now.add(const Duration(milliseconds: 200));
      await h.player.togglePlayback();
      expect(h.player.playing, isTrue);
      expect(h.updates, hasLength(4));
      expect(h.updates.last.isPlaying, isTrue);
      expect(h.updates.last.position, const Duration(seconds: 37));
    });

    test('切歌立即推送新歌，旧歌的位置通知不会让通知回到旧歌', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      final a = _song(
        'a',
        title: '旧歌',
        artist: '歌手A',
        album: '专辑A',
        artworkUri: _coverA,
      );
      final b = _song(
        'b',
        title: '新歌',
        artist: '歌手B',
        album: '专辑B',
        artworkUri: _coverB,
      );
      await h.player.playFromQueue([a, b], 0);
      h.bridge.start();
      expect(h.updates.last.songId, 'a');
      expect(h.updates.last.artUrl, _coverAHigh);

      // 切歌前旧歌的高频位置变化仍在节流窗口内，不产生旧歌新快照。
      h.engine.emitPosition(const Duration(milliseconds: 300));
      expect(h.updates, hasLength(1));

      await h.player.next();
      expect(h.player.currentSong?.id, 'b');
      expect(h.updates.last.songId, 'b');
      expect(h.updates.last.title, '新歌');
      expect(h.updates.last.artist, '歌手B');
      expect(h.updates.last.album, '专辑B');
      expect(h.updates.last.artUrl, _coverBHigh);
      expect(h.updates.last.isPlaying, isTrue);
      expect(h.updates.last.position, Duration.zero);
      final firstB = h.updates.indexWhere((p) => p.songId == 'b');
      expect(h.updates.skip(firstB).every((p) => p.songId == 'b'), isTrue);

      // 新歌的位置推进只会产生新歌快照，不会覆盖回旧歌。
      h.now = h.now.add(const Duration(milliseconds: 500));
      h.engine.emitPosition(const Duration(milliseconds: 500));
      expect(h.updates.last.songId, 'b');
      expect(h.updates.last.title, '新歌');
    });

    test('旧歌的推送尚未完成时新歌仍立即派发，且不会被旧歌的迟到完成改写', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      final a = _song('a', title: '旧歌');
      final b = _song('b', title: '新歌');
      await h.player.playFromQueue([a, b], 0);
      final oldGate = Completer<void>();
      final calls = <String>[];
      h.onUpdate = (payload) async {
        calls.add(payload.songId);
        if (payload.songId == 'a') await oldGate.future;
      };
      h.bridge.start();
      expect(calls, ['a']);

      // 第一首歌的 updater 还卡着，新歌的推送不得等待它。
      await h.player.next();
      expect(h.updates.last.songId, 'b');
      expect(calls.where((id) => id == 'b'), isNotEmpty);
      expect(calls.last, 'b');

      // 旧歌迟到的完成不产生额外调用，也不改变当前（最新）快照。
      final callsBeforeLateComplete = calls.length;
      oldGate.complete();
      await _pumpEventQueue();
      expect(calls.length, callsBeforeLateComplete);
      expect(h.updates.last.songId, 'b');
      expect(h.updates.last.title, '新歌');
    });

    test('收藏态变化立即刷新红心；其他歌曲的收藏变化不触发当前通知', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      await h.player.playFromQueue([_song('a'), _song('b')], 0);
      h.bridge.start();
      expect(h.updates, hasLength(1));
      expect(h.updates.single.isFavorited, isFalse);

      expect(await h.favorites.toggleFavorite(_song('a')), isTrue);
      expect(h.favorites.isFavorite('a'), isTrue);
      expect(h.updates, hasLength(2));
      expect(h.updates.last.songId, 'a');
      expect(h.updates.last.isFavorited, isTrue);
      expect(h.updates.last.isPlaying, isTrue);

      // 同一节流窗口内，非当前歌曲的红心变化不应重复推送当前通知。
      expect(await h.favorites.toggleFavorite(_song('b')), isTrue);
      expect(h.updates, hasLength(2));

      h.now = h.now.add(const Duration(milliseconds: 100));
      expect(await h.favorites.toggleFavorite(_song('a')), isTrue);
      expect(h.favorites.isFavorite('a'), isFalse);
      expect(h.updates, hasLength(3));
      expect(h.updates.last.isFavorited, isFalse);
    });

    test('高频位置通知按 5 秒窗口节流：200ms 一次共 12 秒只额外全量推送 2 次', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      await h.player.playFromQueue(
        [_song('a', duration: const Duration(minutes: 5))],
        0,
      );
      h.bridge.start();
      final startTime = h.now;
      expect(h.updates, hasLength(1));
      expect(h.updates.single.position, Duration.zero);

      // 前 10 秒：每 200ms 一次位置回调（共 50 次），只在 5s / 10s 补推。
      for (var i = 1; i <= 50; i++) {
        final elapsed = Duration(milliseconds: i * 200);
        h.now = startTime.add(elapsed);
        h.engine.emitPosition(elapsed);
      }
      expect(h.updates, hasLength(3));
      expect(h.updates[1].position, const Duration(seconds: 5));
      expect(h.updates[2].position, const Duration(seconds: 10));
      expect(h.updates.skip(1).every((p) => p.songId == 'a'), isTrue);
      expect(h.updates.every((p) => p.isPlaying), isTrue);

      // 10~12 秒仍在同一节流窗口内，继续回调也不再增加调用。
      for (var i = 51; i <= 60; i++) {
        final elapsed = Duration(milliseconds: i * 200);
        h.now = startTime.add(elapsed);
        h.engine.emitPosition(elapsed);
      }
      expect(h.updates, hasLength(3));
    });

    test('小步前进受节流约束；播放中大幅度 seek 与暂停中小幅 seek 立即推送', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      await h.player.playFromQueue(
        [_song('a', duration: const Duration(minutes: 5))],
        0,
      );
      h.bridge.start();
      final startTime = h.now;

      h.now = startTime.add(const Duration(milliseconds: 200));
      h.engine.emitPosition(const Duration(seconds: 1));
      expect(h.updates, hasLength(1));

      await h.bridge.handleSeekTo(90000);
      expect(h.engine.seekCalls, 1);
      expect(h.engine.seekPositions.last, const Duration(seconds: 90));
      expect(h.player.position, const Duration(seconds: 90));
      expect(h.updates, hasLength(2));
      expect(h.updates.last.position, const Duration(seconds: 90));
      expect(h.updates.last.isPlaying, isTrue);

      // 暂停中 1s 的小幅 seek 也立即刷新（不受播放中的 5s 节流窗口限制）。
      await h.bridge.handleTogglePlayPause();
      expect(h.player.playing, isFalse);
      expect(h.updates.last.isPlaying, isFalse);
      expect(h.updates.last.position, const Duration(seconds: 90));
      final updatesAfterPause = h.updates.length;

      h.now = h.now.add(const Duration(milliseconds: 100));
      await h.bridge.handleSeekTo(91000);
      expect(h.player.position, const Duration(seconds: 91));
      expect(h.updates.length, updatesAfterPause + 1);
      expect(h.updates.last.position, const Duration(seconds: 91));
      expect(h.updates.last.isPlaying, isFalse);
    });

    test('currentSong 为 null 时隐藏并清空去重；重新播放同一首歌再次推送', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      await h.player.playFromQueue([_song('a'), _song('b')], 0);
      h.bridge.start();
      await _pumpEventQueue();
      expect(h.readyCalls, 1);
      expect(h.updates, hasLength(1));
      expect(h.hideCalls, 0);

      await h.player.stop();
      await _pumpEventQueue();
      expect(h.player.currentSong, isNull);
      expect(h.hideCalls, 1);
      final updatesAfterStop = h.updates.length;

      // 无歌曲期间：收藏变化、播放器空操作、位置事件都不推送，也不重复 hide。
      expect(await h.favorites.toggleFavorite(_song('b')), isTrue);
      await h.player.togglePlayback();
      h.now = h.now.add(const Duration(seconds: 6));
      h.engine.emitPosition(const Duration(seconds: 3));
      await _pumpEventQueue();
      expect(h.updates.length, updatesAfterStop);
      expect(h.hideCalls, 1);

      // 去重状态已清空：同一首歌（收藏态不变）重新播放也立即重新推送。
      await h.player.playFromQueue([_song('a')], 0);
      expect(h.updates.length, greaterThan(updatesAfterStop));
      expect(h.updates.last.songId, 'a');
      expect(h.updates.last.isPlaying, isTrue);
      expect(h.updates.last.isFavorited, isFalse);
      expect(h.hideCalls, 1);
    });

    test('平台回调抛错被捕获，不阻断启动与后续状态刷新', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      h.throwOnReady = true;
      h.throwOnUpdate = true;
      h.throwOnHide = true;
      await h.player.playFromQueue([_song('a')], 0);

      await h.bridge.init();
      await _pumpEventQueue();
      expect(h.readyCalls, 1);
      expect(h.updates, hasLength(1));

      await h.player.togglePlayback(); // 暂停：update 再次抛错但被吞掉
      await _pumpEventQueue();
      expect(h.updates, hasLength(2));
      expect(h.updates.last.isPlaying, isFalse);

      await h.player.stop(); // 清空歌曲：hide 抛错但被吞掉
      await _pumpEventQueue();
      expect(h.hideCalls, 1);

      h.throwOnUpdate = false;
      await h.player.playFromQueue([_song('a')], 0);
      await _pumpEventQueue();
      expect(h.updates.last.songId, 'a');
      expect(h.updates.last.isPlaying, isTrue);
      expect(h.updates.last.isFavorited, isFalse);
    });
  });

  group('SaverMediaNotificationBridge 播放模式映射与媒体键处理', () {
    test('loopModeFor：order→off、repeatAll→all、repeatOne→one、shuffle→all', () {
      expect(
        SaverMediaNotificationBridge.loopModeFor(SaverPlayMode.order),
        'off',
      );
      expect(
        SaverMediaNotificationBridge.loopModeFor(SaverPlayMode.repeatAll),
        'all',
      );
      expect(
        SaverMediaNotificationBridge.loopModeFor(SaverPlayMode.repeatOne),
        'one',
      );
      expect(
        SaverMediaNotificationBridge.loopModeFor(SaverPlayMode.shuffle),
        'all',
      );
    });

    test('系统循环/随机目标态立即改变播放模式并刷新通知 payload', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      await h.player.playFromQueue([_song('a'), _song('b')], 0);
      h.bridge.start();
      expect(h.updates.last.loopMode, 'off');
      expect(h.updates.last.shuffleEnabled, isFalse);

      await h.bridge.handleSetLoopMode('one');
      expect(h.player.playMode, SaverPlayMode.repeatOne);
      expect(h.updates.last.loopMode, 'one');
      expect(h.updates.last.shuffleEnabled, isFalse);

      await h.bridge.handleSetLoopMode('all');
      expect(h.player.playMode, SaverPlayMode.repeatAll);
      expect(h.updates.last.loopMode, 'all');
      expect(h.updates.last.shuffleEnabled, isFalse);

      await h.bridge.handleSetLoopMode('off');
      expect(h.player.playMode, SaverPlayMode.order);
      expect(h.updates.last.loopMode, 'off');
      expect(h.updates.last.shuffleEnabled, isFalse);

      final countBeforeUnknown = h.updates.length;
      await h.bridge.handleSetLoopMode('shuffle');
      await h.bridge.handleSetLoopMode('invalid');
      expect(h.player.playMode, SaverPlayMode.order);
      expect(h.updates.length, countBeforeUnknown);

      await h.bridge.handleSetShuffle(true);
      expect(h.player.playMode, SaverPlayMode.shuffle);
      expect(h.updates.last.loopMode, 'all');
      expect(h.updates.last.shuffleEnabled, isTrue);

      final countAfterShuffle = h.updates.length;
      await h.bridge.handleSetShuffle(true);
      expect(h.updates.length, countAfterShuffle);

      await h.bridge.handleSetShuffle(false);
      expect(h.player.playMode, SaverPlayMode.order);
      expect(h.updates.last.loopMode, 'off');
      expect(h.updates.last.shuffleEnabled, isFalse);
    });

    test('cyclePlayMode 委托播放器循环切换，并逐项推送映射后的模式', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      await h.player.playFromQueue([_song('a'), _song('b')], 0);
      h.bridge.start();

      final seen = <SaverPlayMode>[];
      for (var i = 0; i < SaverPlayMode.values.length; i++) {
        await h.bridge.handleCyclePlayMode();
        final mode = h.player.playMode;
        seen.add(mode);
        expect(
          h.updates.last.loopMode,
          SaverMediaNotificationBridge.loopModeFor(mode),
        );
        expect(h.updates.last.shuffleEnabled, mode == SaverPlayMode.shuffle);
      }
      expect(seen, [
        SaverPlayMode.repeatAll,
        SaverPlayMode.repeatOne,
        SaverPlayMode.shuffle,
        SaverPlayMode.order,
      ]);
      expect(seen.toSet(), SaverPlayMode.values.toSet());
    });

    test('通知栏红心命令切换当前歌曲收藏态并立即刷新 isFavorited', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      await h.player.playFromQueue([_song('a'), _song('b')], 0);
      h.bridge.start();
      expect(h.updates, hasLength(1));
      expect(h.updates.last.isFavorited, isFalse);

      await h.bridge.handleToggleFavorite();
      expect(h.favorites.isFavorite('a'), isTrue);
      expect(h.updates, hasLength(2));
      expect(h.updates.last.songId, 'a');
      expect(h.updates.last.isFavorited, isTrue);

      await h.bridge.handleToggleFavorite();
      expect(h.favorites.isFavorite('a'), isFalse);
      expect(h.updates, hasLength(3));
      expect(h.updates.last.isFavorited, isFalse);
    });

    test('媒体键处理：上一首/下一首、播放/暂停、seek 驱动播放器并刷新通知', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      await h.player.playFromQueue(
        [_song('a'), _song('b'), _song('c')],
        0,
      );
      h.bridge.start();
      expect(h.updates.last.songId, 'a');

      // order 模式在队首：上一首为安全 no-op，不产生额外加载/推送。
      final urlsBefore = h.engine.loadedUrls.length;
      final updatesBefore = h.updates.length;
      await h.bridge.handlePrevious();
      expect(h.player.currentSong?.id, 'a');
      expect(h.engine.loadedUrls.length, urlsBefore);
      expect(h.updates.length, updatesBefore);

      await h.bridge.handleNext();
      expect(h.player.currentSong?.id, 'b');
      expect(h.updates.last.songId, 'b');
      expect(h.updates.last.isPlaying, isTrue);

      await h.bridge.handleNext();
      expect(h.player.currentSong?.id, 'c');
      expect(h.updates.last.songId, 'c');
      expect(h.updates.last.isPlaying, isTrue);

      await h.bridge.handlePrevious();
      expect(h.player.currentSong?.id, 'b');
      expect(h.updates.last.songId, 'b');
      expect(h.updates.last.isPlaying, isTrue);

      // onPlay 在播放中为空操作，不暂停、不重复推送。
      final playCallsWhilePlaying = h.engine.playCalls;
      final updatesBeforePlay = h.updates.length;
      await h.bridge.handlePlay();
      expect(h.player.playing, isTrue);
      expect(h.engine.playCalls, playCallsWhilePlaying);
      expect(h.updates.length, updatesBeforePlay);

      // onTogglePlayPause 播放中 → 暂停。
      await h.bridge.handleTogglePlayPause();
      expect(h.player.playing, isFalse);
      expect(h.updates.last.isPlaying, isFalse);

      // onPause 已暂停 → 空操作。
      final pauseCallsWhilePaused = h.engine.pauseCalls;
      final updatesBeforePause = h.updates.length;
      await h.bridge.handlePause();
      expect(h.player.playing, isFalse);
      expect(h.engine.pauseCalls, pauseCallsWhilePaused);
      expect(h.updates.length, updatesBeforePause);

      // onPlay 暂停中 → 恢复；onPause 播放中 → 暂停。
      await h.bridge.handlePlay();
      expect(h.player.playing, isTrue);
      expect(h.updates.last.isPlaying, isTrue);

      await h.bridge.handlePause();
      expect(h.player.playing, isFalse);
      expect(h.updates.last.isPlaying, isFalse);

      await h.bridge.handleTogglePlayPause();
      expect(h.player.playing, isTrue);
      expect(h.updates.last.isPlaying, isTrue);

      await h.bridge.handleTogglePlayPause();
      expect(h.player.playing, isFalse);
      expect(h.updates.last.isPlaying, isFalse);

      final seeksBefore = h.engine.seekCalls;
      h.now = h.now.add(const Duration(milliseconds: 300));
      await h.bridge.handleSeekTo(42000);
      expect(h.engine.seekCalls, seeksBefore + 1);
      expect(h.player.position, const Duration(seconds: 42));
      expect(h.engine.position, const Duration(seconds: 42));
      expect(h.updates.last.position, const Duration(seconds: 42));
      expect(h.updates.last.isPlaying, isFalse);

      await h.bridge.handleCyclePlayMode();
      expect(h.player.playMode, SaverPlayMode.repeatAll);
      expect(h.updates.last.loopMode, 'all');
      expect(h.updates.last.isPlaying, isFalse);
    });

    test('媒体命令处理捕获播放器异常，不向原生回调抛错', () async {
      final engine = _FakeSaverAudioEngine();
      final favorites = SaverFavoritesController(
        resolvePlaylist: () async => _favoriteBrief,
        addFavorite: (listId, song) async => true,
        removeFavorite: (listId, song) async => true,
      );
      final player = _ThrowingMediaPlayer(
        engine: engine,
        gateway: _FakeSaverPlaybackGateway(),
      );
      var updates = 0;
      final bridge = SaverMediaNotificationBridge(
        player: player,
        favorites: favorites,
        updateNotification: (payload) async {
          updates++;
        },
        hideNotification: () async {},
        notifyReady: () async {},
        attachSystemCallbacks: false,
      );
      addTearDown(() async {
        bridge.dispose();
        player.dispose();
        favorites.dispose();
        await _pumpEventQueue();
      });

      bridge.start();
      expect(updates, 0);
      await expectLater(bridge.handlePrevious(), completes);
      await expectLater(bridge.handleNext(), completes);
      await expectLater(bridge.handleTogglePlayPause(), completes);
      await expectLater(bridge.handlePlay(), completes);
      await expectLater(bridge.handlePause(), completes);
      await expectLater(bridge.handleSeekTo(1000), completes);
      await expectLater(bridge.handleSetLoopMode('one'), completes);
      await expectLater(bridge.handleSetLoopMode('off'), completes);
      await expectLater(bridge.handleSetShuffle(true), completes);
      await expectLater(bridge.handleSetShuffle(false), completes);
      await expectLater(bridge.handleCyclePlayMode(), completes);
      await _pumpEventQueue();
    });
  });

  group('SaverMediaNotificationBridge 释放与全局回调归属', () {
    late _SystemCallbackSnapshot savedCallbacks;

    setUp(() {
      savedCallbacks = _readSystemCallbacks();
      _clearSystemCallbacks();
    });

    tearDown(() {
      _restoreSystemCallbacks(savedCallbacks);
    });

    test('dispose 取消监听并隐藏本实例通知；之后不再推送，重复 dispose/start 安全', () async {
      final h = _BridgeHarness();
      addTearDown(h.dispose);
      await h.player.playFromQueue([_song('a'), _song('b')], 0);
      h.bridge.start();
      expect(h.updates, hasLength(1));
      expect(h.hideCalls, 0);

      h.bridge.dispose();
      expect(h.hideCalls, 1);
      final updatesAtDispose = h.updates.length;
      await _pumpEventQueue();

      await h.player.togglePlayback();
      await h.favorites.toggleFavorite(_song('a'));
      h.now = h.now.add(const Duration(seconds: 10));
      h.engine.emitPosition(const Duration(seconds: 20));
      await _pumpEventQueue();
      expect(h.updates.length, updatesAtDispose);
      expect(h.hideCalls, 1);

      h.bridge.dispose();
      h.bridge.start();
      await _pumpEventQueue();
      expect(h.updates.length, updatesAtDispose);
      expect(h.hideCalls, 1);
      expect(h.readyCalls, 1);
    });

    test('start 装配十个全局媒体回调；dispose 只清空回调且旧闭包不再生效', () async {
      final h = _BridgeHarness(attachSystemCallbacks: true);
      addTearDown(h.dispose);
      await h.player.playFromQueue([_song('a'), _song('b')], 0);

      h.bridge.start();
      expect(h.readyCalls, 1);
      expect(h.updates, hasLength(1));
      final assigned = _readSystemCallbacks();
      expect(assigned.previous, isNotNull);
      expect(assigned.next, isNotNull);
      expect(assigned.togglePlayPause, isNotNull);
      expect(assigned.play, isNotNull);
      expect(assigned.pause, isNotNull);
      expect(assigned.toggleFavorite, isNotNull);
      expect(assigned.seekTo, isNotNull);
      expect(assigned.setLoopMode, isNotNull);
      expect(assigned.setShuffle, isNotNull);
      expect(assigned.cyclePlayMode, isNotNull);

      // 模拟原生侧入站：直接触发全局回调（trampoline → unawaited handler）。
      MediaNotificationService.onTogglePlayPause!();
      await _pumpEventQueue();
      expect(h.player.playing, isFalse);
      expect(h.updates.last.isPlaying, isFalse);

      MediaNotificationService.onTogglePlayPause!();
      await _pumpEventQueue();
      expect(h.player.playing, isTrue);
      expect(h.updates.last.isPlaying, isTrue);

      MediaNotificationService.onPause!();
      await _pumpEventQueue();
      expect(h.player.playing, isFalse);

      MediaNotificationService.onPlay!();
      await _pumpEventQueue();
      expect(h.player.playing, isTrue);

      MediaNotificationService.onPlay!();
      await _pumpEventQueue();
      expect(h.player.playing, isTrue, reason: '播放中收到 onPlay 不应切换为暂停');

      MediaNotificationService.onToggleFavorite!();
      await _pumpEventQueue();
      expect(h.favorites.isFavorite('a'), isTrue);
      expect(h.updates.last.isFavorited, isTrue);

      MediaNotificationService.onSeekTo!(15000);
      await _pumpEventQueue();
      expect(h.player.position, const Duration(seconds: 15));
      expect(h.updates.last.position, const Duration(seconds: 15));

      MediaNotificationService.onSetLoopMode!('one');
      await _pumpEventQueue();
      expect(h.player.playMode, SaverPlayMode.repeatOne);
      expect(h.updates.last.loopMode, 'one');

      MediaNotificationService.onSetShuffle!(true);
      await _pumpEventQueue();
      expect(h.player.playMode, SaverPlayMode.shuffle);
      expect(h.updates.last.loopMode, 'all');
      expect(h.updates.last.shuffleEnabled, isTrue);

      MediaNotificationService.onSetLoopMode!('off');
      await _pumpEventQueue();
      expect(h.player.playMode, SaverPlayMode.order);
      expect(h.updates.last.loopMode, 'off');

      MediaNotificationService.onCyclePlayMode!();
      await _pumpEventQueue();
      expect(h.player.playMode, SaverPlayMode.repeatAll);
      expect(h.updates.last.loopMode, 'all');

      MediaNotificationService.onNext!();
      await _pumpEventQueue();
      expect(h.player.currentSong?.id, 'b');
      expect(h.updates.last.songId, 'b');

      MediaNotificationService.onPrevious!();
      await _pumpEventQueue();
      expect(h.player.currentSong?.id, 'a');
      expect(h.updates.last.songId, 'a');

      h.bridge.dispose();
      final cleared = _readSystemCallbacks();
      expect(cleared.previous, isNull);
      expect(cleared.next, isNull);
      expect(cleared.togglePlayPause, isNull);
      expect(cleared.play, isNull);
      expect(cleared.pause, isNull);
      expect(cleared.toggleFavorite, isNull);
      expect(cleared.seekTo, isNull);
      expect(cleared.setLoopMode, isNull);
      expect(cleared.setShuffle, isNull);
      expect(cleared.cyclePlayMode, isNull);
      expect(h.hideCalls, 1);

      final updatesAtDispose = h.updates.length;
      final hideAtDispose = h.hideCalls;
      assigned.togglePlayPause!();
      h.engine.emitPosition(const Duration(seconds: 30));
      await _pumpEventQueue();
      expect(h.player.playing, isTrue, reason: '已释放实例的旧闭包不再执行媒体命令');
      expect(h.updates.length, updatesAtDispose);
      expect(h.hideCalls, hideAtDispose);
    });

    test('旧实例 dispose 不清理新实例的全局回调，也不隐藏新实例的通知', () async {
      final h = _BridgeHarness(attachSystemCallbacks: true);
      addTearDown(h.dispose);
      await h.player.playFromQueue([_song('a'), _song('b')], 0);
      h.bridge.start();
      expect(h.updates, hasLength(1));
      final firstCallbacks = _readSystemCallbacks();

      final secondUpdates = <SaverMediaNotificationPayload>[];
      var secondHideCalls = 0;
      var secondReadyCalls = 0;
      final second = SaverMediaNotificationBridge(
        player: h.player,
        favorites: h.favorites,
        updateNotification: (payload) async {
          secondUpdates.add(payload);
        },
        hideNotification: () async {
          secondHideCalls++;
        },
        notifyReady: () async {
          secondReadyCalls++;
        },
        attachSystemCallbacks: true,
        clock: () => h.now,
      );
      addTearDown(second.dispose);
      second.start();
      expect(secondReadyCalls, 1);
      expect(secondUpdates, hasLength(1));
      expect(secondUpdates.single.songId, 'a');
      final secondCallbacks = _readSystemCallbacks();
      expect(secondCallbacks.previous, isNotNull);
      expect(secondCallbacks.previous, isNot(same(firstCallbacks.previous)));
      expect(secondCallbacks.next, isNot(same(firstCallbacks.next)));
      expect(MediaNotificationService.onNext, same(secondCallbacks.next));

      h.bridge.dispose();
      final afterFirstDispose = _readSystemCallbacks();
      expect(afterFirstDispose.previous, same(secondCallbacks.previous));
      expect(afterFirstDispose.next, same(secondCallbacks.next));
      expect(
        afterFirstDispose.togglePlayPause,
        same(secondCallbacks.togglePlayPause),
      );
      expect(afterFirstDispose.play, same(secondCallbacks.play));
      expect(afterFirstDispose.pause, same(secondCallbacks.pause));
      expect(
        afterFirstDispose.toggleFavorite,
        same(secondCallbacks.toggleFavorite),
      );
      expect(afterFirstDispose.seekTo, same(secondCallbacks.seekTo));
      expect(afterFirstDispose.setLoopMode, same(secondCallbacks.setLoopMode));
      expect(afterFirstDispose.setShuffle, same(secondCallbacks.setShuffle));
      expect(
        afterFirstDispose.cyclePlayMode,
        same(secondCallbacks.cyclePlayMode),
      );
      expect(h.hideCalls, 0, reason: '已被新实例接管时，旧实例 dispose 不应隐藏通知');
      expect(secondHideCalls, 0);

      final firstUpdates = h.updates.length;
      final firstReadyCalls = h.readyCalls;
      MediaNotificationService.onTogglePlayPause!();
      await _pumpEventQueue();
      expect(h.player.playing, isFalse);
      expect(secondUpdates.last.isPlaying, isFalse);
      expect(h.updates.length, firstUpdates, reason: '全局回调应只路由到新实例');
      expect(h.readyCalls, firstReadyCalls);

      second.dispose();
      final afterSecondDispose = _readSystemCallbacks();
      expect(afterSecondDispose.previous, isNull);
      expect(afterSecondDispose.next, isNull);
      expect(afterSecondDispose.togglePlayPause, isNull);
      expect(afterSecondDispose.play, isNull);
      expect(afterSecondDispose.pause, isNull);
      expect(afterSecondDispose.toggleFavorite, isNull);
      expect(afterSecondDispose.seekTo, isNull);
      expect(afterSecondDispose.setLoopMode, isNull);
      expect(afterSecondDispose.setShuffle, isNull);
      expect(afterSecondDispose.cyclePlayMode, isNull);
      expect(secondHideCalls, 1);
    });

    test('attachSystemCallbacks=false 时不读写任何全局媒体回调', () async {
      final h = _BridgeHarness(attachSystemCallbacks: false);
      addTearDown(h.dispose);
      void sentinelPrevious() {}
      void sentinelNext() {}
      MediaNotificationService.onPrevious = sentinelPrevious;
      MediaNotificationService.onNext = sentinelNext;
      await h.player.playFromQueue([_song('a')], 0);

      h.bridge.start();
      expect(h.updates, hasLength(1));
      expect(MediaNotificationService.onPrevious, same(sentinelPrevious));
      expect(MediaNotificationService.onNext, same(sentinelNext));

      await h.player.togglePlayback();
      h.bridge.dispose();
      expect(MediaNotificationService.onPrevious, same(sentinelPrevious));
      expect(MediaNotificationService.onNext, same(sentinelNext));
    });
  });
}
