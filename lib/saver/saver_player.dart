import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../data/models/song.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_models.dart';

/// 极简单曲播放器：同一时间只播放一首歌，只保留播放/暂停、进度拖动、停止与重试。
class SaverPlayerController extends ChangeNotifier {
  SaverPlayerController({KugouApiClient? api}) : _api = api ?? KugouApiClient() {
    _stateSub = _player.playerStateStream.listen(_onPlayerState);
    _positionSub = _player.positionStream.listen(_onPosition);
    _durationSub = _player.durationStream.listen(_onDuration);
  }

  final KugouApiClient _api;
  final AudioPlayer _player = AudioPlayer();
  late final StreamSubscription<PlayerState> _stateSub;
  late final StreamSubscription<Duration> _positionSub;
  late final StreamSubscription<Duration?> _durationSub;

  Song? _song;
  String? _url;
  String? _qualityLabel;
  bool _isTrial = false;
  bool _resolving = false;
  bool _playing = false;
  bool _completed = false;
  String? _error;
  Duration _position = Duration.zero;
  Duration? _duration;
  int _operation = 0;
  bool _disposed = false;

  Song? get currentSong => _song;
  bool get resolving => _resolving;
  bool get playing => _playing;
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

  void _onPlayerState(PlayerState state) {
    final done = state.processingState == ProcessingState.completed;
    final playing = state.playing && !done;
    if (_completed == done && _playing == playing) return;
    _completed = done;
    _playing = playing;
    if (done) _position = _duration ?? _position;
    _notify();
  }

  void _onPosition(Duration value) {
    if (_disposed) return;
    _position = value;
    _notify();
  }

  void _onDuration(Duration? value) {
    if (_disposed || value == null) return;
    _duration = value;
    _notify();
  }

  /// 解析播放地址并开始播放。新点歌会使上一个在途解析结果自动失效。
  Future<void> playSong(Song song) async {
    final operation = ++_operation;
    await _player.stop();
    if (operation != _operation || _disposed) return;
    _song = song;
    _url = null;
    _qualityLabel = null;
    _isTrial = false;
    _resolving = true;
    _playing = false;
    _completed = false;
    _error = null;
    _position = Duration.zero;
    _duration = song.duration > Duration.zero ? song.duration : null;
    _notify();

    try {
      final quality = _api.hasVipToken
          ? KugouQuality.viperTape
          : KugouQuality.standard;
      final resolved = await _api.getSongUrlWithFallback(
        song.id,
        quality: quality,
        albumId: song.albumId,
        albumAudioId: song.albumAudioId,
        totalTimeout: const Duration(seconds: 45),
      );
      if (operation != _operation || _disposed) return;
      if (resolved == null || resolved.url.isEmpty) {
        _resolving = false;
        _error = _api.hasVipToken
            ? '没有取得可播放的音频地址，请检查网络或账号状态'
            : '没有取得播放地址。若该歌曲需要 VIP，请先登录后再试';
        _notify();
        return;
      }
      _url = resolved.url;
      _qualityLabel = KugouQuality.labelOf(resolved.quality);
      _isTrial = resolved.isTrial;
      final loadedDuration = await _player.setUrl(resolved.url);
      if (operation != _operation || _disposed) return;
      _resolving = false;
      if (loadedDuration != null && loadedDuration > Duration.zero) {
        _duration = loadedDuration;
      }
      _notify();
      // just_audio 的 play() 会在整首歌结束后才完成，这里不能阻塞控制器。
      unawaited(_player.play());
    } catch (e) {
      if (operation != _operation || _disposed) return;
      debugPrint('[SaverPlayer] 播放失败: $e');
      _resolving = false;
      _playing = false;
      _error = '播放失败，请检查网络后重试';
      _notify();
    }
  }

  Future<void> togglePlayback() async {
    if (_url == null || _resolving) return;
    if (_playing) {
      await _player.pause();
      return;
    }
    if (_completed) {
      await _player.seek(Duration.zero);
      _completed = false;
      _position = Duration.zero;
      _notify();
    }
    unawaited(_player.play());
  }

  Future<void> seek(Duration target) async {
    if (_url == null || _resolving) return;
    var clamped = target;
    final total = _duration;
    if (clamped < Duration.zero) clamped = Duration.zero;
    if (total != null && clamped > total) clamped = total;
    _position = clamped;
    _completed = false;
    _notify();
    try {
      await _player.seek(clamped);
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
    await _player.stop();
    if (_disposed) return;
    _song = null;
    _url = null;
    _qualityLabel = null;
    _isTrial = false;
    _resolving = false;
    _playing = false;
    _completed = false;
    _error = null;
    _position = Duration.zero;
    _duration = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_stateSub.cancel());
    unawaited(_positionSub.cancel());
    unawaited(_durationSub.cancel());
    unawaited(_player.dispose());
    super.dispose();
  }
}
