import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../data/models/song.dart';
import '../providers/playback_stall_policy.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_models.dart';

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

class _JustAudioSaverEngine implements SaverAudioEngine {
  final AudioPlayer _player = AudioPlayer();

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
    return _player.setUrl(url, initialPosition: initialPosition);
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> dispose() => _player.dispose();
}

/// 保存器播放控制器：单曲播放，但对在线流提供与完整播放器同口径的基础可靠性：
///
/// - 登录账号只接受完整音源：缺失 VIP 凭证或只返回试听片段时先刷新会话重试，
///   仍不完整则明确报错，不把几十秒试听当成正常播放；
/// - 在线歌曲不足曲长 80% 就 `completed` 时重新解析地址，从断开位置续播；
/// - 平台错误/`play()` 异常自动刷新地址并从断点恢复；
/// - 位置看门狗按原播放器的速率+缓冲策略识别 CDN 限速，刷新 URL 续播，
///   同一音质多次失败后自动降低一档音质。
class SaverPlayerController extends ChangeNotifier {
  SaverPlayerController({
    KugouApiClient? api,
    SaverAudioEngine? engine,
    SaverPlaybackGateway? gateway,
    this.tuning = const SaverPlaybackTuning(),
  }) : _gateway =
           gateway ??
           _ApiSaverPlaybackGateway(api ?? KugouApiClient()),
       _engine = engine ?? _JustAudioSaverEngine() {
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

  late final StreamSubscription<PlayerState> _stateSub;
  late final StreamSubscription<Duration> _positionSub;
  late final StreamSubscription<Duration?> _durationSub;
  late final StreamSubscription<PlayerException> _errorSub;
  Timer? _watchdog;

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

  /// 解析播放地址并开始播放。新点歌会使上一个在途解析/恢复结果自动失效。
  Future<void> playSong(Song song) async {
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
    await playSong(song);
  }

  /// 停止播放并清空底部播放条。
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
    try {
      await _engine.stop();
    } catch (e) {
      debugPrint('[SaverPlayer] 停止失败: $e');
    }
    if (_disposed) return;
    _song = null;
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
