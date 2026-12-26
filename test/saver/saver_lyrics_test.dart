import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/saver/saver_lyrics.dart';
import 'package:md3music/saver/saver_lyrics_view.dart';
import 'package:md3music/saver/saver_player.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:md3music/services/kugou_api/lyric_lookup_result.dart';

Song _song(String id) => Song(
  id: id,
  title: '歌曲$id',
  artist: '测试歌手',
  album: '测试专辑',
  duration: const Duration(minutes: 4),
  isOnline: true,
  albumId: 'album-$id',
  albumAudioId: 'audio-$id',
);

/// KRC 明文样本：两行逐字歌词（1000ms / 4000ms 开始）。
const String _krcText =
    '[ar:测试歌手]\n'
    '[ti:测试歌曲]\n'
    '[1000,2000]<0,500,0>你<500,500,0>好<1000,1000,0>呀\n'
    '[4000,1500]<0,750,0>世<750,750,0>界';

/// KRC 场景下解码后的 LRC 备选；displayLyric 应优先 KRC，不应采用这份文本。
const String _krcFallbackLrc =
    '[00:01.00]LRC 不应被采用\n'
    '[00:09.00]LRC 第二行';

const String _krcTranslation = '[00:01.00]Hello there\n[00:04.00]World';

const String _krcRoma = '[00:01.00]ni hao ya\n[00:04.00]shi jie';

/// LRC 样本：1000ms / 3500ms / 6000ms 三行。
const String _lrcText =
    '[ar:测试歌手]\n'
    '[ti:测试歌曲]\n'
    '[00:01.00]第一句\n'
    '[00:03.50]第二句\n'
    '[00:06.00]第三句';

const String _lrcTranslation =
    '[00:01.00]First line\n'
    '[00:03.50]Second line\n'
    '[00:06.00]Third line';

/// 第二首歌：第一句在 30s，用于验证切歌后 position=0 时重置滚动与歌词切换。
const String _nextSongLrc =
    '[00:30.00]新歌第一句\n'
    '[00:35.00]新歌第二句';

/// 生成逐行递增 2s 的 LRC；默认从 2s 开始，使 position=0 时尚未唱到第一句。
String _buildTimedLrc(int count, {int startSeconds = 2}) {
  final StringBuffer buffer = StringBuffer();
  for (int index = 0; index < count; index++) {
    final int totalSeconds = startSeconds + index * 2;
    final String minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final String seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    buffer.writeln('[$minutes:$seconds.00]歌词${index + 1}');
  }
  return buffer.toString();
}

ThemeData _testTheme() => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF00695C)),
);

SaverLyricsController _lyricsWith(SaverLyricsLoader loader) {
  final SaverLyricsController controller = SaverLyricsController(loader: loader);
  addTearDown(controller.dispose);
  return controller;
}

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

void main() {
  group('SaverLyricsController 解析', () {
    test('KRC 优先于 LRC，合并翻译与罗马音并标记字级时间', () async {
      final controller = _lyricsWith(
        (song) async => const LyricLookupResult.found(
          KugouLyric(
            content: 'raw-content',
            decodedContent: _krcFallbackLrc,
            decodedKrcContent: _krcText,
            translatedContent: _krcTranslation,
            romaContent: _krcRoma,
          ),
        ),
      );
      expect(controller.status, SaverLyricsStatus.idle);
      expect(controller.lines, isEmpty);

      await controller.load(_song('hash-krc'));

      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.songId, 'hash-krc');
      expect(controller.error, isNull);
      expect(controller.emptyReason, isNull);
      expect(controller.lines, hasLength(2));
      expect(controller.lines.map((line) => line.text), <String>['你好呀', '世界']);
      expect(controller.lines.map((line) => line.startTime), <int>[1000, 4000]);

      final first = controller.lines.first;
      expect(first.duration, 2000);
      expect(first.hasWordTiming, isTrue);
      expect(first.words, hasLength(3));
      expect(first.translation, 'Hello there');
      expect(first.roma, 'ni hao ya');
      expect(controller.lines[1].translation, 'World');
      expect(controller.hasWordTiming, isTrue);
      expect(controller.hasTranslation, isTrue);
      expect(controller.hasRoma, isTrue);
    });

    test('无 KRC 时降级 LRC，翻译合并为副行且不误报逐字时间', () async {
      final controller = _lyricsWith(
        (song) async => const LyricLookupResult.found(
          KugouLyric(
            content: _lrcText,
            decodedContent: _lrcText,
            translatedContent: _lrcTranslation,
          ),
        ),
      );

      await controller.load(_song('hash-lrc'));

      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.lines.map((line) => line.text), <String>[
        '第一句',
        '第二句',
        '第三句',
      ]);
      expect(controller.lines.map((line) => line.startTime), <int>[
        1000,
        3500,
        6000,
      ]);
      expect(controller.lines[0].translation, 'First line');
      expect(controller.lines[1].translation, 'Second line');
      expect(controller.lines[2].translation, 'Third line');
      expect(controller.hasTranslation, isTrue);
      expect(controller.hasWordTiming, isFalse);
      expect(controller.hasRoma, isFalse);
      expect(controller.lines[0].roma, isNull);
    });

    test('无翻译/罗马音时对应的标记为 false', () async {
      final controller = _lyricsWith(
        (song) async =>
            const LyricLookupResult.found(KugouLyric(content: _lrcText)),
      );

      await controller.load(_song('plain-lrc'));

      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.hasTranslation, isFalse);
      expect(controller.hasWordTiming, isFalse);
      expect(controller.hasRoma, isFalse);
      expect(controller.lines.every((line) => line.translation == null), isTrue);
    });

    test('KRC 解码为空白或纯空白时由有效 LRC 正常驱动同步歌词', () async {
      final controller = _lyricsWith(
        (song) async => const LyricLookupResult.found(
          KugouLyric(
            content: 'BASE64_KRC_RAW',
            decodedKrcContent: ' \n\t ',
            decodedContent: _lrcText,
            translatedContent: _lrcTranslation,
          ),
        ),
      );

      await controller.load(_song('blank-krc-lrc'));

      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.error, isNull);
      expect(controller.emptyReason, isNull);
      expect(controller.lines.map((line) => line.text), <String>[
        '第一句',
        '第二句',
        '第三句',
      ]);
      expect(controller.lines.first.startTime, 1000);
      expect(controller.lines.first.translation, 'First line');
      expect(controller.hasWordTiming, isFalse);
      expect(controller.hasTranslation, isTrue);
    });

    test('lines 为只读列表，外部不能改动控制器内部状态', () async {
      final controller = _lyricsWith(
        (song) async =>
            const LyricLookupResult.found(KugouLyric(content: _lrcText)),
      );
      await controller.load(_song('readonly'));
      expect(() => controller.lines.add(controller.lines.first), throwsUnsupportedError);
    });
  });

  group('SaverLyricsController activeIndexFor', () {
    test('首行之前、行边界与末行之后均取最后一条已开始的歌词', () async {
      final controller = _lyricsWith(
        (song) async =>
            const LyricLookupResult.found(KugouLyric(content: _lrcText)),
      );
      expect(controller.activeIndexFor(const Duration(seconds: 1)), -1);

      await controller.load(_song('boundary'));

      expect(controller.activeIndexFor(const Duration(milliseconds: -1)), -1);
      expect(controller.activeIndexFor(Duration.zero), -1);
      expect(controller.activeIndexFor(const Duration(milliseconds: 999)), -1);
      expect(controller.activeIndexFor(const Duration(milliseconds: 1000)), 0);
      expect(controller.activeIndexFor(const Duration(milliseconds: 3499)), 0);
      expect(controller.activeIndexFor(const Duration(milliseconds: 3500)), 1);
      expect(controller.activeIndexFor(const Duration(milliseconds: 5999)), 1);
      expect(controller.activeIndexFor(const Duration(milliseconds: 6000)), 2);
      expect(controller.activeIndexFor(const Duration(hours: 1)), 2);

      controller.clear();
      expect(controller.activeIndexFor(const Duration(seconds: 3)), -1);
    });
  });

  group('SaverLyricsController 异步竞态', () {
    test('切歌后迟到的旧歌曲结果被代次丢弃，不覆盖新歌歌词', () async {
      final Map<String, Completer<LyricLookupResult>> pending =
          <String, Completer<LyricLookupResult>>{
            'old': Completer<LyricLookupResult>(),
            'new': Completer<LyricLookupResult>(),
          };
      final List<String> requested = <String>[];
      final controller = _lyricsWith((song) {
        requested.add(song.id);
        return pending[song.id]!.future;
      });

      final Future<void> oldLoad = controller.load(_song('old'));
      expect(controller.status, SaverLyricsStatus.loading);
      expect(controller.songId, 'old');

      final Future<void> newLoad = controller.load(_song('new'));
      expect(controller.status, SaverLyricsStatus.loading);
      expect(controller.songId, 'new');
      expect(requested, <String>['old', 'new']);

      pending['new']!.complete(
        const LyricLookupResult.found(KugouLyric(content: _lrcText)),
      );
      await newLoad;
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.songId, 'new');
      expect(controller.lines, hasLength(3));

      pending['old']!.complete(
        const LyricLookupResult.found(
          KugouLyric(content: '[00:01.00]旧歌歌词'),
        ),
      );
      await oldLoad;

      expect(controller.songId, 'new');
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.lines.map((line) => line.text), <String>[
        '第一句',
        '第二句',
        '第三句',
      ]);
      expect(controller.lines.map((line) => line.text), isNot(contains('旧歌歌词')));
      expect(controller.error, isNull);
    });

    test('旧歌曲的失败响应不会覆盖新歌曲已就绪的歌词', () async {
      final Map<String, Completer<LyricLookupResult>> pending =
          <String, Completer<LyricLookupResult>>{
            'a': Completer<LyricLookupResult>(),
            'b': Completer<LyricLookupResult>(),
          };
      final controller = _lyricsWith((song) => pending[song.id]!.future);

      final Future<void> loadA = controller.load(_song('a'));
      final Future<void> loadB = controller.load(_song('b'));
      pending['b']!.complete(
        const LyricLookupResult.found(KugouLyric(content: _lrcText)),
      );
      await loadB;
      expect(controller.status, SaverLyricsStatus.ready);

      pending['a']!.complete(const LyricLookupResult.transientFailure());
      await loadA;

      expect(controller.songId, 'b');
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.error, isNull);
      expect(controller.lines, hasLength(3));
    });

    test('clear 后在途响应被丢弃，迟到的成功不能把状态改回 ready', () async {
      final Completer<LyricLookupResult> pending =
          Completer<LyricLookupResult>();
      final controller = _lyricsWith((song) => pending.future);

      final Future<void> load = controller.load(_song('a'));
      expect(controller.status, SaverLyricsStatus.loading);
      expect(controller.songId, 'a');

      controller.clear();
      expect(controller.status, SaverLyricsStatus.idle);
      expect(controller.songId, isNull);
      expect(controller.lines, isEmpty);
      expect(controller.error, isNull);
      expect(controller.emptyReason, isNull);

      pending.complete(
        const LyricLookupResult.found(KugouLyric(content: _lrcText)),
      );
      await load;

      expect(controller.status, SaverLyricsStatus.idle);
      expect(controller.songId, isNull);
      expect(controller.lines, isEmpty);
      expect(controller.error, isNull);
      expect(controller.activeIndexFor(const Duration(seconds: 5)), -1);
    });

    test('加载中重复 retry 不重复请求；没有目标歌曲时 retry 为安全 no-op', () async {
      final Map<String, Completer<LyricLookupResult>> pending =
          <String, Completer<LyricLookupResult>>{};
      int calls = 0;
      final controller = _lyricsWith((song) {
        calls++;
        final Completer<LyricLookupResult> completer =
            Completer<LyricLookupResult>();
        pending[song.id] = completer;
        return completer.future;
      });

      await controller.retry();
      expect(calls, 0);
      expect(controller.status, SaverLyricsStatus.idle);

      final Future<void> first = controller.load(_song('one'));
      expect(controller.status, SaverLyricsStatus.loading);
      await controller.retry();
      expect(calls, 1, reason: '加载中 retry 应被忽略');

      pending['one']!.complete(
        const LyricLookupResult.found(KugouLyric(content: _lrcText)),
      );
      await first;
      expect(controller.status, SaverLyricsStatus.ready);
      expect(calls, 1);
    });

    test('dispose 后在途响应被丢弃且不再通知监听器', () async {
      final Completer<LyricLookupResult> pending =
          Completer<LyricLookupResult>();
      final controller = SaverLyricsController(loader: (song) => pending.future);
      int notifications = 0;
      controller.addListener(() {
        notifications++;
      });

      final Future<void> load = controller.load(_song('late'));
      expect(notifications, 1);
      expect(controller.status, SaverLyricsStatus.loading);

      controller.dispose();
      pending.complete(
        const LyricLookupResult.found(KugouLyric(content: _lrcText)),
      );
      await load;

      expect(notifications, 1);
      expect(controller.status, SaverLyricsStatus.idle);
      expect(controller.songId, isNull);
      expect(controller.lines, isEmpty);
      expect(controller.error, isNull);
      expect(controller.activeIndexFor(const Duration(seconds: 2)), -1);

      await controller.retry();
      controller.clear();
      expect(notifications, 1);
    });
  });

  group('SaverLyricsController 首包进度', () {
    test('首个有效带时间轴进度立即进入 ready 并通知，最终完整结果覆盖更新', () async {
      final Completer<LyricLookupResult> finalResult =
          Completer<LyricLookupResult>();
      final SaverLyricsController controller = SaverLyricsController(
        progressLoader: (
          Song song,
          void Function(KugouLyric lyric) onProgress,
        ) {
          onProgress(
            const KugouLyric(
              content: '',
              decodedContent: _lrcText,
              translatedContent: _lrcTranslation,
            ),
          );
          return finalResult.future;
        },
      );
      addTearDown(controller.dispose);
      int notifications = 0;
      controller.addListener(() {
        notifications++;
      });

      final Future<void> load = controller.load(_song('progress-ready'));

      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.isLoading, isFalse);
      expect(controller.songId, 'progress-ready');
      expect(controller.error, isNull);
      expect(controller.emptyReason, isNull);
      expect(controller.lines.map((line) => line.text), <String>[
        '第一句',
        '第二句',
        '第三句',
      ]);
      expect(controller.lines.first.translation, 'First line');
      expect(controller.hasTranslation, isTrue);
      expect(controller.hasWordTiming, isFalse);
      expect(notifications, 2, reason: 'loading 通知一次，首个有效进度立即再通知一次');

      finalResult.complete(
        const LyricLookupResult.found(
          KugouLyric(
            content: '',
            decodedContent: '[00:01.00]被完整 KRC 替换的备选 LRC',
            decodedKrcContent: _krcText,
            translatedContent: _krcTranslation,
            romaContent: _krcRoma,
          ),
        ),
      );
      await load;

      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.lines.map((line) => line.text), <String>['你好呀', '世界']);
      expect(controller.lines.map((line) => line.startTime), <int>[1000, 4000]);
      expect(controller.hasWordTiming, isTrue);
      expect(controller.hasTranslation, isTrue);
      expect(controller.hasRoma, isTrue);
      expect(notifications, 3, reason: '最终完整结果到达后再通知一次');
    });

    test('异常进度不打断 loading 或覆盖已显示歌词，有效进度随后可用', () async {
      final Completer<LyricLookupResult> finalResult =
          Completer<LyricLookupResult>();
      late void Function(KugouLyric lyric) emitProgress;
      final SaverLyricsController controller = SaverLyricsController(
        progressLoader: (
          Song song,
          void Function(KugouLyric lyric) onProgress,
        ) {
          emitProgress = onProgress;
          return finalResult.future;
        },
      );
      addTearDown(controller.dispose);
      int notifications = 0;
      controller.addListener(() {
        notifications++;
      });

      final Future<void> load = controller.load(_song('progress-invalid'));
      expect(controller.status, SaverLyricsStatus.loading);
      expect(notifications, 1);

      const List<KugouLyric> invalidProgress = <KugouLyric>[
        KugouLyric(content: '   \n\t '),
        KugouLyric(decodedKrcContent: ' \n ', decodedContent: '\t', content: ' '),
        KugouLyric(content: 'RAW_BASE64_ENCRYPTED_CONTENT'),
        KugouLyric(content: '[00:01.00]\u00A0\n[00:03.00]   '),
      ];
      for (final KugouLyric progress in invalidProgress) {
        emitProgress(progress);
        expect(controller.status, SaverLyricsStatus.loading);
        expect(controller.lines, isEmpty);
        expect(controller.error, isNull);
        expect(controller.emptyReason, isNull);
        expect(notifications, 1, reason: '空白/占位/纯文本进度不通知也不改变状态');
      }

      emitProgress(const KugouLyric(content: '', decodedContent: _lrcText));
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.lines, hasLength(3));
      expect(notifications, 2);

      emitProgress(
        const KugouLyric(
          decodedKrcContent: ' \n ',
          decodedContent: '\t ',
          content: '   ',
        ),
      );
      emitProgress(
        const KugouLyric(content: '仍是无时间轴的纯文本，不能破坏已显示的歌词'),
      );
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.lines.map((line) => line.text), <String>[
        '第一句',
        '第二句',
        '第三句',
      ]);
      expect(controller.hasTranslation, isFalse);
      expect(controller.error, isNull);
      expect(notifications, 2, reason: '已显示歌词后异常进度也不通知、不覆盖');

      finalResult.complete(
        const LyricLookupResult.found(
          KugouLyric(
            content: '',
            decodedKrcContent: _krcText,
            translatedContent: _krcTranslation,
          ),
        ),
      );
      await load;

      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.lines.map((line) => line.text), <String>['你好呀', '世界']);
      expect(controller.hasWordTiming, isTrue);
      expect(controller.hasTranslation, isTrue);
      expect(controller.error, isNull);
      expect(notifications, 3);
    });

    test('旧代次进度与最终结果后的迟到进度均不会覆盖当前歌词', () async {
      final Map<String, Completer<LyricLookupResult>> pending =
          <String, Completer<LyricLookupResult>>{
            'old': Completer<LyricLookupResult>(),
            'new': Completer<LyricLookupResult>(),
          };
      final Map<String, void Function(KugouLyric lyric)> progress =
          <String, void Function(KugouLyric lyric)>{};
      final SaverLyricsController controller = SaverLyricsController(
        progressLoader: (
          Song song,
          void Function(KugouLyric lyric) onProgress,
        ) {
          progress[song.id] = onProgress;
          return pending[song.id]!.future;
        },
      );
      addTearDown(controller.dispose);
      int notifications = 0;
      controller.addListener(() {
        notifications++;
      });

      final Future<void> oldLoad = controller.load(_song('old'));
      progress['old']!(
        const KugouLyric(content: '', decodedContent: '[00:01.00]旧歌有效进度'),
      );
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.lines.single.text, '旧歌有效进度');
      expect(notifications, 2);

      final Future<void> newLoad = controller.load(_song('new'));
      expect(controller.status, SaverLyricsStatus.loading);
      expect(controller.songId, 'new');
      expect(controller.lines, isEmpty);
      expect(notifications, 3);

      progress['old']!(
        const KugouLyric(content: '', decodedContent: '[00:01.00]旧歌迟到进度'),
      );
      expect(controller.status, SaverLyricsStatus.loading);
      expect(controller.lines, isEmpty);
      expect(notifications, 3, reason: '旧代次进度必须丢弃');

      progress['new']!(
        const KugouLyric(content: '', decodedContent: _nextSongLrc),
      );
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.lines.map((line) => line.text), <String>[
        '新歌第一句',
        '新歌第二句',
      ]);
      expect(notifications, 4);

      pending['old']!.complete(
        const LyricLookupResult.found(
          KugouLyric(content: '', decodedContent: '[00:01.00]旧歌最终结果'),
        ),
      );
      await oldLoad;
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.songId, 'new');
      expect(controller.lines.map((line) => line.text), <String>[
        '新歌第一句',
        '新歌第二句',
      ]);
      expect(notifications, 4, reason: '旧代次最终结果也必须丢弃');

      pending['new']!.complete(
        const LyricLookupResult.found(
          KugouLyric(
            content: '',
            decodedKrcContent: _krcText,
            translatedContent: _krcTranslation,
          ),
        ),
      );
      await newLoad;
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.lines.map((line) => line.text), <String>['你好呀', '世界']);
      expect(notifications, 5);

      progress['new']!(
        const KugouLyric(
          content: '',
          decodedContent: '[00:01.00]最终结果之后的迟到进度',
        ),
      );
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.lines.map((line) => line.text), <String>['你好呀', '世界']);
      expect(controller.hasWordTiming, isTrue);
      expect(notifications, 5, reason: '最终结果到达后不再接受迟到进度');
    });
  });

  group('SaverLyricsController 空态与错误', () {
    test('notFound 进入空态并带明确的未收录说明', () async {
      final controller = _lyricsWith(
        (song) async => const LyricLookupResult.notFound(),
      );

      await controller.load(_song('missing'));

      expect(controller.status, SaverLyricsStatus.empty);
      expect(controller.error, isNull);
      expect(controller.lines, isEmpty);
      expect(controller.songId, 'missing');
      expect(controller.emptyReason, SaverLyricsController.notFoundReason);
      expect(controller.emptyReason, contains('未收录'));
      expect(controller.hasTranslation, isFalse);
      expect(controller.hasWordTiming, isFalse);
      expect(controller.activeIndexFor(const Duration(seconds: 3)), -1);
    });

    test('歌词文本为空白或只有占位行时进入空态', () async {
      final blank = _lyricsWith(
        (song) async =>
            const LyricLookupResult.found(KugouLyric(content: '   \n\t  ')),
      );
      await blank.load(_song('blank'));
      expect(blank.status, SaverLyricsStatus.empty);
      expect(blank.error, isNull);
      expect(blank.lines, isEmpty);
      expect(blank.songId, 'blank');
      expect(blank.emptyReason, SaverLyricsController.blankReason);

      // 只有带时间戳的空白占位行（NBSP）时同样没有可显示的歌词内容。
      final placeholderOnly = _lyricsWith(
        (song) async => const LyricLookupResult.found(
          KugouLyric(content: '[00:01.00]\u00A0\n[00:05.00]   '),
        ),
      );
      await placeholderOnly.load(_song('placeholder'));
      expect(placeholderOnly.status, SaverLyricsStatus.empty);
      expect(placeholderOnly.error, isNull);
      expect(placeholderOnly.lines, isEmpty);
      expect(placeholderOnly.emptyReason, SaverLyricsController.blankReason);
    });

    test('transientFailure 进入可重试错误态，retry 成功后恢复', () async {
      int calls = 0;
      final controller = _lyricsWith((song) async {
        calls++;
        return calls == 1
            ? const LyricLookupResult.transientFailure()
            : const LyricLookupResult.found(KugouLyric(content: _lrcText));
      });

      await controller.load(_song('flaky'));
      expect(controller.status, SaverLyricsStatus.error);
      expect(controller.error, SaverLyricsController.networkErrorMessage);
      expect(controller.error, contains('网络'));
      expect(controller.error, contains('重试'));
      expect(controller.emptyReason, isNull);
      expect(controller.lines, isEmpty);
      expect(controller.songId, 'flaky');
      expect(controller.activeIndexFor(const Duration(seconds: 2)), -1);
      expect(controller.hasTranslation, isFalse);

      await controller.retry();
      expect(calls, 2);
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.error, isNull);
      expect(controller.songId, 'flaky');
      expect(controller.lines, hasLength(3));
      expect(controller.lines.first.text, '第一句');
    });

    test('loader 抛出网络异常不会外抛，转为可重试错误且 retry 可成功', () async {
      int calls = 0;
      final controller = _lyricsWith((song) async {
        calls++;
        if (calls == 1) throw Exception('network down');
        return const LyricLookupResult.found(KugouLyric(content: _lrcText));
      });

      await expectLater(controller.load(_song('throws')), completes);
      expect(controller.status, SaverLyricsStatus.error);
      expect(controller.error, SaverLyricsController.networkErrorMessage);
      expect(controller.lines, isEmpty);
      expect(controller.songId, 'throws');

      await controller.retry();
      expect(calls, 2);
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.error, isNull);
      expect(controller.lines, hasLength(3));
    });

    test('invalidData 进入可重试错误态', () async {
      final controller = _lyricsWith(
        (song) async => const LyricLookupResult.invalidData(),
      );
      await controller.load(_song('invalid'));
      expect(controller.status, SaverLyricsStatus.error);
      expect(controller.error, SaverLyricsController.invalidMessage);
      expect(controller.error, contains('重试'));
      expect(controller.lines, isEmpty);
      expect(controller.songId, 'invalid');
      expect(controller.emptyReason, isNull);
    });

    test('canceled 查询按可重试错误呈现', () async {
      final controller = _lyricsWith(
        (song) async => const LyricLookupResult.canceled(),
      );
      await controller.load(_song('canceled'));
      expect(controller.status, SaverLyricsStatus.error);
      expect(controller.error, SaverLyricsController.canceledMessage);
      expect(controller.error, contains('重试'));
      expect(controller.lines, isEmpty);
    });

    test('无法识别的纯文本按解析失败处理，重试拿到有效时间轴后恢复', () async {
      int calls = 0;
      final controller = _lyricsWith((song) async {
        calls++;
        return calls == 1
            ? const LyricLookupResult.found(
                KugouLyric(content: '这段文字没有任何时间戳，无法同步播放进度'),
              )
            : const LyricLookupResult.found(KugouLyric(content: _lrcText));
      });

      await controller.load(_song('plain-text'));
      expect(controller.status, SaverLyricsStatus.error);
      expect(controller.error, SaverLyricsController.parseFailureMessage);
      expect(controller.error, contains('解析失败'));
      expect(controller.lines, isEmpty);
      expect(controller.songId, 'plain-text');

      await controller.retry();
      expect(controller.status, SaverLyricsStatus.ready);
      expect(controller.error, isNull);
      expect(controller.lines, hasLength(3));
    });
  });

  group('SaverLyricsView', () {
    testWidgets('高亮当前行、显示翻译副行，并按行起始时间回调 onSeek', (tester) async {
      final controller = SaverLyricsController(
        loader: (song) async => const LyricLookupResult.found(
          KugouLyric(content: _lrcText, translatedContent: _lrcTranslation),
        ),
      );
      addTearDown(controller.dispose);
      await controller.load(_song('view'));

      final ThemeData theme = _testTheme();
      final List<Duration> taps = <Duration>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                height: 300,
                child: SaverLyricsView(
                  controller: controller,
                  position: const Duration(milliseconds: 3600),
                  onSeek: taps.add,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('第一句'), findsOneWidget);
      expect(find.text('First line'), findsOneWidget);
      final Text active = tester.widget<Text>(find.text('第二句'));
      final Text inactive = tester.widget<Text>(find.text('第一句'));
      final Text secondary = tester.widget<Text>(find.text('Second line'));
      expect(active.style?.color, theme.colorScheme.primary);
      expect(active.style?.fontWeight, FontWeight.w800);
      expect(active.style?.fontSize, greaterThan(inactive.style?.fontSize ?? 0));
      expect(inactive.style?.color, isNot(theme.colorScheme.primary));
      expect(secondary.style?.fontSize, lessThan(active.style?.fontSize ?? 0));
      expect(secondary.style?.color, isNot(theme.colorScheme.primary));

      await tester.tap(find.text('第一句'));
      expect(taps, <Duration>[const Duration(milliseconds: 1000)]);
      await tester.tap(find.text('第三句'));
      expect(taps, hasLength(2));
      expect(taps.last, const Duration(milliseconds: 6000));

      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('位置变化时平滑滚动到当前行并切换高亮', (tester) async {
      final controller = SaverLyricsController(
        loader: (song) async =>
            LyricLookupResult.found(KugouLyric(content: _buildTimedLrc(12))),
      );
      addTearDown(controller.dispose);
      await controller.load(_song('scroll'));

      final ThemeData theme = _testTheme();
      final ValueNotifier<Duration> position =
          ValueNotifier<Duration>(Duration.zero);
      addTearDown(position.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                height: 220,
                child: ValueListenableBuilder<Duration>(
                  valueListenable: position,
                  builder: (BuildContext context, Duration value, Widget? child) {
                    return SaverLyricsView(
                      controller: controller,
                      position: value,
                      onSeek: (Duration _) {},
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ScrollableState scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(SaverLyricsView),
          matching: find.byType(Scrollable),
        ),
      );
      expect(scrollable.position.pixels, 0);
      expect(
        tester.widget<Text>(find.text('歌词1')).style?.color,
        isNot(theme.colorScheme.primary),
      );

      // 11600ms → 歌词5（10000ms 开始）成为当前行；应自动滚动并高亮。
      position.value = const Duration(milliseconds: 11600);
      await tester.pump();
      await tester.pumpAndSettle();

      expect(scrollable.position.pixels, greaterThan(0));
      expect(
        tester.widget<Text>(find.text('歌词5')).style?.color,
        theme.colorScheme.primary,
      );
      expect(
        tester.widget<Text>(find.text('歌词1')).style?.color,
        isNot(theme.colorScheme.primary),
      );
      final double viewTop = tester.getTopLeft(find.byType(SaverLyricsView)).dy;
      final double viewHeight = tester.getSize(find.byType(SaverLyricsView)).height;
      final Offset activeCenter = tester.getCenter(find.text('歌词5'));
      expect(
        (activeCenter.dy - (viewTop + viewHeight / 2)).abs(),
        lessThan(48.0),
        reason: '当前行应滚动到视口中央附近',
      );

      // 位置回退（拖动进度条 / 暂停后回看）仍应重新定位并高亮当前行。
      position.value = const Duration(milliseconds: 2100);
      await tester.pump();
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(find.text('歌词1')).style?.color,
        theme.colorScheme.primary,
      );
      expect(
        tester.widget<Text>(find.text('歌词5')).style?.color,
        isNot(theme.colorScheme.primary),
      );
      expect(
        tester.getCenter(find.text('歌词1')).dy,
        closeTo(viewTop + viewHeight / 2, 48.0),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('错误态显示文案与重试按钮，点击重试后恢复歌词列表', (tester) async {
      int calls = 0;
      final SaverLyricsController controller = SaverLyricsController(
        loader: (song) async {
          calls++;
          if (calls == 1) return const LyricLookupResult.transientFailure();
          return const LyricLookupResult.found(KugouLyric(content: _lrcText));
        },
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: _testTheme(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                height: 300,
                child: SaverLyricsView(
                  controller: controller,
                  position: Duration.zero,
                  onSeek: (Duration _) {},
                ),
              ),
            ),
          ),
        ),
      );
      await controller.load(_song('retry-ui'));
      await tester.pump();

      expect(find.text(SaverLyricsController.networkErrorMessage), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('第一句'), findsNothing);

      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(calls, 2);
      expect(find.text('重试'), findsNothing);
      expect(find.text('第一句'), findsOneWidget);

      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('空态显示暂无歌词与未收录说明，且不出现重试按钮', (tester) async {
      final SaverLyricsController controller = SaverLyricsController(
        loader: (song) async => const LyricLookupResult.notFound(),
      );
      addTearDown(controller.dispose);
      await controller.load(_song('empty-ui'));

      await tester.pumpWidget(
        MaterialApp(
          theme: _testTheme(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                height: 300,
                child: SaverLyricsView(
                  controller: controller,
                  position: Duration.zero,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('暂无歌词'), findsOneWidget);
      expect(find.text(SaverLyricsController.notFoundReason), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      expect(find.text('第一句'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('SaverLyricsPanel', () {
    testWidgets('随播放器自动加载/切歌、暂停仍高亮，默认点击歌词调用 player.seek', (tester) async {
      final _FakeSaverAudioEngine engine = _FakeSaverAudioEngine();
      final SaverPlayerController player = SaverPlayerController(
        engine: engine,
        gateway: _FakeSaverPlaybackGateway(),
        // 测试中不需要看门狗，也避免周期性 Timer 干扰测试。
        tuning: const SaverPlaybackTuning(watchdogInterval: Duration(hours: 1)),
      );
      final List<String> requested = <String>[];
      final SaverLyricsController controller = SaverLyricsController(
        loader: (song) async {
          requested.add(song.id);
          if (song.id == 'song-1') {
            return const LyricLookupResult.found(
              KugouLyric(
                content: _lrcText,
                translatedContent: _lrcTranslation,
              ),
            );
          }
          return const LyricLookupResult.found(
            KugouLyric(content: _nextSongLrc),
          );
        },
      );
      final ThemeData theme = _testTheme();

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: Center(
                  child: SaverLyricsPanel(
                    player: player,
                    controller: controller,
                    height: 300,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 未播放任何歌曲：空态，且不发起歌词查询。
        expect(find.text('暂无歌词'), findsOneWidget);
        expect(requested, isEmpty);
        expect(controller.songId, isNull);

        // 播放第一首歌：面板自动加载歌词，页面无需手动调用 load。
        await player.playSong(_song('song-1'));
        await tester.pump();
        await tester.pumpAndSettle();
        expect(requested, <String>['song-1']);
        expect(controller.status, SaverLyricsStatus.ready);
        expect(controller.songId, 'song-1');
        expect(find.text('第一句'), findsOneWidget);
        expect(find.text('Third line'), findsOneWidget);

        // 播放器位置推进：高亮第二句（3500ms 开始）。
        engine.emitPosition(const Duration(milliseconds: 3600));
        await tester.pump();
        await tester.pumpAndSettle();
        expect(
          tester.widget<Text>(find.text('第二句')).style?.color,
          theme.colorScheme.primary,
        );
        expect(
          tester.widget<Text>(find.text('第一句')).style?.color,
          isNot(theme.colorScheme.primary),
        );

        // 暂停后仍保持当前行高亮。
        await player.togglePlayback();
        await tester.pump();
        expect(player.playing, isFalse);
        expect(
          tester.widget<Text>(find.text('第二句')).style?.color,
          theme.colorScheme.primary,
        );

        // 未传 onSeek：点击歌词默认调用 player.seek(Duration(milliseconds: startTime))。
        await tester.tap(find.text('第三句'));
        await tester.pump();
        expect(engine.seekPositions, <Duration>[const Duration(milliseconds: 6000)]);
        expect(player.position, const Duration(milliseconds: 6000));
        await tester.pumpAndSettle();
        expect(
          tester.widget<Text>(find.text('第三句')).style?.color,
          theme.colorScheme.primary,
        );

        // 切歌：自动加载新歌歌词，旧歌词消失，滚动位置重置（新歌首句 30s，position=0 时在顶部）。
        await player.playSong(_song('song-2'));
        await tester.pump();
        await tester.pumpAndSettle();
        expect(requested, <String>['song-1', 'song-2']);
        expect(controller.songId, 'song-2');
        expect(find.text('新歌第一句'), findsOneWidget);
        expect(find.text('第一句'), findsNothing);
        expect(find.text('第三句'), findsNothing);
        final ScrollableState scrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byType(SaverLyricsView),
            matching: find.byType(Scrollable),
          ),
        );
        expect(scrollable.position.pixels, 0);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        player.dispose();
        controller.dispose();
        await tester.pump();
      }
    });
  });
}
