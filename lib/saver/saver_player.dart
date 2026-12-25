import 'dart:async';
import 'dart:math';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../data/models/song.dart';
import '../providers/playback_stall_policy.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_models.dart';
import 'saver_output_mode.dart';

/// 保存器播放器对音频引擎的最小依赖，便于在不接触平台通道的情况下测试恢复逻辑。
abstract class SaverAudioEngine {
  Stream<PlayerState> get playerStateStream;
  Stream<Duration> get positionStream;
  Stream<Duration?> get durationStream;
  Stream<PlayerException> get errorStream;

  Duration get position;
  Duration get bufferedPosition;

  Future<Duration?> setUrl(String url, {Duration? initialPosition});
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> dispose();
}

/// 真实音频引擎可选实现：在加载音源时把当前歌曲身份/标题/歌手/专辑/封面
/// 作为 just_audio 的 tag 交给原生 MediaSession（不影响测试 fake）。
abstract class SaverMetadataAudioEngine implements SaverAudioEngine {
  void setNextSourceMetadata(Map<String, dynamic>? metadata);
}

/// 播放地址与会话刷新网关（默认实现直接走 [KugouApiClient]）。
abstract class SaverPlaybackGateway {
  bool get isLoggedIn;
  bool get hasVipToken;

  /// 按偏好音质解析完整播放地址（内部允许按账号真实权益逐级降级）。
  Future<KugouPlayUrl?> resolve(Song song, {required String quality});

  /// 刷新当前账号会话（包括可能缺失/过期的 vip_token）。
  Future<bool> refreshSession();
}

/// 播放恢复相关时序参数；单元测试可缩短间隔。
class SaverPlaybackTuning {
  const SaverPlaybackTuning({
    this.watchdogInterval = const Duration(seconds: 2),
    this.maxStallRetries = 3,
    this.maxAbnormalRetries = 3,
    this.maxErrorRecoveries = 3,
    this.slowWindowsBeforeRecovery = 2,
    this.minimumPlaybackRate = 0.5,
    this.minimumBufferedHeadroom = const Duration(seconds: 10),
    this.defaultGraceTicks = 4,
    this.highQualityGraceTicks = 8,
  });

  /// 位置采样周期（看门狗心跳）。
  final Duration watchdogInterval;

  /// 同一音质下，连续卡顿刷新 URL 的最大次数；用尽后尝试降一档音质。
  final int maxStallRetries;

  /// 在线歌曲提前结束时，重新解析并从断点续播的最大次数。
  final int maxAbnormalRetries;

  /// 平台播放错误/play future 异常时自动恢复的最大次数。
  final int maxErrorRecoveries;

  /// 连续多少个采样窗口低速且缓冲不足后判定为 CDN 卡顿。
  final int slowWindowsBeforeRecovery;

  /// 位置前进速度低于该倍率视为低速。
  final double minimumPlaybackRate;

  /// 缓冲余量高于该值时先消耗已缓冲音频，不急于重建解码器。
  final Duration minimumBufferedHeadroom;

  /// 标准/高品起播或恢复后的宽限采样次数。
  final int defaultGraceTicks;

  /// 无损/Hi-Res/母带起播或恢复后的宽限采样次数。
  final int highQualityGraceTicks;
}

class _ApiSaverPlaybackGateway implements SaverPlaybackGateway {
  _ApiSaverPlaybackGateway(this._api);

  final KugouApiClient _api;

  @override
  bool get isLoggedIn => _api.isLoggedIn;

  @override
  bool get hasVipToken => _api.hasVipToken;

  @override
  Future<KugouPlayUrl?> resolve(Song song, {required String quality}) {
    return _api.getSongUrlWithFallback(
      song.id,
      quality: quality,
      albumId: song.albumId,
      albumAudioId: song.albumAudioId,
      totalTimeout: const Duration(seconds: 45),
    );
  }

  @override
  Future<bool> refreshSession() => _api.refreshSession();
}

/// 从原完整应用 `AudioService._createPlayer/_configureAudioSession` 精简出的音频引擎。
///
/// 只保留单路主播放器与稳定起播所需的核心配置，去掉交叉淡化辅播放器、伴唱轨、
/// USB 独占/硬解/均衡器等完整功能。两条配置是原播放器真机验证过的硬约束：
/// - `handleAudioSessionActivation: false` 并让 audio_session 保持 `setActive(false)`：
///   焦点由 fork 后的 Media3 `AudioFocusManager` 唯一持有。若保留 just_audio 默认值，
///   audio_session 与 Media3 会各自 requestAudioFocus，同一进程内互相授予 LOSS，
///   表现为刚起播约 70ms 就被暂停（旧版保存器“播放一小段就断”的直接原因）。
/// - `handleInterruptions: false`：焦点暂停/恢复交给 Media3，避免 Dart 层重复处理。
/// 同时沿用原播放器的高码率缓冲策略：15s 起播缓冲、最长 60s、卡顿后 5s 恢复窗口。
class _JustAudioSaverEngine
    implements SaverAudioEngine, SaverMetadataAudioEngine {
  _JustAudioSaverEngine() {
    _sessionReady = _configureAudioSession();
  }

  late final Future<void> _sessionReady;
  late final AudioPlayer _player = _createPlayer();
  Map<String, dynamic>? _nextSourceMetadata;

  static AudioPlayer _createPlayer() => AudioPlayer(
    handleInterruptions: false,
    handleAudioSessionActivation: false,
    audioLoadConfiguration: AudioLoadConfiguration(
      androidLoadControl: AndroidLoadControl(
        minBufferDuration: const Duration(seconds: 15),
        maxBufferDuration: const Duration(seconds: 60),
        bufferForPlaybackDuration: const Duration(seconds: 2),
        bufferForPlaybackAfterRebufferDuration: const Duration(seconds: 5),
      ),
    ),
  );

  static Future<void> _configureAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      // 与原播放器一致：停用 audio_session 自己的焦点请求，Media3 是唯一持有者。
      await session.setActive(false);
    } catch (e) {
      // 配置失败不能阻断播放：播放器本身仍会通过 Media3 申请音频焦点。
      debugPrint('[SaverPlayerEngine] 配置音频会话失败: $e');
    }
  }

  @override
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<Duration?> get durationStream => _player.durationStream;

  @override
  Stream<PlayerException> get errorStream => _player.errorStream;

  @override
  Duration get position => _player.position;

  @override
  Duration get bufferedPosition => _player.bufferedPosition;

  @override
  Future<Duration?> setUrl(String url, {Duration? initialPosition}) {
    final metadata = _nextSourceMetadata;
    _nextSourceMetadata = null;
    if (metadata == null) {
      return _player.setUrl(url, initialPosition: initialPosition);
    }
    return _player.setAudioSource(
      AudioSource.uri(Uri.parse(url), tag: metadata),
      initialPosition: initialPosition,
    );
  }

  @override
  void setNextSourceMetadata(Map<String, dynamic>? metadata) {
    _nextSourceMetadata = metadata;
  }

  @override
  Future<void> play() async {
    await _sessionReady;
    await _player.play();
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> dispose() => _player.dispose();
}

/// 保存器播放模式。控制器自己管理播放顺序与随机选曲，不使用 just_audio 的 shuffleMode。
enum SaverPlayMode { order, repeatAll, repeatOne, shuffle }

/// 播放模式的中文标签，UI 可直接使用，也可自行覆盖文案。
extension SaverPlayModeLabel on SaverPlayMode {
  String get label => switch (this) {
    SaverPlayMode.order => '顺序播放',
    SaverPlayMode.repeatAll => '列表循环',
    SaverPlayMode.repeatOne => '单曲循环',
    SaverPlayMode.shuffle => '随机播放',
  };
}

/// 保存器播放控制器：以单曲播放为核心，但对在线流提供与完整播放器同口径的基础可靠性：
///
/// - 登录账号只接受完整音源：缺失 VIP 凭证或只返回试听片段时先刷新会话重试，
///   仍不完整则明确报错，不把几十秒试听当成正常播放；
/// - 在线歌曲不足曲长 80% 就 `completed` 时重新解析地址，从断开位置续播；
/// - 平台错误/`play()` 异常自动刷新地址并从断点恢复；
/// - 位置看门狗按原播放器的速率+缓冲策略识别 CDN 限速，刷新 URL 续播，
///   同一音质多次失败后自动降低一档音质。
/// - 支持可编辑播放队列（删除、重排）与顺序/列表循环/单曲循环/随机播放模式，
///   队列编辑与模式切换不打断正在播放的歌曲。
class SaverPlayerController extends ChangeNotifier {
  SaverPlayerController({
    KugouApiClient? api,
    SaverAudioEngine? engine,
    SaverPlaybackGateway? gateway,
    Random? random,
    SaverOutputModeController? outputMode,
    this.tuning = const SaverPlaybackTuning(),
  }) : _gateway =
           gateway ??
           _ApiSaverPlaybackGateway(api ?? KugouApiClient()),
       _engine = engine ?? _JustAudioSaverEngine(),
       _random = random ?? Random() {
    _outputMode = outputMode;
    if (outputMode != null) {
      outputMode.onExclusiveDisabled = _handleOutputExclusiveDisabled;
    }
    _stateSub = _engine.playerStateStream.listen(
      _onPlayerState,
      onError: (Object error) {
        debugPrint('[SaverPlayer] playerStateStream 错误: $error');
      },
    );
    _positionSub = _engine.positionStream.listen(
      _onPosition,
      onError: (Object error) {
        debugPrint('[SaverPlayer] positionStream 错误: $error');
      },
    );
    _durationSub = _engine.durationStream.listen(
      _onDuration,
      onError: (Object error) {
        debugPrint('[SaverPlayer] durationStream 错误: $error');
      },
    );
    _errorSub = _engine.errorStream.listen(
      _onEngineError,
      onError: (Object error) {
        debugPrint('[SaverPlayer] errorStream 错误: $error');
      },
    );
  }

  final SaverPlaybackGateway _gateway;
  final SaverAudioEngine _engine;
  final SaverPlaybackTuning tuning;
  /// 随机模式选曲用；测试可注入确定性序列。
  final Random _random;
  SaverOutputModeController? _outputMode;

  late final StreamSubscription<PlayerState> _stateSub;
  late final StreamSubscription<Duration> _positionSub;
  late final StreamSubscription<Duration?> _durationSub;
  late final StreamSubscription<PlayerException> _errorSub;
  Timer? _watchdog;

  final List<Song> _queue = <Song>[];
  int _currentIndex = -1;
  SaverPlayMode _playMode = SaverPlayMode.order;

  /// 随机模式下已经播放过、可用 [previous] 回退的歌曲 id（最近的在末尾）。
  /// 用 id 而不是下标保存，队列重排/删减后仍然有效。
  final List<String> _shuffleHistory = <String>[];
  Song? _song;
  String? _url;
  String? _qualityLabel;
  String? _resolvedQuality;
  String? _preferredQuality;
  bool _isTrial = false;
  bool _resolving = false;
  bool _recovering = false;
  bool _playing = false;
  bool _buffering = false;
  bool _completed = false;
  bool _sourceReady = false;
  bool _handlingCompletion = false;
  bool _outputNeedsReload = false;
  bool _disposed = false;
  String? _error;
  Duration _position = Duration.zero;
  Duration? _duration;
  Duration _positionFloor = Duration.zero;
  bool _hasPositionFloor = false;
  Duration _furthestPosition = Duration.zero;
  Duration _lastPlatformPosition = Duration.zero;
  int _operation = 0;
  int _abnormalRetries = 0;
  int _errorRecoveries = 0;
  int _stallRetries = 0;
  int _downgradeAttempts = 0;
  int _playToken = 0;
  int _slowWindows = 0;
  int _graceTicksRemaining = 0;
  Duration _samplePosition = Duration.zero;

  Song? get currentSong => _song;
  List<Song> get queue => List<Song>.unmodifiable(_queue);
  int get currentIndex => _currentIndex;
  SaverPlayMode get playMode => _playMode;
  SaverOutputModeController? get outputMode => _outputMode;

  /// 手动“上一首”是否可用。
  ///
  /// - order / repeatOne：只按队列相邻回退，队首不可用；
  /// - repeatAll：队列多于一首时首尾环绕；
  /// - shuffle：队列多于一首时总是可用（优先历史，其次随机兜底）；
  /// - 单曲队列、空队列或 currentIndex 无效时均不可用。
  bool get hasPrevious {
    if (_currentIndex < 0 || _currentIndex >= _queue.length) return false;
    switch (_playMode) {
      case SaverPlayMode.order:
      case SaverPlayMode.repeatOne:
        return _currentIndex > 0;
      case SaverPlayMode.repeatAll:
      case SaverPlayMode.shuffle:
        return _queue.length > 1;
    }
  }

  /// 手动“下一首”是否可用。
  ///
  /// - order / repeatOne：只按队列相邻前进，队尾不可用（repeatOne 仅自然播完时重播）；
  /// - repeatAll：队列多于一首时首尾环绕；
  /// - shuffle：队列多于一首时总是可用（随机选不同曲目）；
  /// - 单曲队列、空队列或 currentIndex 无效时均不可用。
  bool get hasNext {
    if (_currentIndex < 0 || _currentIndex >= _queue.length) return false;
    switch (_playMode) {
      case SaverPlayMode.order:
      case SaverPlayMode.repeatOne:
        return _currentIndex < _queue.length - 1;
      case SaverPlayMode.repeatAll:
      case SaverPlayMode.shuffle:
        return _queue.length > 1;
    }
  }
  bool get resolving => _resolving;

  /// 正在刷新地址/重建音源并从断点恢复。
  bool get recovering => _recovering;
  bool get playing => _playing;

  /// 播放中但正在等待缓冲（区别于暂停）。
  bool get buffering => _buffering;
  bool get completed => _completed;
  String? get error => _error;
  String? get qualityLabel => _qualityLabel;
  bool get isTrial => _isTrial;
  Duration get position => _position;
  Duration? get duration => _duration;
  bool get hasUrl => _url != null;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  static bool _isHighQuality(String? quality) {
    return quality == KugouQuality.viperTape ||
        quality == KugouQuality.hires ||
        quality == KugouQuality.lossless;
  }

  /// 降级顺序与原播放器一致：Hi-Res → 无损 → 高品。蝰蛇母带先回到 Hi-Res。
  static String? _downgradeTarget(String? currentQuality) {
    switch (currentQuality) {
      case KugouQuality.viperTape:
        return KugouQuality.hires;
      case KugouQuality.hires:
        return KugouQuality.lossless;
      case KugouQuality.lossless:
        return KugouQuality.high;
      default:
        return null;
    }
  }

  void _onPlayerState(PlayerState state) {
    if (_disposed) return;
    final done = state.processingState == ProcessingState.completed;
    final loading =
        state.processingState == ProcessingState.loading ||
        state.processingState == ProcessingState.buffering;
    final playing =
        state.playing && !done && !_recovering && !_resolving;
    final buffering =
        playing &&
        loading &&
        _sourceReady &&
        !_resolving &&
        !_recovering &&
        !_completed &&
        _url != null;
    final completionPending =
        done &&
        _sourceReady &&
        !_resolving &&
        !_recovering &&
        !_completed &&
        !_handlingCompletion;
    var changed = false;
    if (_playing != playing) {
      _playing = playing;
      changed = true;
    }
    if (_buffering != buffering) {
      _buffering = buffering;
      changed = true;
    }
    if (changed) _notify();
    if (completionPending) {
      unawaited(_handlePossibleCompletion());
    }
  }

  void _onPosition(Duration value) {
    if (_disposed || _recovering || _resolving) return;
    if (value < Duration.zero) return;
    if (_hasPositionFloor) {
      final floor = _positionFloor;
      if (value + const Duration(milliseconds: 500) < floor) return;
      _hasPositionFloor = false;
    }
    _position = value;
    _lastPlatformPosition = value;
    if (value > _furthestPosition) _furthestPosition = value;
    _notify();
  }

  void _onDuration(Duration? value) {
    if (_disposed || value == null || value <= Duration.zero) return;
    if (_duration == value) return;
    _duration = value;
    _notify();
  }

  void _onEngineError(PlayerException error) {
    if (_disposed ||
        !_sourceReady ||
        _resolving ||
        _recovering ||
        _handlingCompletion) {
      return;
    }
    // just_audio 0.10.x：加载被下一次 setUrl 抢占时发出的良性中断信号。
    if (error.code == 10000000) return;
    debugPrint(
      '[SaverPlayer] 播放错误 code=${error.code} http=${error.httpStatusCode} '
      'type=${error.androidExoType}',
    );
    _handleFailureAndRecover('player_error');
  }

  void _handleFailureAndRecover(String reason) {
    if (_disposed || _recovering || _resolving) return;
    if (_errorRecoveries >= tuning.maxErrorRecoveries) {
      _failPlayback('播放多次出错，已停止自动重试；请检查网络或刷新 VIP 凭证后重试');
      return;
    }
    _errorRecoveries++;
    unawaited(
      _recoverPlayback(
        reason: reason,
        resumeAt: _bestResumePosition(),
        refreshCredentials: true,
      ),
    );
  }

  /// USB 独占被关闭/拔线后，旧输出流可能已被原生断开；播放中立即重建音源，
  /// 暂停中则在下一次播放前重建，避免恢复后没有声音。
  void _handleOutputExclusiveDisabled() {
    if (_disposed || _url == null || _song == null) return;
    if (_resolving || _recovering) return;
    if (_playing) {
      _outputNeedsReload = false;
      unawaited(
        _recoverPlayback(
          reason: 'usb_exclusive_disabled',
          resumeAt: _bestResumePosition(),
        ),
      );
      return;
    }
    _outputNeedsReload = true;
  }

  void _prepareEngineMetadata(Song song) {
    final engine = _engine;
    if (engine is! SaverMetadataAudioEngine) return;
    engine.setNextSourceMetadata(<String, dynamic>{
      'id': song.id,
      'title': song.displayName,
      'artist': song.artist,
      'album': song.album,
      if ((song.artworkUri ?? '').trim().isNotEmpty)
        'artUri': song.artworkUri!.trim(),
    });
  }

  Future<void> _reloadSourceAfterOutputLoss() async {
    final url = _url;
    if (url == null || _disposed) return;
    final operation = _operation;
    final resumeAt = _position;
    try {
      final song = _song;
      if (song != null) _prepareEngineMetadata(song);
      final loaded = await _engine.setUrl(url, initialPosition: resumeAt);
      if (operation != _operation || _disposed) return;
      if (loaded != null && loaded > Duration.zero) _duration = loaded;
      _outputNeedsReload = false;
      _hasPositionFloor = resumeAt > Duration.zero;
      _positionFloor = resumeAt;
      _notify();
    } catch (e) {
      if (operation != _operation || _disposed) return;
      debugPrint('[SaverPlayer] 输出模式切换后恢复音源失败: $e');
      _failPlayback('输出模式切换后恢复播放失败，请重试');
    }
  }

  /// 输出方案切换（用户开启/关闭独占或切换 Direct PCM）后由协调器回调，
  /// 重建当前音源；播放中从当前位置续播，暂停中只重载不自动播放。
  Future<void> rebuildOutputForModeChange() async {
    if (_disposed || _url == null || _song == null) return;
    if (_resolving || _recovering) return;
    if (_playing) {
      await _recoverPlayback(
        reason: 'output_mode_changed',
        resumeAt: _bestResumePosition(),
      );
      return;
    }
    await _reloadSourceAfterOutputLoss();
  }

  Future<void> _startPlayback(int operation) async {
    final token = ++_playToken;
    try {
      await _engine.play();
    } catch (e) {
      if (_disposed ||
          token != _playToken ||
          operation != _operation ||
          _recovering ||
          _resolving ||
          !_sourceReady) {
        return;
      }
      debugPrint('[SaverPlayer] play() 异常: $e');
      _handleFailureAndRecover('play_future_error');
    }
  }

  /// 获取播放地址；登录账号遇到试听片段或空结果时刷新一次会话后重试。
  Future<KugouPlayUrl?> _resolveForPlayback(
    Song song, {
    String? preferredOverride,
    bool refreshFirst = false,
  }) async {
    final gateway = _gateway;
    var refreshed = false;
    if (gateway.isLoggedIn && (refreshFirst || !gateway.hasVipToken)) {
      refreshed = true;
      await gateway.refreshSession();
    }
    String requestedQuality() {
      if (gateway.isLoggedIn && gateway.hasVipToken) {
        return preferredOverride ?? KugouQuality.viperTape;
      }
      return KugouQuality.standard;
    }

    var result = await gateway.resolve(song, quality: requestedQuality());
    if (gateway.isLoggedIn && !refreshed && (result == null || result.isTrial)) {
      refreshed = true;
      await gateway.refreshSession();
      result = await gateway.resolve(song, quality: requestedQuality());
    }
    return result;
  }

  String _resolutionFailureMessage(KugouPlayUrl? result) {
    if (result != null && result.isTrial) {
      return '仅取得试听片段：VIP 凭证可能已失效，或当前账号暂无该歌曲的完整音质权益。请在账号菜单刷新 VIP 凭证后重试';
    }
    if (_gateway.hasVipToken) {
      return '没有取得完整音频地址，请检查网络或账号状态后重试';
    }
    if (_gateway.isLoggedIn) {
      return '没有取得播放地址，请先刷新或重新登录以恢复 VIP 凭证后重试';
    }
    return '没有取得播放地址。若该歌曲需要 VIP，请先登录后再试';
  }

  /// 单曲播放入口（也用于测试单首场景）：队列重置为仅当前歌曲。
  ///
  /// 保留当前播放模式（默认 order 下播完即停止，与原行为一致）。
  Future<void> playSong(Song song) async {
    _queue
      ..clear()
      ..add(song);
    _shuffleHistory.clear();
    _currentIndex = 0;
    await _loadAndPlay(song);
  }

  /// 从列表点歌：以可见列表为播放队列，支持上一首/下一首与播完自动进阶。
  ///
  /// 队列按 id 去重、index 自动校正；保留当前 [playMode]，并清空随机播放历史。
  Future<void> playFromQueue(List<Song> songs, int index) async {
    final normalized = <Song>[];
    final seen = <String>{};
    for (final song in songs) {
      if (song.id.isEmpty || !seen.add(song.id)) continue;
      normalized.add(song);
    }
    if (normalized.isEmpty) return;
    var target = index;
    if (target < 0) target = 0;
    if (target >= normalized.length) target = normalized.length - 1;
    _queue
      ..clear()
      ..addAll(normalized);
    _shuffleHistory.clear();
    _currentIndex = target;
    _notify();
    await _loadAndPlay(_queue[target]);
  }

  /// 直接切换并播放队列中的指定条目（播放列表点选）。
  Future<void> playAt(int index) async {
    if (_disposed || index < 0 || index >= _queue.length) return;
    if (_playMode == SaverPlayMode.shuffle &&
        index != _currentIndex &&
        _currentIndex >= 0 &&
        _currentIndex < _queue.length) {
      // 随机模式下点选也算一次主动切歌，记录来源便于 previous 回退。
      _shuffleHistory.add(_queue[_currentIndex].id);
    }
    _currentIndex = index;
    await _loadAndPlay(_queue[index]);
  }

  /// 按 order → repeatAll → repeatOne → shuffle → order 循环切换播放模式。
  ///
  /// 只改变当前模式并通知监听者，不打断正在播放的歌曲；进入/离开随机模式时
  /// 清空随机历史。当前歌曲始终保留在 [currentIndex]。
  Future<void> cyclePlayMode() {
    final values = SaverPlayMode.values;
    final next = values[(values.indexOf(_playMode) + 1) % values.length];
    return setPlayMode(next);
  }

  /// 设置播放模式并通知监听者；切换到相同模式为 no-op（不通知）。
  ///
  /// 进入随机模式时保留当前歌曲，后续选曲随机且不与当前重复；随机历史在
  /// 模式变化时清空。dispose 后调用不会修改状态。
  Future<void> setPlayMode(SaverPlayMode mode) {
    if (_disposed || _playMode == mode) return Future<void>.value();
    _playMode = mode;
    _shuffleHistory.clear();
    _notify();
    return Future<void>.value();
  }

  /// 手动下一首：order/repeatOne 只按队列相邻前进，repeatAll 队尾环绕到队首，
  /// shuffle 随机切到与当前不同的曲目并记录历史；不可用时安全 no-op。
  Future<void> next() async {
    if (_disposed || !hasNext) return;
    if (_playMode == SaverPlayMode.shuffle) {
      final nextIndex = _pickRandomOtherIndex();
      if (nextIndex == null) return;
      _rememberCurrentForShuffle();
      _currentIndex = nextIndex;
      await _loadAndPlay(_queue[nextIndex]);
      return;
    }
    final length = _queue.length;
    final nextIndex = _playMode == SaverPlayMode.repeatAll
        ? (_currentIndex + 1) % length
        : _currentIndex + 1;
    _currentIndex = nextIndex;
    await _loadAndPlay(_queue[nextIndex]);
  }

  /// 手动上一首：order/repeatOne 只按队列相邻回退，repeatAll 队首环绕到队尾，
  /// shuffle 优先回退到历史中的上一首、没有历史时随机切到不同曲目；不可用时安全 no-op。
  Future<void> previous() async {
    if (_disposed || !hasPrevious) return;
    if (_playMode == SaverPlayMode.shuffle) {
      final historyIndex = _popShuffleHistoryIndex();
      if (historyIndex != null) {
        _currentIndex = historyIndex;
        await _loadAndPlay(_queue[historyIndex]);
        return;
      }
      final fallback = _pickRandomOtherIndex();
      if (fallback == null) return;
      _rememberCurrentForShuffle();
      _currentIndex = fallback;
      await _loadAndPlay(_queue[fallback]);
      return;
    }
    final length = _queue.length;
    final previousIndex = _playMode == SaverPlayMode.repeatAll
        ? (_currentIndex - 1 + length) % length
        : _currentIndex - 1;
    _currentIndex = previousIndex;
    await _loadAndPlay(_queue[previousIndex]);
  }

  /// 删除队列中的第 [index] 项；无效下标直接忽略，不抛异常。
  ///
  /// - 删除非当前项：只修正 [currentIndex] 与随机历史，不打断当前播放；
  /// - 删除当前项且队列仍非空：选中原位置的下一首（删的是末尾则选新的末尾，
  ///   即原来的上一首）并加载播放；即使删除前处于暂停，也会自动开始播放替换曲目；
  /// - 删除当前项后队列为空：停止并清空播放状态（等价 [stop]），保留 [playMode]。
  Future<void> removeAt(int index) async {
    if (_disposed) return;
    if (index < 0 || index >= _queue.length) return;
    final removed = _queue.removeAt(index);
    // 被删除的歌曲不可能再被随机回退到，清掉它在历史中的所有记录。
    _shuffleHistory.removeWhere((id) => id == removed.id);
    if (index == _currentIndex) {
      if (_queue.isEmpty) {
        await stop();
        return;
      }
      final replacement = index < _queue.length ? index : _queue.length - 1;
      _currentIndex = replacement;
      await _loadAndPlay(_queue[replacement]);
      return;
    }
    if (_currentIndex > index) _currentIndex--;
    _notify();
  }

  /// 按歌曲 id 删除队列项；id 不在队列中时安全 no-op。
  Future<void> removeSong(String id) async {
    final index = _queue.indexWhere((song) => song.id == id);
    if (index < 0) return;
    await removeAt(index);
  }

  /// 将队列中 [from] 位置的歌曲移动到最终位置 [to]，不打断当前播放。
  ///
  /// [currentIndex] 始终跟随当前歌曲移动（当前歌曲身份不变），
  /// [from]/[to] 越界或相同时为安全 no-op（不通知监听者）。
  Future<void> move(int from, int to) {
    if (_disposed) return Future<void>.value();
    final length = _queue.length;
    if (from < 0 || from >= length || to < 0 || to >= length || from == to) {
      return Future<void>.value();
    }
    final song = _queue.removeAt(from);
    _queue.insert(to, song);
    var current = _currentIndex;
    if (current == from) {
      current = to;
    } else if (current >= 0) {
      // 先按移除 from 修正，再按插入 to 修正。
      if (from < current) current--;
      if (to <= current) current++;
    }
    _currentIndex = current;
    _notify();
    return Future<void>.value();
  }

  /// [move] 的别名，便于 UI 直接作为回调使用。
  Future<void> moveQueueItem(int from, int to) => move(from, to);

  /// 停止播放并清空队列（[stop] 的别名）；保留当前 [playMode]。
  Future<void> clearQueue() {
    if (_disposed) return Future<void>.value();
    return stop();
  }

  /// 把当前歌曲记入随机历史，供后续 [previous] 回退。
  void _rememberCurrentForShuffle() {
    final index = _currentIndex;
    if (index >= 0 && index < _queue.length) {
      _shuffleHistory.add(_queue[index].id);
    }
  }

  /// 随机选一个除当前曲目以外的队列下标；队列不足两首或当前下标无效时返回 null。
  ///
  /// 在 `length - 1` 个候选中均匀抽取，再把落在当前下标及之后的候选后移一位，
  /// 因此结果一定不等于 [currentIndex]。
  int? _pickRandomOtherIndex() {
    final length = _queue.length;
    final current = _currentIndex;
    if (length <= 1 || current < 0 || current >= length) return null;
    var candidate = _random.nextInt(length - 1);
    if (candidate >= current) candidate++;
    return candidate;
  }

  /// 弹出最近一首仍在队列中且不同于当前曲目的历史歌曲下标。
  int? _popShuffleHistoryIndex() {
    while (_shuffleHistory.isNotEmpty) {
      final id = _shuffleHistory.removeLast();
      final index = _queue.indexWhere((song) => song.id == id);
      if (index < 0 || index == _currentIndex) continue;
      return index;
    }
    return null;
  }

  /// 解析播放地址并开始播放。新点歌会使上一个在途解析/恢复结果自动失效。
  Future<void> _loadAndPlay(Song song) async {
    final operation = ++_operation;
    _cancelWatchdog();
    _sourceReady = false;
    _resolving = false;
    _recovering = false;
    _playing = false;
    _buffering = false;
    _completed = false;
    _handlingCompletion = false;
    _hasPositionFloor = false;
    _error = null;
    try {
      await _engine.stop();
    } catch (e) {
      debugPrint('[SaverPlayer] stop 旧音源失败: $e');
    }
    if (operation != _operation || _disposed) return;
    _song = song;
    _url = null;
    _qualityLabel = null;
    _resolvedQuality = null;
    _preferredQuality = null;
    _isTrial = false;
    _resolving = true;
    _position = Duration.zero;
    _furthestPosition = Duration.zero;
    _lastPlatformPosition = Duration.zero;
    _samplePosition = Duration.zero;
    _slowWindows = 0;
    _abnormalRetries = 0;
    _errorRecoveries = 0;
    _stallRetries = 0;
    _downgradeAttempts = 0;
    _outputNeedsReload = false;
    _playToken++;
    _duration = song.duration > Duration.zero ? song.duration : null;
    _notify();

    try {
      final resolved = await _resolveForPlayback(song);
      if (operation != _operation || _disposed) return;
      if (resolved == null || resolved.url.isEmpty) {
        _failPlayback(_resolutionFailureMessage(resolved));
        return;
      }
      // 登录账号（尤其是 VIP）不接受试听片段冒充完整播放。
      if (resolved.isTrial && _gateway.isLoggedIn) {
        debugPrint(
          '[SaverPlayer] 已登录账号仍只解析到试听片段，拒绝播放 '
          'hasVip=${_gateway.hasVipToken} quality=${resolved.quality}',
        );
        _failPlayback(_resolutionFailureMessage(resolved));
        return;
      }
      _prepareEngineMetadata(song);
      final loadedDuration = await _engine.setUrl(resolved.url);
      if (operation != _operation || _disposed) return;
      _url = resolved.url;
      _resolvedQuality = resolved.quality;
      _preferredQuality = resolved.quality;
      _qualityLabel = KugouQuality.labelOf(resolved.quality);
      _isTrial = resolved.isTrial;
      _resolving = false;
      _sourceReady = true;
      _recovering = false;
      _outputNeedsReload = false;
      _completed = false;
      _error = null;
      if (loadedDuration != null && loadedDuration > Duration.zero) {
        _duration = loadedDuration;
      }
      _position = Duration.zero;
      _furthestPosition = Duration.zero;
      _lastPlatformPosition = Duration.zero;
      _samplePosition = Duration.zero;
      _armGrace();
      _restartWatchdog();
      _playing = true;
      _notify();
      debugPrint(
        '[SaverPlayer] 开始播放 quality=${resolved.quality} '
        'trial=${resolved.isTrial} duration=${_duration?.inMilliseconds}ms',
      );
      // just_audio 的 play() 会在整首歌结束后才完成，这里不能阻塞控制器。
      unawaited(_startPlayback(operation));
    } catch (e) {
      if (operation != _operation || _disposed) return;
      debugPrint('[SaverPlayer] 播放失败: $e');
      _failPlayback('播放失败，请检查网络后重试');
    }
  }

  void _cancelWatchdog() {
    _watchdog?.cancel();
    _watchdog = null;
  }

  void _restartWatchdog() {
    _cancelWatchdog();
    if (_disposed) return;
    _watchdog = Timer.periodic(tuning.watchdogInterval, (_) {
      _onWatchdogTick();
    });
  }

  void _armGrace() {
    _graceTicksRemaining = _isHighQuality(_resolvedQuality)
        ? tuning.highQualityGraceTicks
        : tuning.defaultGraceTicks;
  }

  void _resetRateSample(Duration position) {
    _samplePosition = position;
    _slowWindows = 0;
  }

  /// 周期性读取平台真实位置（不依赖可能在卡顿时停发的 positionStream）。
  void _onWatchdogTick() {
    if (_disposed) return;
    final active =
        _sourceReady &&
        _url != null &&
        _playing &&
        !_resolving &&
        !_recovering &&
        !_completed &&
        _error == null &&
        !_handlingCompletion;
    if (!active) {
      _resetRateSample(_engine.position);
      return;
    }
    final platformPosition = _engine.position;
    final bufferedPosition = _engine.bufferedPosition;
    _lastPlatformPosition = platformPosition;
    if (platformPosition > _furthestPosition) {
      _furthestPosition = platformPosition;
    }
    if (!_recovering && platformPosition > _position) {
      _position = platformPosition;
      _notify();
    }
    if (_graceTicksRemaining > 0) {
      _graceTicksRemaining--;
      _resetRateSample(platformPosition);
      return;
    }
    final advanced = platformPosition - _samplePosition;
    final headroom = bufferedPosition > platformPosition
        ? bufferedPosition - platformPosition
        : Duration.zero;
    final decision = classifyCdnStallWindow(
      advanced: advanced,
      elapsed: tuning.watchdogInterval,
      bufferedHeadroom: headroom,
      minimumBufferedHeadroom: tuning.minimumBufferedHeadroom,
      minimumPlaybackRate: tuning.minimumPlaybackRate,
    );
    _samplePosition = platformPosition;
    switch (decision) {
      case CdnStallWindowDecision.sufficientProgress:
        _slowWindows = 0;
        // 恢复后稳定前进一段，重置错误恢复预算，避免长歌曲多次偶发错误耗尽。
        if (_errorRecoveries > 0 && advanced > Duration.zero) {
          _errorRecoveries = 0;
        }
        return;
      case CdnStallWindowDecision.waitForBufferedAudio:
        _slowWindows = 0;
        return;
      case CdnStallWindowDecision.refreshSource:
        _slowWindows++;
        if (_slowWindows < tuning.slowWindowsBeforeRecovery) return;
        _slowWindows = 0;
        debugPrint(
          '[SaverPlayer] 检测到播放停滞 advanced=${advanced.inMilliseconds}ms '
          'headroom=${headroom.inMilliseconds}ms pos=${platformPosition.inMilliseconds}ms '
          'quality=$_resolvedQuality',
        );
        unawaited(_handleCdnStall(platformPosition));
        return;
    }
  }

  Duration _bestResumePosition() {
    var best = _position;
    final platform = _engine.position;
    if (platform > best) best = platform;
    if (_lastPlatformPosition > best) best = _lastPlatformPosition;
    if (_furthestPosition > best) best = _furthestPosition;
    if (best < Duration.zero) return Duration.zero;
    final total = _song?.duration ?? Duration.zero;
    if (total > Duration.zero && best > total) return total;
    return best;
  }

  Future<void> _handleCdnStall(Duration platformPosition) async {
    if (_disposed || _recovering || _resolving || !_sourceReady) return;
    final resumeAt = _bestResumePosition() > platformPosition
        ? _bestResumePosition()
        : platformPosition;
    _stallRetries++;
    if (_stallRetries > tuning.maxStallRetries) {
      final target = _downgradeTarget(_resolvedQuality);
      if (target == null || _downgradeAttempts >= 3) {
        _failPlayback('播放持续卡顿，已多次尝试恢复仍未成功；请检查网络后重试');
        return;
      }
      _downgradeAttempts++;
      final ok = await _recoverPlayback(
        reason: 'stall_downgrade',
        resumeAt: resumeAt,
        preferredOverride: target,
        refreshCredentials: true,
      );
      if (ok) _stallRetries = 0;
      return;
    }
    await _recoverPlayback(
      reason: 'cdn_stall',
      resumeAt: resumeAt,
      refreshCredentials: false,
    );
  }

  Future<bool> _recoverPlayback({
    required String reason,
    required Duration resumeAt,
    String? preferredOverride,
    bool refreshCredentials = false,
  }) async {
    if (_disposed || _recovering || _resolving) return false;
    final song = _song;
    if (song == null) return false;
    final operation = _operation;
    _recovering = true;
    _sourceReady = false;
    _playing = false;
    _buffering = false;
    _error = null;
    _completed = false;
    _hasPositionFloor = false;
    _cancelWatchdog();
    _notify();
    try {
      final resolved = await _resolveForPlayback(
        song,
        preferredOverride: preferredOverride ?? _preferredQuality,
        refreshFirst: refreshCredentials,
      );
      if (operation != _operation || _disposed) return false;
      if (resolved == null || resolved.url.isEmpty) {
        _failPlayback(_resolutionFailureMessage(resolved));
        return false;
      }
      if (resolved.isTrial && _gateway.isLoggedIn) {
        _failPlayback(_resolutionFailureMessage(resolved));
        return false;
      }
      final target = resumeAt > Duration.zero ? resumeAt : null;
      _prepareEngineMetadata(song);
      final loadedDuration = await _engine.setUrl(
        resolved.url,
        initialPosition: target,
      );
      if (operation != _operation || _disposed) return false;
      _url = resolved.url;
      _resolvedQuality = resolved.quality;
      _preferredQuality = resolved.quality;
      _qualityLabel = KugouQuality.labelOf(resolved.quality);
      _isTrial = resolved.isTrial;
      _sourceReady = true;
      _recovering = false;
      _outputNeedsReload = false;
      _completed = false;
      _error = null;
      if (loadedDuration != null && loadedDuration > Duration.zero) {
        _duration = loadedDuration;
      }
      _position = resumeAt;
      _furthestPosition = resumeAt;
      _lastPlatformPosition = resumeAt;
      _samplePosition = resumeAt;
      _slowWindows = 0;
      _hasPositionFloor = resumeAt > Duration.zero;
      _positionFloor = resumeAt;
      _armGrace();
      _restartWatchdog();
      _playing = true;
      _notify();
      debugPrint(
        '[SaverPlayer] 恢复播放 reason=$reason quality=${resolved.quality} '
        'resumeAt=${resumeAt.inMilliseconds}ms',
      );
      unawaited(_startPlayback(operation));
      return true;
    } catch (e) {
      if (operation == _operation && !_disposed) {
        debugPrint('[SaverPlayer] 恢复播放失败 reason=$reason: $e');
        _failPlayback('播放中断后恢复失败，请检查网络后重试');
      }
      return false;
    }
  }

  /// 自然播完后从 0 重播当前已解析且就绪的音源，不重新请求播放地址。
  ///
  /// 供单曲循环、单曲队列的列表循环/随机播放使用。优先 `seek(0)` 复用当前音源
  /// 并继续播放；只有定位失败或音源状态已被并发操作清空时才退回 [_loadAndPlay]。
  /// 重播前重置位置采样、异常续播/错误恢复预算与宽限窗口，避免曲尾旧位置被误判为
  /// 提前中断；旧 `play()` 的迟到异常通过 `_playToken` 失效。
  Future<void> _replayCurrentFromStart() async {
    final song = _song;
    if (_disposed || song == null) return;
    if (_url == null || !_sourceReady) {
      await _loadAndPlay(song);
      return;
    }
    final operation = _operation;
    // 上一轮 play() 的迟到异常不应影响新的播放轮次。
    _playToken++;
    _completed = false;
    _playing = false;
    _buffering = false;
    _error = null;
    _hasPositionFloor = false;
    _position = Duration.zero;
    _furthestPosition = Duration.zero;
    _lastPlatformPosition = Duration.zero;
    _samplePosition = Duration.zero;
    _slowWindows = 0;
    _abnormalRetries = 0;
    _errorRecoveries = 0;
    _stallRetries = 0;
    _notify();
    try {
      await _engine.seek(Duration.zero);
    } catch (e) {
      if (operation != _operation || _disposed) return;
      debugPrint('[SaverPlayer] 重播定位失败，重新加载当前歌曲: $e');
      await _loadAndPlay(song);
      return;
    }
    if (operation != _operation || _disposed) return;
    // seek 期间可能有迟到的位置事件，完成后统一从 0 开始新一轮采样与看门狗。
    _position = Duration.zero;
    _furthestPosition = Duration.zero;
    _lastPlatformPosition = Duration.zero;
    _samplePosition = Duration.zero;
    _slowWindows = 0;
    _hasPositionFloor = false;
    _armGrace();
    _restartWatchdog();
    _playing = true;
    _notify();
    unawaited(_startPlayback(operation));
  }

  Future<void> _handlePossibleCompletion() async {
    if (_disposed || _handlingCompletion || _sourceReady == false) return;
    _handlingCompletion = true;
    try {
      final song = _song;
      if (song == null) return;
      final expected = song.duration > Duration.zero
          ? song.duration
          : (_duration ?? Duration.zero);
      final platformPosition = _engine.position;
      var observed = _position;
      if (platformPosition > observed) observed = platformPosition;
      if (_lastPlatformPosition > observed) observed = _lastPlatformPosition;
      if (_furthestPosition > observed) observed = _furthestPosition;
      // 试听片段是未登录账号的官方预览，播完按正常结束呈现（仍明确标注试听）。
      final natural =
          _isTrial ||
          expected <= Duration.zero ||
          observed >= expected * 0.8;
      if (natural) {
        final mode = _playMode;
        if (mode == SaverPlayMode.repeatOne) {
          // 单曲循环：复用已解析音源从 0 重播，不重新解析，也不进入异常续播。
          await _replayCurrentFromStart();
          return;
        }
        if (mode == SaverPlayMode.shuffle) {
          final nextIndex = _pickRandomOtherIndex();
          if (nextIndex != null) {
            _rememberCurrentForShuffle();
            _currentIndex = nextIndex;
            _completed = false;
            await _loadAndPlay(_queue[nextIndex]);
            return;
          }
          // 随机模式下队列只有当前一首（或下标无效）：从头重播当前，不重复解析。
          await _replayCurrentFromStart();
          return;
        }
        final length = _queue.length;
        final current = _currentIndex;
        final indexValid = current >= 0 && current < length;
        int? nextIndex;
        if (mode == SaverPlayMode.repeatAll) {
          if (indexValid) {
            if (length > 1) {
              nextIndex = (current + 1) % length;
            } else {
              // 列表循环但队列只有一首：等价单曲循环，复用音源从头重播。
              await _replayCurrentFromStart();
              return;
            }
          }
        } else if (mode == SaverPlayMode.order) {
          if (indexValid && current + 1 < length) {
            nextIndex = current + 1;
          }
        }
        if (nextIndex != null) {
          _currentIndex = nextIndex;
          _completed = false;
          await _loadAndPlay(_queue[nextIndex]);
          return;
        }
        // order 模式播完最后一首：保持既有“播放结束”状态，等待用户重新播放或切歌。
        _completed = true;
        _playing = false;
        _buffering = false;
        _position = _duration != null && _duration! > observed
            ? _duration!
            : observed;
        _hasPositionFloor = false;
        _cancelWatchdog();
        _notify();
        return;
      }
      _abnormalRetries++;
      debugPrint(
        '[SaverPlayer] 在线播放提前结束 observed=${observed.inMilliseconds}ms '
        'expected=${expected.inMilliseconds}ms retry=$_abnormalRetries',
      );
      if (_abnormalRetries > tuning.maxAbnormalRetries) {
        _failPlayback('播放多次提前中断，已停止自动重试；请检查网络、账号 VIP 状态后重试');
        return;
      }
      _sourceReady = false;
      await _recoverPlayback(
        reason: 'abnormal_end',
        resumeAt: observed,
        refreshCredentials: true,
      );
    } finally {
      _handlingCompletion = false;
    }
  }

  void _failPlayback(String message) {
    _cancelWatchdog();
    _resolving = false;
    _recovering = false;
    _playing = false;
    _buffering = false;
    _completed = false;
    _sourceReady = false;
    _url = null;
    _error = message;
    _hasPositionFloor = false;
    _notify();
  }

  Future<void> togglePlayback() async {
    if (_resolving || _recovering) return;
    if (_error != null) {
      await retry();
      return;
    }
    if (_url == null) return;
    if (_outputNeedsReload) {
      await _reloadSourceAfterOutputLoss();
      if (_disposed || _error != null) return;
    }
    if (_playing) {
      _playing = false;
      _buffering = false;
      _notify();
      try {
        await _engine.pause();
      } catch (e) {
        debugPrint('[SaverPlayer] 暂停失败: $e');
      }
      return;
    }
    if (_completed) {
      try {
        await _engine.seek(Duration.zero);
      } catch (e) {
        debugPrint('[SaverPlayer] 重播定位失败: $e');
      }
      _completed = false;
      _position = Duration.zero;
      _furthestPosition = Duration.zero;
      _lastPlatformPosition = Duration.zero;
      _samplePosition = Duration.zero;
      _abnormalRetries = 0;
      _errorRecoveries = 0;
      _stallRetries = 0;
      _downgradeAttempts = 0;
      _slowWindows = 0;
      _hasPositionFloor = true;
      _positionFloor = Duration.zero;
      _armGrace();
      _restartWatchdog();
      _notify();
    }
    unawaited(_startPlayback(_operation));
  }

  Future<void> seek(Duration target) async {
    if (_url == null || _resolving || _recovering || _error != null) return;
    var clamped = target;
    final total = _duration;
    if (clamped < Duration.zero) clamped = Duration.zero;
    if (total != null && clamped > total) clamped = total;
    _position = clamped;
    _furthestPosition = clamped;
    _lastPlatformPosition = clamped;
    _samplePosition = clamped;
    _slowWindows = 0;
    _completed = false;
    _hasPositionFloor = true;
    _positionFloor = clamped;
    _armGrace();
    _notify();
    try {
      await _engine.seek(clamped);
    } catch (e) {
      debugPrint('[SaverPlayer] 跳转失败: $e');
    }
  }

  Future<void> retry() async {
    final song = _song;
    if (song == null) return;
    await _loadAndPlay(song);
  }

  /// 停止播放并清空底部播放条与队列；清空随机历史，但保留当前 [playMode]。
  Future<void> stop() async {
    _operation++;
    _cancelWatchdog();
    _sourceReady = false;
    _resolving = false;
    _recovering = false;
    _playing = false;
    _buffering = false;
    _completed = false;
    _handlingCompletion = false;
    _hasPositionFloor = false;
    _outputNeedsReload = false;
    try {
      await _engine.stop();
    } catch (e) {
      debugPrint('[SaverPlayer] 停止失败: $e');
    }
    if (_disposed) return;
    _song = null;
    _queue.clear();
    _shuffleHistory.clear();
    _currentIndex = -1;
    _url = null;
    _qualityLabel = null;
    _resolvedQuality = null;
    _preferredQuality = null;
    _isTrial = false;
    _error = null;
    _position = Duration.zero;
    _duration = null;
    _furthestPosition = Duration.zero;
    _lastPlatformPosition = Duration.zero;
    _abnormalRetries = 0;
    _errorRecoveries = 0;
    _stallRetries = 0;
    _downgradeAttempts = 0;
    _playToken++;
    _slowWindows = 0;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _outputMode?.onExclusiveDisabled = null;
    _operation++;
    _playToken++;
    _cancelWatchdog();
    unawaited(_stateSub.cancel());
    unawaited(_positionSub.cancel());
    unawaited(_durationSub.cancel());
    unawaited(_errorSub.cancel());
    unawaited(_engine.dispose());
    super.dispose();
  }
}
