import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/saver/saver_player.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';

Song _song(String id) => Song(
  id: id,
  title: '歌曲$id',
  artist: '歌手',
  album: '专辑',
  duration: const Duration(minutes: 4),
  isOnline: true,
  albumId: 'album-$id',
  albumAudioId: 'audio-$id',
);

KugouPlayUrl _full(String url, String quality) =>
    KugouPlayUrl(url: url, quality: quality, isTrial: false);

KugouPlayUrl _trial(String url, {String quality = 'flac'}) =>
    KugouPlayUrl(url: url, quality: quality, isTrial: true);

class FakeSaverAudioEngine implements SaverAudioEngine {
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
  Object? setUrlError;
  bool disposed = false;
  int playCalls = 0;
  int pauseCalls = 0;
  int stopCalls = 0;
  int seekCalls = 0;
  final List<String> loadedUrls = <String>[];
  final List<Duration?> initialPositions = <Duration?>[];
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

  void emitError(PlayerException error) {
    if (!_error.isClosed) _error.add(error);
  }

  @override
  Future<Duration?> setUrl(String url, {Duration? initialPosition}) async {
    loadedUrls.add(url);
    initialPositions.add(initialPosition);
    final failure = setUrlError;
    if (failure != null) throw failure;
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
    stopCalls++;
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
    disposed = true;
    await _state.close();
    await _position.close();
    await _duration.close();
    await _error.close();
  }
}

class FakeSaverPlaybackGateway implements SaverPlaybackGateway {
  FakeSaverPlaybackGateway({
    this.isLoggedIn = true,
    this.hasVipToken = true,
    Iterable<KugouPlayUrl?> results = const <KugouPlayUrl?>[],
    this.onResolve,
  }) : _results = Queue<KugouPlayUrl?>.of(results);

  @override
  bool isLoggedIn;

  @override
  bool hasVipToken;

  final Queue<KugouPlayUrl?> _results;
  final Future<KugouPlayUrl?> Function(Song song, String quality)? onResolve;
  final List<String> requestedQualities = <String>[];
  int refreshCount = 0;

  @override
  Future<KugouPlayUrl?> resolve(Song song, {required String quality}) async {
    requestedQualities.add(quality);
    final handler = onResolve;
    if (handler != null) return handler(song, quality);
    return _results.isEmpty ? null : _results.removeFirst();
  }

  @override
  Future<bool> refreshSession() async {
    refreshCount++;
    return true;
  }
}

/// 可预测的随机数序列：nextInt 依次按给定值取模返回，便于锁定 shuffle 语义。
class _SequenceRandom implements Random {
  _SequenceRandom(this._values);

  final List<int> _values;
  int _cursor = 0;

  int get callCount => _cursor;

  @override
  int nextInt(int max) {
    final value = _values[_cursor % _values.length] % max;
    _cursor++;
    return value;
  }

  @override
  double nextDouble() => 0.0;

  @override
  bool nextBool() => false;
}

/// 模拟当前曲目完整播到曲尾并进入 completed。
void _completeNaturally(FakeAsync async, FakeSaverAudioEngine engine) {
  engine.emitPosition(engine.loadedDuration ?? const Duration(minutes: 4));
  engine.emitState(false, ProcessingState.completed);
  async.flushMicrotasks();
}

void main() {
  group('SaverPlayerController 音质与试听保护', () {
    test('已登录账号只拿到试听片段时先刷新会话再重试，成功后播放完整音源', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = FakeSaverPlaybackGateway(
          results: [
            _trial('https://cdn.example/trial.flac'),
            _full('https://cdn.example/full.flac', KugouQuality.lossless),
          ],
        );
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playSong(_song('h1'));
        async.flushMicrotasks();

        expect(gateway.refreshCount, 1);
        expect(gateway.requestedQualities, [
          KugouQuality.viperTape,
          KugouQuality.viperTape,
        ]);
        expect(engine.loadedUrls, ['https://cdn.example/full.flac']);
        expect(engine.initialPositions, [null]);
        expect(controller.error, isNull);
        expect(controller.isTrial, isFalse);
        expect(controller.qualityLabel, '无损音质');
        expect(controller.playing, isTrue);
        expect(controller.hasUrl, isTrue);

        controller.dispose();
        async.flushMicrotasks();
        expect(engine.disposed, isTrue);
      });
    });

    test('刷新后仍只有试听片段则明确报错，不把片段当完整歌曲播放', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = FakeSaverPlaybackGateway(
          results: [
            _trial('https://cdn.example/trial1.flac'),
            _trial('https://cdn.example/trial2.flac'),
          ],
        );
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playSong(_song('h1'));
        async.flushMicrotasks();

        expect(gateway.refreshCount, 1);
        expect(engine.loadedUrls, isEmpty);
        expect(controller.error, contains('仅取得试听片段'));
        expect(controller.hasUrl, isFalse);
        expect(controller.playing, isFalse);
        expect(controller.completed, isFalse);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('未登录访客可播放官方试听片段，片段播完按正常结束呈现', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine()
          ..loadedDuration = const Duration(seconds: 30);
        final gateway = FakeSaverPlaybackGateway(
          isLoggedIn: false,
          hasVipToken: false,
          results: [_trial('https://cdn.example/preview.ogg', quality: '128')],
        );
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playSong(_song('h1'));
        async.flushMicrotasks();
        expect(gateway.requestedQualities, [KugouQuality.standard]);
        expect(gateway.refreshCount, 0);
        expect(controller.isTrial, isTrue);
        expect(controller.error, isNull);
        expect(controller.playing, isTrue);
        expect(controller.qualityLabel, '标准音质');
        expect(controller.duration, const Duration(seconds: 30));

        engine.emitPosition(const Duration(seconds: 30));
        engine.emitState(false, ProcessingState.completed);
        async.flushMicrotasks();

        expect(controller.completed, isTrue);
        expect(controller.error, isNull);
        expect(controller.playing, isFalse);
        expect(engine.loadedUrls, hasLength(1));

        controller.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group('SaverPlayerController 异常结束与平台错误恢复', () {
    test('在线歌曲不足曲长 80% 就结束时刷新地址，从断点续播并可正常播完', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = FakeSaverPlaybackGateway(
          results: [
            _full('https://cdn.example/one.flac', KugouQuality.lossless),
            _full('https://cdn.example/two.flac', KugouQuality.lossless),
          ],
        );
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playSong(_song('h1'));
        async.flushMicrotasks();
        expect(engine.loadedUrls, ['https://cdn.example/one.flac']);

        engine.emitPosition(const Duration(seconds: 60));
        async.flushMicrotasks();
        engine.emitState(false, ProcessingState.completed);
        async.flushMicrotasks();

        expect(gateway.refreshCount, 1);
        expect(gateway.requestedQualities, [
          KugouQuality.viperTape,
          KugouQuality.lossless,
        ]);
        expect(engine.loadedUrls, [
          'https://cdn.example/one.flac',
          'https://cdn.example/two.flac',
        ]);
        expect(engine.initialPositions, [null, const Duration(seconds: 60)]);
        expect(controller.recovering, isFalse);
        expect(controller.completed, isFalse);
        expect(controller.error, isNull);
        expect(controller.playing, isTrue);
        expect(controller.position, const Duration(seconds: 60));

        // 恢复后完整播到曲尾，才算真正播放结束。
        engine.emitPosition(const Duration(minutes: 4));
        async.flushMicrotasks();
        engine.emitState(false, ProcessingState.completed);
        async.flushMicrotasks();

        expect(controller.completed, isTrue);
        expect(controller.error, isNull);
        expect(controller.playing, isFalse);
        expect(engine.loadedUrls, hasLength(2));

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('提前中断持续发生时按次数上限停止并暴露错误，不无限重试', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = FakeSaverPlaybackGateway(
          results: [
            _full('https://cdn.example/0.flac', KugouQuality.lossless),
            _full('https://cdn.example/1.flac', KugouQuality.lossless),
            _full('https://cdn.example/2.flac', KugouQuality.lossless),
          ],
        );
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
          tuning: const SaverPlaybackTuning(maxAbnormalRetries: 2),
        );

        void playUntilEarlyEnd() {
          engine.emitPosition(const Duration(seconds: 60));
          engine.emitState(false, ProcessingState.completed);
          async.flushMicrotasks();
        }

        controller.playSong(_song('h1'));
        async.flushMicrotasks();
        playUntilEarlyEnd();
        expect(controller.error, isNull);
        expect(engine.loadedUrls, hasLength(2));
        playUntilEarlyEnd();
        expect(controller.error, isNull);
        expect(engine.loadedUrls, hasLength(3));
        playUntilEarlyEnd();

        expect(engine.loadedUrls, hasLength(3));
        expect(gateway.refreshCount, 2);
        expect(controller.error, contains('提前中断'));
        expect(controller.completed, isFalse);
        expect(controller.playing, isFalse);
        expect(controller.hasUrl, isFalse);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('平台播放错误时忽略良性中断信号，真实错误刷新地址并从断点恢复', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = FakeSaverPlaybackGateway(
          results: [
            _full('https://cdn.example/one.flac', KugouQuality.lossless),
            _full('https://cdn.example/two.flac', KugouQuality.lossless),
          ],
        );
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playSong(_song('h1'));
        async.flushMicrotasks();
        engine.emitPosition(const Duration(seconds: 75));
        async.flushMicrotasks();

        engine.emitError(PlayerException(10000000, 'interrupted by reload', null));
        async.flushMicrotasks();
        expect(gateway.refreshCount, 0);
        expect(engine.loadedUrls, hasLength(1));
        expect(controller.error, isNull);

        engine.emitError(
          PlayerException(2000, 'network error', null, httpStatusCode: 503),
        );
        async.flushMicrotasks();

        expect(gateway.refreshCount, 1);
        expect(engine.loadedUrls, [
          'https://cdn.example/one.flac',
          'https://cdn.example/two.flac',
        ]);
        expect(engine.initialPositions, [null, const Duration(seconds: 75)]);
        expect(controller.error, isNull);
        expect(controller.playing, isTrue);
        expect(controller.recovering, isFalse);
        expect(controller.position, const Duration(seconds: 75));

        controller.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group('SaverPlayerController CDN 限速看门狗', () {
    const fastTuning = SaverPlaybackTuning(
      watchdogInterval: Duration(milliseconds: 10),
      slowWindowsBeforeRecovery: 2,
      defaultGraceTicks: 1,
      highQualityGraceTicks: 1,
    );

    test('播放速率过低且缓冲不足时自动刷新 URL，从当前真实位置续播', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = FakeSaverPlaybackGateway(
          results: [
            _full('https://cdn.example/one.flac', KugouQuality.lossless),
            _full('https://cdn.example/two.flac', KugouQuality.lossless),
          ],
        );
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
          tuning: fastTuning,
        );

        controller.playSong(_song('h1'));
        async.flushMicrotasks();
        expect(engine.loadedUrls, hasLength(1));
        expect(gateway.requestedQualities, [KugouQuality.viperTape]);

        // 平台位置推进到 50 秒后停滞，已缓冲只领先 2 秒。
        engine.position = const Duration(seconds: 50);
        engine.bufferedPosition = const Duration(seconds: 52);
        async.elapse(const Duration(milliseconds: 10)); // 宽限窗口
        async.elapse(const Duration(milliseconds: 10)); // 第 1 个低速窗口
        async.flushMicrotasks();
        expect(engine.loadedUrls, hasLength(1));
        expect(controller.error, isNull);

        async.elapse(const Duration(milliseconds: 10)); // 第 2 个低速窗口，触发恢复
        async.flushMicrotasks();

        expect(gateway.refreshCount, 0, reason: '凭证仍有效时卡顿恢复不需要刷新会话');
        expect(gateway.requestedQualities, [
          KugouQuality.viperTape,
          KugouQuality.lossless,
        ]);
        expect(engine.loadedUrls, [
          'https://cdn.example/one.flac',
          'https://cdn.example/two.flac',
        ]);
        expect(engine.initialPositions, [null, const Duration(seconds: 50)]);
        expect(controller.error, isNull);
        expect(controller.recovering, isFalse);
        expect(controller.playing, isTrue);
        expect(controller.position, const Duration(seconds: 50));

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('速率暂时偏低但缓冲余量充足时继续消耗缓冲，不重建解码器', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = FakeSaverPlaybackGateway(
          results: [
            _full('https://cdn.example/one.flac', KugouQuality.lossless),
            _full('https://cdn.example/unused.flac', KugouQuality.lossless),
          ],
        );
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
          tuning: fastTuning,
        );

        controller.playSong(_song('h1'));
        async.flushMicrotasks();
        engine.position = const Duration(seconds: 50);
        engine.bufferedPosition = const Duration(seconds: 70);
        async.elapse(const Duration(milliseconds: 10)); // 宽限窗口
        for (var i = 0; i < 6; i++) {
          async.elapse(const Duration(milliseconds: 10));
          async.flushMicrotasks();
        }

        expect(engine.loadedUrls, ['https://cdn.example/one.flac']);
        expect(gateway.requestedQualities, [KugouQuality.viperTape]);
        expect(controller.error, isNull);
        expect(controller.playing, isTrue);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('同一音质多次刷新仍卡顿时自动降一档音质并继续从断点播放', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = FakeSaverPlaybackGateway(
          results: [
            _full('https://cdn.example/sq1.flac', KugouQuality.lossless),
            _full('https://cdn.example/sq2.flac', KugouQuality.lossless),
            _full('https://cdn.example/hq.ogg', KugouQuality.high),
          ],
        );
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
          tuning: const SaverPlaybackTuning(
            watchdogInterval: Duration(milliseconds: 10),
            slowWindowsBeforeRecovery: 1,
            defaultGraceTicks: 1,
            highQualityGraceTicks: 1,
            maxStallRetries: 1,
          ),
        );

        controller.playSong(_song('h1'));
        async.flushMicrotasks();
        engine.position = const Duration(seconds: 50);
        engine.bufferedPosition = const Duration(seconds: 51);

        // 第 1 次卡顿：仍以无损刷新 URL，从 50 秒续播。
        async.elapse(const Duration(milliseconds: 10)); // 宽限
        async.elapse(const Duration(milliseconds: 10)); // 触发
        async.flushMicrotasks();
        expect(engine.loadedUrls, hasLength(2));
        expect(controller.qualityLabel, '无损音质');
        expect(gateway.refreshCount, 0);

        // 同一音质再次卡顿：刷新次数已用尽，降为高品音质(320)。
        async.elapse(const Duration(milliseconds: 10)); // 宽限
        async.elapse(const Duration(milliseconds: 10)); // 触发并降级
        async.flushMicrotasks();

        expect(gateway.refreshCount, 1);
        expect(gateway.requestedQualities, [
          KugouQuality.viperTape,
          KugouQuality.lossless,
          KugouQuality.high,
        ]);
        expect(engine.loadedUrls, [
          'https://cdn.example/sq1.flac',
          'https://cdn.example/sq2.flac',
          'https://cdn.example/hq.ogg',
        ]);
        expect(engine.initialPositions.last, const Duration(seconds: 50));
        expect(controller.qualityLabel, '高品音质');
        expect(controller.error, isNull);
        expect(controller.playing, isTrue);
        expect(controller.position, const Duration(seconds: 50));

        controller.dispose();
        async.flushMicrotasks();
      });
    });
  });

  test('快速切歌时旧歌曲迟到的解析结果不会覆盖新歌', () {
    fakeAsync((async) {
      final slowFirst = Completer<KugouPlayUrl?>();
      final engine = FakeSaverAudioEngine();
      final gateway = FakeSaverPlaybackGateway(
        onResolve: (song, quality) {
          if (song.id == 'a') return slowFirst.future;
          return Future<KugouPlayUrl?>.value(
            _full('https://cdn.example/b.flac', KugouQuality.lossless),
          );
        },
      );
      final controller = SaverPlayerController(
        engine: engine,
        gateway: gateway,
      );

      controller.playSong(_song('a'));
      async.flushMicrotasks();
      controller.playSong(_song('b'));
      async.flushMicrotasks();

      expect(controller.currentSong?.id, 'b');
      expect(controller.qualityLabel, '无损音质');
      expect(engine.loadedUrls, ['https://cdn.example/b.flac']);
      expect(controller.playing, isTrue);

      slowFirst.complete(
        _full('https://cdn.example/a.flac', KugouQuality.lossless),
      );
      async.flushMicrotasks();

      expect(controller.currentSong?.id, 'b');
      expect(engine.loadedUrls, ['https://cdn.example/b.flac']);
      expect(controller.error, isNull);
      expect(controller.playing, isTrue);

      controller.dispose();
      async.flushMicrotasks();
    });
  });

  group('SaverPlayerController 播放队列', () {
    FakeSaverPlaybackGateway dynamicGateway() => FakeSaverPlaybackGateway(
      onResolve: (song, quality) async =>
          _full('https://cdn.example/${song.id}.flac', KugouQuality.lossless),
    );

    test('从列表点歌建立队列，上一首/下一首/列表点选均正确切换并保留队列', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );
        final songs = [_song('a'), _song('b'), _song('c')];

        controller.playFromQueue(songs, 0);
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.queue.map((s) => s.id), ['a', 'b', 'c']);
        expect(controller.currentIndex, 0);
        expect(controller.hasPrevious, isFalse);
        expect(controller.hasNext, isTrue);
        expect(engine.loadedUrls, ['https://cdn.example/a.flac']);

        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expect(controller.hasPrevious, isTrue);
        expect(controller.hasNext, isTrue);
        expect(engine.loadedUrls.last, 'https://cdn.example/b.flac');
        expect(controller.playing, isTrue);

        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'c');
        expect(controller.currentIndex, 2);
        expect(controller.hasNext, isFalse);
        expect(engine.loadedUrls.last, 'https://cdn.example/c.flac');

        // 已到末首：再点下一首不重新请求。
        controller.next();
        async.flushMicrotasks();
        expect(engine.loadedUrls, hasLength(3));
        expect(controller.currentSong?.id, 'c');

        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expect(engine.loadedUrls.last, 'https://cdn.example/b.flac');

        // 列表点选直接跳转。
        controller.playAt(2);
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'c');
        expect(controller.currentIndex, 2);
        expect(controller.queue, hasLength(3));
        expect(engine.loadedUrls.last, 'https://cdn.example/c.flac');
        expect(controller.error, isNull);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('一首自然播完自动播放队列下一首，最后一首播完才标记播放结束', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playFromQueue([_song('a'), _song('b')], 0);
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');

        engine.emitPosition(const Duration(minutes: 4));
        engine.emitState(false, ProcessingState.completed);
        async.flushMicrotasks();

        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expect(controller.completed, isFalse);
        expect(controller.playing, isTrue);
        expect(engine.loadedUrls, [
          'https://cdn.example/a.flac',
          'https://cdn.example/b.flac',
        ]);

        engine.emitPosition(const Duration(minutes: 4));
        engine.emitState(false, ProcessingState.completed);
        async.flushMicrotasks();

        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expect(controller.completed, isTrue);
        expect(controller.playing, isFalse);
        expect(controller.error, isNull);
        expect(engine.loadedUrls, hasLength(2));

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('重试当前歌曲保留原播放队列与位置，停止时清空队列', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playFromQueue(
          [_song('a'), _song('b'), _song('c')],
          1,
        );
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.queue, hasLength(3));

        controller.retry();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expect(controller.queue.map((s) => s.id), ['a', 'b', 'c']);
        expect(controller.hasNext, isTrue);
        expect(controller.hasPrevious, isTrue);
        expect(engine.loadedUrls, [
          'https://cdn.example/b.flac',
          'https://cdn.example/b.flac',
        ]);

        controller.stop();
        async.flushMicrotasks();
        expect(controller.currentSong, isNull);
        expect(controller.queue, isEmpty);
        expect(controller.currentIndex, -1);
        expect(controller.hasNext, isFalse);
        expect(controller.hasPrevious, isFalse);

        controller.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group('SaverPlayerController 播放列表编辑', () {
    FakeSaverPlaybackGateway dynamicGateway() => FakeSaverPlaybackGateway(
      onResolve: (song, quality) async =>
          _full('https://cdn.example/${song.id}.flac', KugouQuality.lossless),
    );

    test('删除非当前项只修正 currentIndex，不打断播放也不重新解析', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playFromQueue(
          [_song('a'), _song('b'), _song('c'), _song('d')],
          1,
        );
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(engine.loadedUrls, ['https://cdn.example/b.flac']);
        final playCallsBefore = engine.playCalls;
        final stopCallsBefore = engine.stopCalls;
        final seekCallsBefore = engine.seekCalls;
        final resolveCountBefore = gateway.requestedQualities.length;
        var notifications = 0;
        controller.addListener(() => notifications++);

        // 删除当前之后的 d。
        controller.removeAt(3);
        async.flushMicrotasks();
        expect(controller.queue.map((s) => s.id), ['a', 'b', 'c']);
        expect(controller.currentIndex, 1);
        expect(controller.currentSong?.id, 'b');
        expect(controller.playing, isTrue);
        expect(notifications, 1);

        // 删除当前之前的 a，当前下标前移。
        controller.removeAt(0);
        async.flushMicrotasks();
        expect(controller.queue.map((s) => s.id), ['b', 'c']);
        expect(controller.currentIndex, 0);
        expect(controller.currentSong?.id, 'b');
        expect(controller.queue[controller.currentIndex].id, 'b');
        expect(controller.hasPrevious, isFalse);
        expect(controller.hasNext, isTrue);
        expect(notifications, 2);

        // 播放链路完全没有被触碰。
        expect(engine.loadedUrls, ['https://cdn.example/b.flac']);
        expect(engine.playCalls, playCallsBefore);
        expect(engine.stopCalls, stopCallsBefore);
        expect(engine.seekCalls, seekCallsBefore);
        expect(gateway.requestedQualities, hasLength(resolveCountBefore));
        expect(controller.resolving, isFalse);
        expect(controller.recovering, isFalse);
        expect(controller.error, isNull);

        // 对外队列仍是不可变视图。
        expect(() => controller.queue.add(_song('x')), throwsUnsupportedError);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('删除当前项后选中同索引的下一首并自动播放', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playFromQueue([_song('a'), _song('b'), _song('c')], 1);
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(engine.loadedUrls, ['https://cdn.example/b.flac']);

        controller.removeAt(1);
        async.flushMicrotasks();

        expect(controller.queue.map((s) => s.id), ['a', 'c']);
        expect(controller.currentIndex, 1);
        expect(controller.currentSong?.id, 'c');
        expect(controller.queue[controller.currentIndex].id, 'c');
        expect(controller.playing, isTrue);
        expect(controller.completed, isFalse);
        expect(controller.error, isNull);
        expect(engine.loadedUrls, [
          'https://cdn.example/b.flac',
          'https://cdn.example/c.flac',
        ]);
        expect(gateway.requestedQualities, hasLength(2));

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('删除末尾的当前项回退到前一首；暂停中删除也会自动播放替换曲目', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playFromQueue([_song('a'), _song('b'), _song('c')], 2);
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'c');
        expect(controller.playing, isTrue);

        controller.togglePlayback();
        async.flushMicrotasks();
        expect(controller.playing, isFalse);
        expect(engine.pauseCalls, 1);

        controller.removeAt(2);
        async.flushMicrotasks();

        expect(controller.queue.map((s) => s.id), ['a', 'b']);
        expect(controller.currentIndex, 1);
        expect(controller.currentSong?.id, 'b');
        expect(controller.queue[controller.currentIndex].id, 'b');
        expect(controller.playing, isTrue, reason: '删除当前项会加载并自动播放替换曲目');
        expect(controller.completed, isFalse);
        expect(controller.error, isNull);
        expect(engine.loadedUrls, [
          'https://cdn.example/c.flac',
          'https://cdn.example/b.flac',
        ]);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('删除唯一的当前项会停止并清空队列，保留播放模式', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.setPlayMode(SaverPlayMode.repeatOne);
        controller.playFromQueue([_song('a')], 0);
        async.flushMicrotasks();
        expect(controller.playMode, SaverPlayMode.repeatOne);
        expect(engine.loadedUrls, ['https://cdn.example/a.flac']);

        controller.removeAt(0);
        async.flushMicrotasks();

        expect(controller.queue, isEmpty);
        expect(controller.currentSong, isNull);
        expect(controller.currentIndex, -1);
        expect(controller.hasNext, isFalse);
        expect(controller.hasPrevious, isFalse);
        expect(controller.playing, isFalse);
        expect(controller.completed, isFalse);
        expect(controller.hasUrl, isFalse);
        expect(controller.error, isNull);
        expect(controller.playMode, SaverPlayMode.repeatOne);
        expect(engine.loadedUrls, hasLength(1));

        // 空队列下的切歌/删除/重排都安全 no-op。
        controller.next();
        controller.previous();
        controller.playAt(0);
        controller.removeAt(0);
        controller.move(0, 1);
        async.flushMicrotasks();
        expect(controller.queue, isEmpty);
        expect(controller.currentSong, isNull);
        expect(controller.currentIndex, -1);
        expect(engine.loadedUrls, hasLength(1));
        expect(controller.error, isNull);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('removeSong 按歌曲 id 删除：非当前项不打断，当前项切到相邻曲目', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playFromQueue([_song('a'), _song('b'), _song('c')], 1);
        async.flushMicrotasks();
        final playCallsBefore = engine.playCalls;

        controller.removeSong('a');
        async.flushMicrotasks();
        expect(controller.queue.map((s) => s.id), ['b', 'c']);
        expect(controller.currentIndex, 0);
        expect(controller.currentSong?.id, 'b');
        expect(controller.playing, isTrue);
        expect(engine.playCalls, playCallsBefore);
        expect(engine.loadedUrls, ['https://cdn.example/b.flac']);

        controller.removeSong('missing');
        async.flushMicrotasks();
        expect(controller.queue.map((s) => s.id), ['b', 'c']);
        expect(engine.loadedUrls, hasLength(1));

        controller.removeSong('b');
        async.flushMicrotasks();
        expect(controller.queue.map((s) => s.id), ['c']);
        expect(controller.currentIndex, 0);
        expect(controller.currentSong?.id, 'c');
        expect(controller.playing, isTrue);
        expect(controller.error, isNull);
        expect(engine.loadedUrls, [
          'https://cdn.example/b.flac',
          'https://cdn.example/c.flac',
        ]);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('move 重排队列时 currentIndex 跟随当前歌曲，且不重新加载或打断播放', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playFromQueue(
          [_song('a'), _song('b'), _song('c'), _song('d')],
          1,
        );
        async.flushMicrotasks();
        final loadedBefore = List<String>.of(engine.loadedUrls);
        final playCallsBefore = engine.playCalls;
        final stopCallsBefore = engine.stopCalls;
        final seekCallsBefore = engine.seekCalls;
        final resolveBefore = gateway.requestedQualities.length;
        var notifications = 0;
        controller.addListener(() => notifications++);

        List<String> ids() => controller.queue.map((s) => s.id).toList();
        void expectCurrentB() {
          expect(controller.currentSong?.id, 'b');
          expect(controller.queue[controller.currentIndex].id, 'b');
          expect(controller.playing, isTrue);
          expect(controller.error, isNull);
        }

        // 当前歌曲自己向后移动：b 1 → 3。
        controller.move(1, 3);
        async.flushMicrotasks();
        expect(ids(), ['a', 'c', 'd', 'b']);
        expect(controller.currentIndex, 3);
        expectCurrentB();
        expect(notifications, 1);

        // 当前歌曲之前的项移到当前歌曲之后：a 0 → 3。
        controller.move(0, 3);
        async.flushMicrotasks();
        expect(ids(), ['c', 'd', 'b', 'a']);
        expect(controller.currentIndex, 2);
        expectCurrentB();
        expect(notifications, 2);

        // 当前歌曲之后的项移到队首：a 3 → 0。
        controller.move(3, 0);
        async.flushMicrotasks();
        expect(ids(), ['a', 'c', 'd', 'b']);
        expect(controller.currentIndex, 3);
        expectCurrentB();
        expect(notifications, 3);

        // 两个非当前项换位：c 1 → 2。
        controller.move(1, 2);
        async.flushMicrotasks();
        expect(ids(), ['a', 'd', 'c', 'b']);
        expect(controller.currentIndex, 3);
        expectCurrentB();
        expect(notifications, 4);

        // 播放链路完全没有被触碰。
        expect(engine.loadedUrls, loadedBefore);
        expect(engine.playCalls, playCallsBefore);
        expect(engine.stopCalls, stopCallsBefore);
        expect(engine.seekCalls, seekCallsBefore);
        expect(gateway.requestedQualities, hasLength(resolveBefore));
        expect(controller.resolving, isFalse);
        expect(controller.recovering, isFalse);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('越界或无效的队列操作安全 no-op，不加载也不通知', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.playFromQueue([_song('a'), _song('b'), _song('c')], 1);
        async.flushMicrotasks();
        var notifications = 0;
        controller.addListener(() => notifications++);
        final loadedBefore = List<String>.of(engine.loadedUrls);
        final playCallsBefore = engine.playCalls;
        final stopCallsBefore = engine.stopCalls;

        controller.move(-1, 0);
        controller.move(0, 3);
        controller.move(3, 0);
        controller.move(0, -1);
        controller.move(1, 1);
        controller.moveQueueItem(-1, 5);
        controller.removeAt(-1);
        controller.removeAt(3);
        controller.removeSong('missing');
        controller.playAt(-1);
        controller.playAt(3);
        async.flushMicrotasks();

        expect(controller.queue.map((s) => s.id), ['a', 'b', 'c']);
        expect(controller.currentIndex, 1);
        expect(controller.currentSong?.id, 'b');
        expect(controller.playing, isTrue);
        expect(notifications, 0);
        expect(engine.loadedUrls, loadedBefore);
        expect(engine.playCalls, playCallsBefore);
        expect(engine.stopCalls, stopCallsBefore);
        expect(controller.error, isNull);

        // 别名与 move 等价。
        controller.moveQueueItem(0, 2);
        async.flushMicrotasks();
        expect(controller.queue.map((s) => s.id), ['b', 'c', 'a']);
        expect(controller.currentIndex, 0);
        expect(controller.currentSong?.id, 'b');
        expect(notifications, 1);
        expect(engine.loadedUrls, loadedBefore);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('clearQueue 等价 stop 并保留播放模式，之后可重新 playFromQueue', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.setPlayMode(SaverPlayMode.repeatAll);
        controller.playFromQueue([_song('a'), _song('b')], 0);
        async.flushMicrotasks();
        expect(engine.loadedUrls, ['https://cdn.example/a.flac']);

        controller.clearQueue();
        async.flushMicrotasks();
        expect(controller.queue, isEmpty);
        expect(controller.currentSong, isNull);
        expect(controller.currentIndex, -1);
        expect(controller.playing, isFalse);
        expect(controller.hasUrl, isFalse);
        expect(controller.hasNext, isFalse);
        expect(controller.hasPrevious, isFalse);
        expect(controller.playMode, SaverPlayMode.repeatAll);

        controller.playFromQueue([_song('b'), _song('c')], 1);
        async.flushMicrotasks();
        expect(controller.queue.map((s) => s.id), ['b', 'c']);
        expect(controller.currentIndex, 1);
        expect(controller.currentSong?.id, 'c');
        expect(controller.playing, isTrue);
        expect(controller.error, isNull);
        expect(controller.playMode, SaverPlayMode.repeatAll);
        expect(engine.loadedUrls, [
          'https://cdn.example/a.flac',
          'https://cdn.example/c.flac',
        ]);

        controller.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group('SaverPlayerController 播放模式', () {
    FakeSaverPlaybackGateway dynamicGateway() => FakeSaverPlaybackGateway(
      onResolve: (song, quality) async =>
          _full('https://cdn.example/${song.id}.flac', KugouQuality.lossless),
    );

    test('setPlayMode/cyclePlayMode 切换模式并通知监听者，切模式不重新加载', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        expect(controller.playMode, SaverPlayMode.order);
        expect(SaverPlayMode.order.label, '顺序播放');
        expect(SaverPlayMode.repeatAll.label, '列表循环');
        expect(SaverPlayMode.repeatOne.label, '单曲循环');
        expect(SaverPlayMode.shuffle.label, '随机播放');

        controller.playFromQueue([_song('a'), _song('b'), _song('c')], 1);
        async.flushMicrotasks();
        final loadedBefore = List<String>.of(engine.loadedUrls);
        final playCallsBefore = engine.playCalls;
        var notifications = 0;
        controller.addListener(() => notifications++);

        controller.setPlayMode(SaverPlayMode.repeatAll);
        async.flushMicrotasks();
        expect(controller.playMode, SaverPlayMode.repeatAll);
        expect(notifications, 1);

        // 设置相同模式不产生额外通知。
        controller.setPlayMode(SaverPlayMode.repeatAll);
        async.flushMicrotasks();
        expect(notifications, 1);

        controller.cyclePlayMode();
        async.flushMicrotasks();
        expect(controller.playMode, SaverPlayMode.repeatOne);
        expect(notifications, 2);

        controller.cyclePlayMode();
        async.flushMicrotasks();
        expect(controller.playMode, SaverPlayMode.shuffle);
        expect(notifications, 3);

        controller.cyclePlayMode();
        async.flushMicrotasks();
        expect(controller.playMode, SaverPlayMode.order);
        expect(notifications, 4);

        controller.cyclePlayMode();
        async.flushMicrotasks();
        expect(controller.playMode, SaverPlayMode.repeatAll);
        expect(notifications, 5);

        // 切模式与循环切换都不打断当前歌曲。
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expect(controller.queue.map((s) => s.id), ['a', 'b', 'c']);
        expect(controller.playing, isTrue);
        expect(controller.error, isNull);
        expect(engine.loadedUrls, loadedBefore);
        expect(engine.playCalls, playCallsBefore);
        expect(engine.stopCalls, 1, reason: '只有最初 playFromQueue 停止过旧音源');

        // 重新从列表点歌保留当前模式。
        controller.setPlayMode(SaverPlayMode.repeatOne);
        async.flushMicrotasks();
        controller.playFromQueue([_song('x'), _song('y')], 0);
        async.flushMicrotasks();
        expect(controller.playMode, SaverPlayMode.repeatOne);
        expect(controller.queue.map((s) => s.id), ['x', 'y']);
        expect(controller.currentIndex, 0);
        expect(controller.currentSong?.id, 'x');
        expect(controller.playing, isTrue);

        // playSong 的单曲队列行为不变，同样保留模式。
        controller.playSong(_song('z'));
        async.flushMicrotasks();
        expect(controller.playMode, SaverPlayMode.repeatOne);
        expect(controller.queue.map((s) => s.id), ['z']);
        expect(controller.currentIndex, 0);
        expect(controller.currentSong?.id, 'z');
        expect(controller.playing, isTrue);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('playFromQueue 保留模式、按 id 去重并校正越界起始下标', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.setPlayMode(SaverPlayMode.repeatAll);
        controller.playFromQueue(
          [_song('a'), _song('a'), _song('b'), _song('c')],
          99,
        );
        async.flushMicrotasks();
        expect(controller.playMode, SaverPlayMode.repeatAll);
        expect(controller.queue.map((s) => s.id), ['a', 'b', 'c']);
        expect(controller.currentIndex, 2);
        expect(controller.currentSong?.id, 'c');
        expect(controller.playing, isTrue);
        expect(engine.loadedUrls, ['https://cdn.example/c.flac']);
        expect(controller.hasNext, isTrue);
        expect(controller.hasPrevious, isTrue);

        // 负数下标归零；新队列仍保留当前模式并清空旧队列。
        controller.playFromQueue([_song('x'), _song('y')], -5);
        async.flushMicrotasks();
        expect(controller.playMode, SaverPlayMode.repeatAll);
        expect(controller.queue.map((s) => s.id), ['x', 'y']);
        expect(controller.currentIndex, 0);
        expect(controller.currentSong?.id, 'x');
        expect(controller.playing, isTrue);
        expect(controller.error, isNull);
        expect(engine.loadedUrls, [
          'https://cdn.example/c.flac',
          'https://cdn.example/x.flac',
        ]);

        // 空 id 会被忽略；仅含空 id 的列表不会清空现有队列或触发重新加载。
        controller.playFromQueue([_song(''), _song('x')], 0);
        async.flushMicrotasks();
        expect(controller.queue.map((s) => s.id), ['x']);
        expect(controller.currentIndex, 0);
        expect(controller.currentSong?.id, 'x');
        expect(controller.playMode, SaverPlayMode.repeatAll);
        expect(engine.loadedUrls, hasLength(3));

        final loadedAfter = List<String>.of(engine.loadedUrls);
        controller.playFromQueue([_song('')], 0);
        async.flushMicrotasks();
        expect(controller.queue.map((s) => s.id), ['x']);
        expect(controller.currentSong?.id, 'x');
        expect(controller.currentIndex, 0);
        expect(engine.loadedUrls, loadedAfter);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('hasNext/hasPrevious 按播放模式与队列位置决定', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        // 三首队列：队首。
        controller.playFromQueue(
          [_song('a'), _song('b'), _song('c')],
          0,
        );
        async.flushMicrotasks();
        expect(controller.hasNext, isTrue);
        expect(controller.hasPrevious, isFalse, reason: 'order 队首不可回退');

        controller.setPlayMode(SaverPlayMode.repeatAll);
        expect(controller.hasNext, isTrue);
        expect(controller.hasPrevious, isTrue, reason: 'repeatAll 可环绕到队尾');

        controller.setPlayMode(SaverPlayMode.repeatOne);
        expect(controller.hasNext, isTrue);
        expect(controller.hasPrevious, isFalse, reason: 'repeatOne 手动上一首不环绕');

        controller.setPlayMode(SaverPlayMode.shuffle);
        expect(controller.hasNext, isTrue);
        expect(controller.hasPrevious, isTrue, reason: 'shuffle 多首时双向可用');

        // 三首队列：队尾。
        controller.playAt(2);
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'c');
        expect(controller.hasNext, isTrue, reason: 'shuffle 队尾仍可随机下一首');
        expect(controller.hasPrevious, isTrue);

        controller.setPlayMode(SaverPlayMode.repeatOne);
        expect(controller.hasNext, isFalse, reason: 'repeatOne 手动下一首不环绕');
        expect(controller.hasPrevious, isTrue);

        controller.setPlayMode(SaverPlayMode.order);
        expect(controller.hasNext, isFalse);
        expect(controller.hasPrevious, isTrue);

        controller.setPlayMode(SaverPlayMode.repeatAll);
        expect(controller.hasNext, isTrue, reason: 'repeatAll 可环绕到队首');
        expect(controller.hasPrevious, isTrue);

        // 单曲队列：手动 next/previous 在所有模式下都不可用。
        controller.setPlayMode(SaverPlayMode.order);
        controller.playSong(_song('solo'));
        async.flushMicrotasks();
        for (final mode in SaverPlayMode.values) {
          controller.setPlayMode(mode);
          expect(controller.hasNext, isFalse, reason: '$mode 单曲无下一首');
          expect(controller.hasPrevious, isFalse, reason: '$mode 单曲无上一首');
        }

        // 空队列：任何模式下都不可用。
        controller.stop();
        async.flushMicrotasks();
        for (final mode in SaverPlayMode.values) {
          controller.setPlayMode(mode);
          expect(controller.hasNext, isFalse);
          expect(controller.hasPrevious, isFalse);
        }

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('repeatAll 自然播完末尾回到队首继续播放', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.setPlayMode(SaverPlayMode.repeatAll);
        controller.playFromQueue([_song('a'), _song('b')], 0);
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');

        _completeNaturally(async, engine);
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expect(controller.completed, isFalse);
        expect(controller.playing, isTrue);
        expect(engine.loadedUrls, [
          'https://cdn.example/a.flac',
          'https://cdn.example/b.flac',
        ]);

        // 末尾自然播完回绕到第一首。
        _completeNaturally(async, engine);
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(controller.completed, isFalse);
        expect(controller.playing, isTrue);
        expect(controller.error, isNull);
        expect(engine.loadedUrls, [
          'https://cdn.example/a.flac',
          'https://cdn.example/b.flac',
          'https://cdn.example/a.flac',
        ]);
        expect(gateway.requestedQualities, hasLength(3));

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('repeatAll 单曲队列自然播完复用已解析音源从 0 重播', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.setPlayMode(SaverPlayMode.repeatAll);
        controller.playFromQueue([_song('a')], 0);
        async.flushMicrotasks();
        expect(controller.hasNext, isFalse);
        expect(controller.hasPrevious, isFalse);

        _completeNaturally(async, engine);

        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(controller.completed, isFalse);
        expect(controller.playing, isTrue);
        expect(controller.position, Duration.zero);
        expect(controller.error, isNull);
        expect(engine.seekCalls, 1);
        expect(engine.seekPositions, [Duration.zero]);
        expect(engine.loadedUrls, ['https://cdn.example/a.flac']);
        expect(gateway.requestedQualities, hasLength(1));
        expect(engine.playCalls, 2);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('repeatAll 手动 next/previous 在队首队尾环绕', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.setPlayMode(SaverPlayMode.repeatAll);
        controller.playFromQueue(
          [_song('a'), _song('b'), _song('c')],
          0,
        );
        async.flushMicrotasks();
        expect(controller.currentIndex, 0);

        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'c');
        expect(controller.currentIndex, 2);
        expect(controller.playing, isTrue);
        expect(controller.error, isNull);

        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);

        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);

        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'c');
        expect(controller.currentIndex, 2);

        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(controller.playing, isTrue);
        expect(controller.error, isNull);
        expect(engine.loadedUrls, [
          'https://cdn.example/a.flac',
          'https://cdn.example/c.flac',
          'https://cdn.example/a.flac',
          'https://cdn.example/b.flac',
          'https://cdn.example/c.flac',
          'https://cdn.example/a.flac',
        ]);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('repeatOne 自然播完从 0 重播当前且不重新解析，手动切歌仍按相邻曲目', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.setPlayMode(SaverPlayMode.repeatOne);
        controller.playFromQueue([_song('a'), _song('b')], 0);
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(engine.loadedUrls, ['https://cdn.example/a.flac']);
        expect(engine.playCalls, 1);

        _completeNaturally(async, engine);

        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(controller.completed, isFalse);
        expect(controller.playing, isTrue);
        expect(controller.recovering, isFalse);
        expect(controller.error, isNull);
        expect(controller.position, Duration.zero);
        expect(controller.qualityLabel, '无损音质');
        expect(engine.loadedUrls, ['https://cdn.example/a.flac']);
        expect(engine.initialPositions, [null]);
        expect(gateway.requestedQualities, hasLength(1));
        expect(gateway.refreshCount, 0);
        expect(engine.seekCalls, 1);
        expect(engine.seekPositions, [Duration.zero]);
        expect(engine.playCalls, 2);

        // 第二次自然播完仍然从 0 重播，曲尾旧位置不会被当成提前结束。
        _completeNaturally(async, engine);
        expect(engine.loadedUrls, ['https://cdn.example/a.flac']);
        expect(gateway.requestedQualities, hasLength(1));
        expect(engine.seekCalls, 2);
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(controller.playing, isTrue);
        expect(controller.completed, isFalse);
        expect(controller.error, isNull);
        expect(controller.position, Duration.zero);
        expect(engine.playCalls, 3);

        // 手动下一首：切到相邻的 b，不环绕。
        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expect(controller.hasNext, isFalse, reason: 'repeatOne 手动 next 不环绕');
        expect(controller.hasPrevious, isTrue);
        expect(controller.playing, isTrue);
        expect(engine.loadedUrls, [
          'https://cdn.example/a.flac',
          'https://cdn.example/b.flac',
        ]);

        // 队尾再点下一首：不操作。
        final loadedCount = engine.loadedUrls.length;
        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expect(engine.loadedUrls, hasLength(loadedCount));

        // 手动上一首回到 a；队首再点上一首：不操作。
        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(engine.loadedUrls, hasLength(loadedCount + 1));

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('repeatOne 下提前结束仍按异常续播恢复，恢复后完整播完才从 0 重播，重播后提前结束从新断点恢复', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = FakeSaverPlaybackGateway(
          results: [
            _full('https://cdn.example/a-1.flac', KugouQuality.lossless),
            _full('https://cdn.example/a-2.flac', KugouQuality.lossless),
            _full('https://cdn.example/a-3.flac', KugouQuality.lossless),
          ],
        );
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );
        controller.setPlayMode(SaverPlayMode.repeatOne);
        controller.playFromQueue([_song('a'), _song('b')], 0);
        async.flushMicrotasks();
        expect(engine.loadedUrls, ['https://cdn.example/a-1.flac']);

        // 只播了 60s / 240s 就 completed：单曲循环不应把它当作自然结束。
        engine.emitPosition(const Duration(seconds: 60));
        engine.emitState(false, ProcessingState.completed);
        async.flushMicrotasks();

        expect(engine.seekCalls, 0);
        expect(gateway.refreshCount, 1);
        expect(engine.loadedUrls, [
          'https://cdn.example/a-1.flac',
          'https://cdn.example/a-2.flac',
        ]);
        expect(engine.initialPositions, [null, const Duration(seconds: 60)]);
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(controller.recovering, isFalse);
        expect(controller.playing, isTrue);
        expect(controller.position, const Duration(seconds: 60));
        expect(controller.error, isNull);

        // 恢复后完整播到曲尾：此时才按 repeatOne 从 0 重播，且不重新解析地址。
        engine.emitPosition(const Duration(minutes: 4));
        engine.emitState(false, ProcessingState.completed);
        async.flushMicrotasks();

        expect(engine.seekCalls, 1);
        expect(engine.seekPositions, [Duration.zero]);
        expect(engine.loadedUrls, hasLength(2));
        expect(gateway.requestedQualities, hasLength(2));
        expect(gateway.refreshCount, 1);
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(controller.playing, isTrue);
        expect(controller.completed, isFalse);
        expect(controller.position, Duration.zero);
        expect(controller.error, isNull);

        // 重播后再次提前结束：位置/最远位置/异常预算已重置，
        // 应从新的断点 30s 恢复，而不是把曲尾的旧位置（4min）当作自然播完。
        engine.emitPosition(const Duration(seconds: 30));
        engine.emitState(false, ProcessingState.completed);
        async.flushMicrotasks();

        expect(engine.seekCalls, 1, reason: '提前结束不能走单曲重播的 seek(0)');
        expect(gateway.refreshCount, 2);
        expect(engine.loadedUrls, [
          'https://cdn.example/a-1.flac',
          'https://cdn.example/a-2.flac',
          'https://cdn.example/a-3.flac',
        ]);
        expect(engine.initialPositions, [
          null,
          const Duration(seconds: 60),
          const Duration(seconds: 30),
        ]);
        expect(gateway.requestedQualities, hasLength(3));
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(controller.recovering, isFalse);
        expect(controller.playing, isTrue);
        expect(controller.position, const Duration(seconds: 30));
        expect(controller.completed, isFalse);
        expect(controller.error, isNull);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('从 repeatAll 切回 order 后播完末尾恢复停止，队尾手动 next 不再环绕', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );

        controller.setPlayMode(SaverPlayMode.repeatAll);
        controller.playFromQueue([_song('a'), _song('b')], 1);
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.hasNext, isTrue, reason: 'repeatAll 队尾可 next 环绕');
        expect(controller.hasPrevious, isTrue);

        controller.setPlayMode(SaverPlayMode.order);
        expect(controller.hasNext, isFalse);
        expect(controller.hasPrevious, isTrue);

        _completeNaturally(async, engine);

        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expect(controller.completed, isTrue);
        expect(controller.playing, isFalse);
        expect(controller.error, isNull);
        expect(engine.loadedUrls, ['https://cdn.example/b.flac']);
        expect(gateway.requestedQualities, hasLength(1));

        // 播放结束后手动 next 仍不操作，previous 仍可回退并重新开始播放。
        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expect(engine.loadedUrls, hasLength(1));

        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(controller.playing, isTrue);
        expect(controller.completed, isFalse);
        expect(controller.error, isNull);
        expect(engine.loadedUrls, [
          'https://cdn.example/b.flac',
          'https://cdn.example/a.flac',
        ]);

        controller.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group('SaverPlayerController 随机播放与销毁安全', () {
    FakeSaverPlaybackGateway dynamicGateway() => FakeSaverPlaybackGateway(
      onResolve: (song, quality) async =>
          _full('https://cdn.example/${song.id}.flac', KugouQuality.lossless),
    );

    test('shuffle 自然播完与手动 next 随机切到不同曲目，previous 按历史返回', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final random = _SequenceRandom([1, 0, 0, 1]);
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
          random: random,
        );

        controller.setPlayMode(SaverPlayMode.shuffle);
        controller.playFromQueue([_song('a'), _song('b'), _song('c')], 0);
        async.flushMicrotasks();
        expect(controller.playMode, SaverPlayMode.shuffle);
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(controller.hasNext, isTrue);
        expect(controller.hasPrevious, isTrue);

        void expectConsistent() {
          expect(
            controller.currentSong?.id,
            controller.queue[controller.currentIndex].id,
          );
          expect(controller.playing, isTrue);
          expect(controller.completed, isFalse);
          expect(controller.error, isNull);
        }

        // 自然播完：当前 0，nextInt(2) => 1 => 候选 1>=0 后移为 2（c）。
        _completeNaturally(async, engine);
        expect(controller.currentSong?.id, 'c');
        expect(controller.currentIndex, 2);
        expectConsistent();
        expect(engine.loadedUrls, [
          'https://cdn.example/a.flac',
          'https://cdn.example/c.flac',
        ]);
        expect(gateway.requestedQualities, hasLength(2));

        // 手动 next：当前 2，随机 0 => 候选 0（a），与当前不同。
        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expectConsistent();

        // 手动 next：当前 0，随机 0 => 候选后移为 1（b）。
        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);
        expectConsistent();
        expect(engine.loadedUrls, [
          'https://cdn.example/a.flac',
          'https://cdn.example/c.flac',
          'https://cdn.example/a.flac',
          'https://cdn.example/b.flac',
        ]);

        // 历史为 [a, c, a]（最近的在末尾）。previous 依次回到 a、c、a。
        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expectConsistent();

        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'c');
        expect(controller.currentIndex, 2);
        expectConsistent();

        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expectConsistent();

        // 历史已空：previous 仍可用，随机切到与当前不同的 c，并把 a 记入历史。
        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'c');
        expect(controller.currentIndex, 2);
        expectConsistent();

        // 再 previous 应先回到 a。
        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expectConsistent();
        expect(random.callCount, 4);
        expect(engine.loadedUrls, hasLength(9));
        expect(gateway.requestedQualities, hasLength(9));

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('shuffle 单曲队列自然播完从 0 重播当前，手动切歌安全 no-op', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final random = _SequenceRandom([0]);
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
          random: random,
        );

        controller.setPlayMode(SaverPlayMode.shuffle);
        controller.playFromQueue([_song('a')], 0);
        async.flushMicrotasks();
        expect(controller.hasNext, isFalse);
        expect(controller.hasPrevious, isFalse);

        controller.next();
        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(engine.loadedUrls, ['https://cdn.example/a.flac']);
        expect(random.callCount, 0);

        _completeNaturally(async, engine);

        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 0);
        expect(controller.completed, isFalse);
        expect(controller.playing, isTrue);
        expect(controller.position, Duration.zero);
        expect(controller.error, isNull);
        expect(engine.seekCalls, 1);
        expect(engine.seekPositions, [Duration.zero]);
        expect(engine.loadedUrls, ['https://cdn.example/a.flac']);
        expect(gateway.requestedQualities, hasLength(1));
        expect(engine.playCalls, 2);
        expect(random.callCount, 0);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('shuffle 历史按歌曲 id 记录：重排后 previous 仍回到原歌曲，切出模式清空历史', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        // 队列 [a,b,c,d]，从 a 开始：next→b（0→1），next→c（1→2）。
        final random = _SequenceRandom([0, 1]);
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
          random: random,
        );
        controller.setPlayMode(SaverPlayMode.shuffle);
        controller.playFromQueue(
          [_song('a'), _song('b'), _song('c'), _song('d')],
          0,
        );
        async.flushMicrotasks();

        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 1);

        controller.next();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'c');
        expect(controller.currentIndex, 2);

        // 把当前 c 移到队首，历史仍应按 id 指向 b、a。
        controller.move(2, 0);
        async.flushMicrotasks();
        expect(controller.queue.map((s) => s.id), ['c', 'a', 'b', 'd']);
        expect(controller.currentSong?.id, 'c');
        expect(controller.currentIndex, 0);
        expect(engine.loadedUrls, hasLength(3), reason: '重排不重新加载');

        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'b');
        expect(controller.currentIndex, 2);
        expect(controller.playing, isTrue);

        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 1);
        expect(controller.playing, isTrue);

        // 切出随机模式再切回：历史清空，previous 走随机兜底而不是回到上一首 b。
        controller.setPlayMode(SaverPlayMode.order);
        controller.setPlayMode(SaverPlayMode.shuffle);
        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'c');
        expect(controller.currentIndex, 0);
        expect(controller.queue[controller.currentIndex].id, 'c');
        expect(controller.playing, isTrue);
        expect(controller.error, isNull);
        expect(random.callCount, 3);

        // 随机兜底时把来源 a 记入历史，再 previous 回到 a。
        controller.previous();
        async.flushMicrotasks();
        expect(controller.currentSong?.id, 'a');
        expect(controller.currentIndex, 1);
        expect(random.callCount, 3);

        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('dispose 后模式/队列操作不抛异常也不通知监听者', () {
      fakeAsync((async) {
        final engine = FakeSaverAudioEngine();
        final gateway = dynamicGateway();
        final controller = SaverPlayerController(
          engine: engine,
          gateway: gateway,
        );
        controller.playFromQueue([_song('a'), _song('b')], 0);
        async.flushMicrotasks();
        var notifications = 0;
        controller.addListener(() => notifications++);

        controller.dispose();
        async.flushMicrotasks();
        expect(engine.disposed, isTrue);

        controller.setPlayMode(SaverPlayMode.repeatOne);
        controller.cyclePlayMode();
        controller.move(0, 1);
        controller.removeAt(0);
        controller.removeAt(5);
        controller.removeSong('a');
        controller.next();
        controller.previous();
        controller.playAt(1);
        controller.clearQueue();
        async.flushMicrotasks();

        expect(notifications, 0);
        expect(controller.playMode, SaverPlayMode.order);
        expect(controller.queue.map((s) => s.id), ['a', 'b']);
        expect(controller.currentIndex, 0);
        expect(controller.currentSong?.id, 'a');
      });
    });
  });
}
