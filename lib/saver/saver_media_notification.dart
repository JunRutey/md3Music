import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/services/media_notification_service.dart';
import '../data/models/song.dart';
import 'saver_favorites.dart';
import 'saver_player.dart';
import 'saver_song_artwork.dart';

/// 推送给系统媒体通知/MediaSession 的保存器快照。
///
/// 字段与 [MediaNotificationService.updateNotification] 一一对应；保存器固定
/// 1.0x 播放且不启用桌面歌词，因此 [playbackRate] 恒为 1.0、
/// [desktopLyricEnabled] 恒为 false。
@immutable
class SaverMediaNotificationPayload {
  const SaverMediaNotificationPayload({
    required this.songId,
    required this.title,
    required this.artist,
    required this.album,
    required this.albumArtist,
    required this.artUrl,
    required this.isPlaying,
    required this.position,
    required this.duration,
    required this.isFavorited,
    required this.loopMode,
    required this.shuffleEnabled,
    this.playbackRate = 1.0,
    this.desktopLyricEnabled = false,
  });

  final String songId;
  final String title;
  final String artist;
  final String album;
  final String albumArtist;
  final String? artUrl;
  final bool isPlaying;
  final Duration position;
  final Duration duration;
  final bool isFavorited;

  /// 系统媒体会话口径的循环模式：`off` / `one` / `all`。
  final String loopMode;
  final bool shuffleEnabled;
  final double playbackRate;
  final bool desktopLyricEnabled;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SaverMediaNotificationPayload &&
            songId == other.songId &&
            title == other.title &&
            artist == other.artist &&
            album == other.album &&
            albumArtist == other.albumArtist &&
            artUrl == other.artUrl &&
            isPlaying == other.isPlaying &&
            position == other.position &&
            duration == other.duration &&
            isFavorited == other.isFavorited &&
            loopMode == other.loopMode &&
            shuffleEnabled == other.shuffleEnabled &&
            playbackRate == other.playbackRate &&
            desktopLyricEnabled == other.desktopLyricEnabled;
  }

  @override
  int get hashCode => Object.hashAll([
    songId,
    title,
    artist,
    album,
    albumArtist,
    artUrl,
    isPlaying,
    position,
    duration,
    isFavorited,
    loopMode,
    shuffleEnabled,
    playbackRate,
    desktopLyricEnabled,
  ]);

  @override
  String toString() {
    return 'SaverMediaNotificationPayload('
        'songId: $songId, title: $title, artist: $artist, '
        'isPlaying: $isPlaying, position: ${position.inMilliseconds}ms, '
        'duration: ${duration.inMilliseconds}ms, isFavorited: $isFavorited, '
        'loopMode: $loopMode, shuffleEnabled: $shuffleEnabled)';
  }
}

typedef SaverMediaNotificationUpdater =
    Future<void> Function(SaverMediaNotificationPayload payload);

/// 保存器播放状态到系统媒体通知/锁屏/耳机媒体键的桥接。
///
/// 典型接法（宿主 State 中）：
///
/// ```dart
/// _mediaNotification = SaverMediaNotificationBridge(
///   player: _player,
///   favorites: _favorites,
/// )..start();
///
/// // dispose
/// _mediaNotification.dispose();
/// _player.dispose();
/// ```
///
/// 行为约定：
/// - 歌曲身份、播放/暂停、时长、收藏态、循环/随机模式变化时立即全量推送；
/// - 只有播放位置变化时按 [positionRefreshInterval] 节流（默认 5 秒），
///   但位置相对上次推送跳变达到 [positionJumpThreshold]（默认 5 秒，例如
///   seek/重播/断点恢复）或暂停中出现位置变化时立即补推一次，避免系统
///   进度条长时间偏离；
/// - 每次推送都同步读取 [player] / [favorites] 的当前状态，不保留延迟任务，
///   切歌后旧歌曲不会再有迟到刷新；
/// - [SaverPlayerController.currentSong] 为 null 时隐藏通知并清空去重状态；
/// - 默认 updater/hider/ready 在非 Web 上调用 [MediaNotificationService]；
///   可注入替身以便单测不触碰 MethodChannel；
/// - 系统媒体键通过 [handlePrevious] 等公开方法处理，所有入口异步执行并吞掉
///   异常，不阻塞原生调用。
class SaverMediaNotificationBridge {
  SaverMediaNotificationBridge({
    required SaverPlayerController player,
    required SaverFavoritesController favorites,
    SaverMediaNotificationUpdater? updateNotification,
    Future<void> Function()? hideNotification,
    Future<void> Function()? notifyReady,
    this.attachSystemCallbacks = true,
    this.positionRefreshInterval = const Duration(seconds: 5),
    this.positionJumpThreshold = const Duration(seconds: 5),
    DateTime Function()? clock,
  }) : _player = player,
       _favorites = favorites,
       _updateNotification = updateNotification ?? _platformUpdateNotification,
       _hideNotification = hideNotification ?? _platformHideNotification,
       _notifyReady = notifyReady ?? _platformNotifyReady,
       _clock = clock ?? DateTime.now;

  final SaverPlayerController _player;
  final SaverFavoritesController _favorites;
  final SaverMediaNotificationUpdater _updateNotification;
  final Future<void> Function() _hideNotification;
  final Future<void> Function() _notifyReady;
  final DateTime Function() _clock;

  /// 是否接管 [MediaNotificationService] 的全局媒体键回调。
  final bool attachSystemCallbacks;

  /// 纯播放进度变化时全量推送的最小间隔。
  final Duration positionRefreshInterval;

  /// 相对上次推送的位置跳变阈值；达到即视为 seek 并立即推送。
  final Duration positionJumpThreshold;

  bool _started = false;
  bool _disposed = false;
  bool _attachedSystemCallbacks = false;

  /// 已经派发过 update 且之后尚未派发 hide。
  bool _showingNotification = false;

  /// 本次会话已经为「无当前歌曲」派发过 hide，避免无歌曲期间重复 hide。
  bool _noSongHideSent = false;

  SaverMediaNotificationPayload? _lastPushedPayload;
  DateTime? _lastPushedAt;
  Future<void>? _pendingReady;
  Future<void>? _pendingDispatch;

  // 每个实例持有独立闭包，dispose 时可按 identical 只清理属于自己的静态回调。
  late final void Function() _previousCallback = () {
    unawaited(handlePrevious());
  };
  late final void Function() _nextCallback = () {
    unawaited(handleNext());
  };
  late final void Function() _togglePlayPauseCallback = () {
    unawaited(handleTogglePlayPause());
  };
  late final void Function() _playCallback = () {
    unawaited(handlePlay());
  };
  late final void Function() _pauseCallback = () {
    unawaited(handlePause());
  };
  late final void Function() _toggleFavoriteCallback = () {
    unawaited(handleToggleFavorite());
  };
  late final void Function(int) _seekToCallback = (int milliseconds) {
    unawaited(handleSeekTo(milliseconds));
  };
  late final void Function(String) _setLoopModeCallback = (String mode) {
    unawaited(handleSetLoopMode(mode));
  };
  late final void Function(bool) _setShuffleCallback = (bool enabled) {
    unawaited(handleSetShuffle(enabled));
  };
  late final void Function() _cyclePlayModeCallback = () {
    unawaited(handleCyclePlayMode());
  };

  /// 系统媒体会话循环模式映射。
  ///
  /// 与完整应用口径一致：随机播放等价于「列表循环 + shuffleEnabled」，
  /// 因此 [SaverPlayMode.shuffle] 映射为 `all` 且 `shuffleEnabled = true`。
  static String loopModeFor(SaverPlayMode mode) {
    switch (mode) {
      case SaverPlayMode.order:
        return 'off';
      case SaverPlayMode.repeatAll:
        return 'all';
      case SaverPlayMode.repeatOne:
        return 'one';
      case SaverPlayMode.shuffle:
        return 'all';
    }
  }

  static Future<void> _platformUpdateNotification(
    SaverMediaNotificationPayload payload,
  ) async {
    if (kIsWeb) return;
    await MediaNotificationService.updateNotification(
      songId: payload.songId,
      title: payload.title,
      artist: payload.artist,
      artUrl: payload.artUrl,
      isPlaying: payload.isPlaying,
      position: payload.position,
      duration: payload.duration,
      desktopLyricEnabled: payload.desktopLyricEnabled,
      isFavorited: payload.isFavorited,
      loopMode: payload.loopMode,
      shuffleEnabled: payload.shuffleEnabled,
      album: payload.album,
      albumArtist: payload.albumArtist,
      playbackRate: payload.playbackRate,
    );
  }

  static Future<void> _platformHideNotification() async {
    if (kIsWeb) return;
    await MediaNotificationService.hideNotification();
  }

  static Future<void> _platformNotifyReady() async {
    if (kIsWeb) return;
    await MediaNotificationService.notifyPlayerReady();
  }

  /// 启动桥接（幂等）：装配媒体键回调、监听播放器/收藏变化、通知原生就绪，
  /// 并立即推送当前状态（无歌曲时隐藏通知）。
  void start() {
    if (_disposed || _started) return;
    _started = true;
    _player.addListener(_handleSourceChanged);
    _favorites.addListener(_handleSourceChanged);
    if (attachSystemCallbacks) {
      _attachSystemCallbacks();
    }
    final ready = _safeNotifyReady();
    _pendingReady = ready;
    unawaited(ready);
    _handleSourceChanged();
  }

  /// 异步便捷入口：等价于 [start]，并等待就绪信号与首轮通知派发完成。
  ///
  /// 所有平台异常都在内部吞掉，返回的 Future 不会以错误结束。
  Future<void> init() async {
    if (_disposed) return;
    start();
    final ready = _pendingReady;
    final dispatch = _pendingDispatch;
    if (ready != null) await ready;
    if (dispatch != null) await dispatch;
  }

  /// 释放桥接（幂等）：取消监听、仅清理仍属于自己的全局回调；若当前通知由
  /// 本实例负责且未被更新实例接管，则隐藏通知。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _started = false;
    _player.removeListener(_handleSourceChanged);
    _favorites.removeListener(_handleSourceChanged);
    final stillOwnsSharedCallbacks =
        !_attachedSystemCallbacks ||
        identical(MediaNotificationService.onPrevious, _previousCallback);
    _detachSystemCallbacks();
    final shouldHide = _showingNotification && stillOwnsSharedCallbacks;
    _showingNotification = false;
    _noSongHideSent = true;
    _lastPushedPayload = null;
    _lastPushedAt = null;
    if (shouldHide) {
      final hide = _safeHide();
      _pendingDispatch = hide;
      unawaited(hide);
    }
  }

  void _attachSystemCallbacks() {
    if (kIsWeb) return;
    try {
      MediaNotificationService.initCallbacks();
    } catch (error) {
      debugPrint('[SaverMediaNotification] 注册媒体通道失败: $error');
    }
    MediaNotificationService.onPrevious = _previousCallback;
    MediaNotificationService.onNext = _nextCallback;
    MediaNotificationService.onTogglePlayPause = _togglePlayPauseCallback;
    MediaNotificationService.onPlay = _playCallback;
    MediaNotificationService.onPause = _pauseCallback;
    MediaNotificationService.onToggleFavorite = _toggleFavoriteCallback;
    MediaNotificationService.onSeekTo = _seekToCallback;
    MediaNotificationService.onSetLoopMode = _setLoopModeCallback;
    MediaNotificationService.onSetShuffle = _setShuffleCallback;
    MediaNotificationService.onCyclePlayMode = _cyclePlayModeCallback;
    _attachedSystemCallbacks = true;
  }

  void _detachSystemCallbacks() {
    if (!_attachedSystemCallbacks) return;
    _attachedSystemCallbacks = false;
    if (identical(MediaNotificationService.onPrevious, _previousCallback)) {
      MediaNotificationService.onPrevious = null;
    }
    if (identical(MediaNotificationService.onNext, _nextCallback)) {
      MediaNotificationService.onNext = null;
    }
    if (identical(
      MediaNotificationService.onTogglePlayPause,
      _togglePlayPauseCallback,
    )) {
      MediaNotificationService.onTogglePlayPause = null;
    }
    if (identical(MediaNotificationService.onPlay, _playCallback)) {
      MediaNotificationService.onPlay = null;
    }
    if (identical(MediaNotificationService.onPause, _pauseCallback)) {
      MediaNotificationService.onPause = null;
    }
    if (identical(
      MediaNotificationService.onToggleFavorite,
      _toggleFavoriteCallback,
    )) {
      MediaNotificationService.onToggleFavorite = null;
    }
    if (identical(MediaNotificationService.onSeekTo, _seekToCallback)) {
      MediaNotificationService.onSeekTo = null;
    }
    if (identical(
      MediaNotificationService.onSetLoopMode,
      _setLoopModeCallback,
    )) {
      MediaNotificationService.onSetLoopMode = null;
    }
    if (identical(
      MediaNotificationService.onSetShuffle,
      _setShuffleCallback,
    )) {
      MediaNotificationService.onSetShuffle = null;
    }
    if (identical(
      MediaNotificationService.onCyclePlayMode,
      _cyclePlayModeCallback,
    )) {
      MediaNotificationService.onCyclePlayMode = null;
    }
  }

  Future<void> _safeNotifyReady() async {
    try {
      await _notifyReady();
    } catch (error, stackTrace) {
      debugPrint(
        '[SaverMediaNotification] notifyPlayerReady 失败: $error\n$stackTrace',
      );
    }
  }

  Future<void> _safeUpdate(SaverMediaNotificationPayload payload) async {
    try {
      await _updateNotification(payload);
    } catch (error, stackTrace) {
      debugPrint(
        '[SaverMediaNotification] 推送通知失败: $error\n$stackTrace',
      );
    }
  }

  Future<void> _safeHide() async {
    try {
      await _hideNotification();
    } catch (error, stackTrace) {
      debugPrint(
        '[SaverMediaNotification] 隐藏通知失败: $error\n$stackTrace',
      );
    }
  }

  SaverMediaNotificationPayload _buildPayload(Song song) {
    final mode = _player.playMode;
    return SaverMediaNotificationPayload(
      songId: song.id,
      title: song.displayName,
      artist: song.artist,
      album: song.album,
      albumArtist: song.artist,
      artUrl: saverArtworkDisplayUri(song.artworkUri, highResolution: true),
      isPlaying: _player.playing,
      position: _player.position,
      duration: _player.duration ?? song.duration,
      isFavorited: _favorites.isFavorite(song.id),
      loopMode: loopModeFor(mode),
      shuffleEnabled: mode == SaverPlayMode.shuffle,
      playbackRate: 1.0,
      desktopLyricEnabled: false,
    );
  }

  static bool _hasSameSignificantState(
    SaverMediaNotificationPayload a,
    SaverMediaNotificationPayload b,
  ) {
    return a.songId == b.songId &&
        a.title == b.title &&
        a.artist == b.artist &&
        a.album == b.album &&
        a.albumArtist == b.albumArtist &&
        a.artUrl == b.artUrl &&
        a.isPlaying == b.isPlaying &&
        a.duration == b.duration &&
        a.isFavorited == b.isFavorited &&
        a.loopMode == b.loopMode &&
        a.shuffleEnabled == b.shuffleEnabled &&
        a.playbackRate == b.playbackRate &&
        a.desktopLyricEnabled == b.desktopLyricEnabled;
  }

  /// 播放器或收藏任一变化时同步评估是否需要推送。
  ///
  /// 同步读取当前状态并立即构造快照，不安排延迟任务，切歌后旧歌曲的迟到
  /// 回调不存在；位置高频变化在节流窗口内直接返回。
  void _handleSourceChanged() {
    if (_disposed || !_started) return;
    final song = _player.currentSong;
    if (song == null) {
      _lastPushedPayload = null;
      _lastPushedAt = null;
      if (!_noSongHideSent) {
        _noSongHideSent = true;
        _showingNotification = false;
        unawaited(_dispatchHide());
      }
      return;
    }
    final payload = _buildPayload(song);
    final previous = _lastPushedPayload;
    final now = _clock();
    if (previous == null || !_hasSameSignificantState(previous, payload)) {
      unawaited(_dispatchUpdate(payload, at: now));
      return;
    }
    final jumped =
        (payload.position - previous.position).abs() >= positionJumpThreshold;
    final lastAt = _lastPushedAt;
    final periodicDue =
        lastAt == null ||
        now.difference(lastAt).abs() >= positionRefreshInterval;
    // 暂停时位置不会自行推进，位置变化只可能来自 seek/重播；此时即使跳变
    // 小于阈值也应立即刷新，否则通知进度要等到恢复播放才更新。
    final pausedSeek =
        !payload.isPlaying && payload.position != previous.position;
    if (!jumped && !periodicDue && !pausedSeek) return;
    unawaited(_dispatchUpdate(payload, at: now));
  }

  Future<void> _dispatchUpdate(
    SaverMediaNotificationPayload payload, {
    DateTime? at,
  }) {
    _lastPushedPayload = payload;
    _lastPushedAt = at ?? _clock();
    _showingNotification = true;
    _noSongHideSent = false;
    final update = _safeUpdate(payload);
    _pendingDispatch = update;
    return update;
  }

  Future<void> _dispatchHide() {
    final hide = _safeHide();
    _pendingDispatch = hide;
    return hide;
  }

  Future<void> _runCommand(String name, Future<void> Function() action) async {
    if (_disposed) return;
    try {
      await action();
    } catch (error, stackTrace) {
      debugPrint(
        '[SaverMediaNotification] 媒体命令 $name 执行失败: $error\n$stackTrace',
      );
    }
  }

  /// 上一首。
  Future<void> handlePrevious() {
    return _runCommand('previous', _player.previous);
  }

  /// 下一首。
  Future<void> handleNext() {
    return _runCommand('next', _player.next);
  }

  /// 切换播放/暂停。
  Future<void> handleTogglePlayPause() {
    return _runCommand('togglePlayPause', _player.togglePlayback);
  }

  /// 线控/系统「播放」：已在播放时为空操作，避免把播放键当暂停用。
  Future<void> handlePlay() {
    if (_disposed || _player.playing) return Future<void>.value();
    return _runCommand('play', _player.togglePlayback);
  }

  /// 线控/系统「暂停」：仅在播放中时暂停。
  Future<void> handlePause() {
    if (_disposed || !_player.playing) return Future<void>.value();
    return _runCommand('pause', _player.togglePlayback);
  }

  /// 通知栏/锁屏红心按钮：切换当前歌曲的账号收藏态并刷新通知红心。
  ///
  /// 收藏写入失败由 [SaverFavoritesController.toggleFavorite] 自行回滚并记录
  /// 错误，不会把异常带到原生；无当前歌曲或已释放时为空操作。
  Future<void> handleToggleFavorite() {
    final song = _player.currentSong;
    if (_disposed || song == null) return Future<void>.value();
    return _runCommand(
      'toggleFavorite',
      () async {
        await _favorites.toggleFavorite(song);
      },
    );
  }

  /// 系统进度拖动（毫秒）。
  Future<void> handleSeekTo(int milliseconds) {
    return _runCommand(
      'seekTo($milliseconds)',
      () => _player.seek(Duration(milliseconds: milliseconds)),
    );
  }

  /// 系统循环模式目标态：`off` → order，`one` → repeatOne，`all` → repeatAll。
  ///
  /// 未知取值静默忽略；系统给出的目标态直接生效，不再自行取反/循环。
  Future<void> handleSetLoopMode(String mode) {
    final SaverPlayMode? target = switch (mode) {
      'off' => SaverPlayMode.order,
      'one' => SaverPlayMode.repeatOne,
      'all' => SaverPlayMode.repeatAll,
      _ => null,
    };
    if (target == null) return Future<void>.value();
    return _runCommand(
      'setLoopMode($mode)',
      () => _player.setPlayMode(target),
    );
  }

  /// 系统随机播放开关：true → shuffle，false → order。
  Future<void> handleSetShuffle(bool enabled) {
    final target = enabled ? SaverPlayMode.shuffle : SaverPlayMode.order;
    return _runCommand(
      'setShuffle($enabled)',
      () => _player.setPlayMode(target),
    );
  }

  /// 小组件/系统循环模式键：按保存器的顺序循环到下一种播放模式。
  Future<void> handleCyclePlayMode() {
    return _runCommand('cyclePlayMode', _player.cyclePlayMode);
  }
}
