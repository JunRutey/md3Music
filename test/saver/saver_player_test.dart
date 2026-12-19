import 'dart:async';
import 'dart:collection';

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

        // 同一音质再次卡顿：刷新次数已用尽，降为高音质(320)。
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
        expect(controller.qualityLabel, '高音质');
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
}
