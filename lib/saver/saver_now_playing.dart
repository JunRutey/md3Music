import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../data/models/song.dart';
import 'saver_favorites.dart';
import 'saver_lyrics.dart';
import 'saver_lyrics_view.dart';
import 'saver_output_mode.dart';
import 'saver_player.dart';
import 'saver_song_artwork.dart';

IconData _saverPlayModeIcon(SaverPlayMode mode) => switch (mode) {
  SaverPlayMode.order => Icons.playlist_play_rounded,
  SaverPlayMode.repeatAll => Icons.repeat_rounded,
  SaverPlayMode.repeatOne => Icons.repeat_one_rounded,
  SaverPlayMode.shuffle => Icons.shuffle_rounded,
};

String saverFormatDuration(Duration value) {
  final totalSeconds = value.inSeconds.clamp(0, 359999);
  final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}

String saverPlaybackStatus(SaverPlayerController player) {
  if (player.resolving) return '正在解析音频地址…';
  if (player.recovering) return '播放中断，正在从断点恢复…';
  final error = player.error;
  if (error != null) return error;
  if (player.buffering) {
    return [
      if (player.qualityLabel != null) player.qualityLabel!,
      '正在缓冲…',
    ].join(' · ');
  }
  return [
    if (player.qualityLabel != null) player.qualityLabel!,
    if (player.isTrial) '试听片段',
    player.completed
        ? '播放结束'
        : player.playing
        ? '正在播放'
        : '已暂停',
  ].join(' · ');
}

Future<void> saverToggleFavorite(
  BuildContext context,
  SaverFavoritesController favorites,
  Song song,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ok = await favorites.toggleFavorite(song);
  if (!ok && messenger != null) {
    messenger.showSnackBar(
      SnackBar(content: Text(favorites.favoriteError ?? '收藏操作失败，请稍后重试')),
    );
  }
}

/// 底部迷你播放条：封面、歌名、红心收藏、播放列表和播放/暂停。
/// 点击封面或歌曲信息打开展开播放页。由原播放器常驻迷你条精简而来。
class SaverMiniPlayerBar extends StatelessWidget {
  const SaverMiniPlayerBar({
    super.key,
    required this.player,
    required this.favorites,
    required this.onOpen,
    required this.onOpenQueue,
  });

  final SaverPlayerController player;
  final SaverFavoritesController favorites;
  final VoidCallback onOpen;
  final VoidCallback onOpenQueue;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([player, favorites]),
      builder: (context, _) {
        final song = player.currentSong;
        if (song == null) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        final textTheme = Theme.of(context).textTheme;
        final busy = player.resolving || player.recovering;
        final favorite = favorites.isFavorite(song.id);
        final updatingFavorite = favorites.isFavoriteUpdating(song.id);
        final error = player.error;
        final subtitle = error != null
            ? error
            : player.recovering
            ? '正在从断点恢复…'
            : player.resolving
            ? '正在解析音频…'
            : player.buffering
            ? '正在缓冲…'
            : song.artist;
        return Material(
          color: scheme.surfaceContainerHigh,
          elevation: 6,
          shadowColor: scheme.shadow.withValues(alpha: 0.22),
          child: SafeArea(
            top: false,
            bottom: false,
            child: Container(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
              ),
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: onOpen,
                      child: Row(
                        children: [
                          SaverSongArtwork(
                            artworkUri: song.artworkUri,
                            size: 48,
                            borderRadius: 12,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  song.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.bodySmall?.copyWith(
                                    color: error != null
                                        ? scheme.error
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: updatingFavorite
                        ? null
                        : () => unawaited(
                            saverToggleFavorite(context, favorites, song),
                          ),
                    tooltip: favorite ? '取消收藏' : '收藏到我喜欢',
                    icon: updatingFavorite
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: scheme.primary,
                            ),
                          )
                        : Icon(
                            favorite
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            color: favorite
                                ? const Color(0xFFE54865)
                                : scheme.onSurfaceVariant,
                          ),
                  ),
                  IconButton(
                    onPressed: onOpenQueue,
                    tooltip: '播放列表（${player.queue.length} 首）',
                    icon: const Icon(Icons.queue_music_rounded),
                  ),
                  const SizedBox(width: 2),
                  IconButton.filled(
                    onPressed: busy
                        ? null
                        : () => unawaited(player.togglePlayback()),
                    tooltip: error != null
                        ? '重试'
                        : player.playing
                        ? '暂停'
                        : '播放',
                    icon: busy
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: scheme.onPrimary,
                            ),
                          )
                        : Icon(
                            error != null
                                ? Icons.refresh_rounded
                                : player.playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            size: 26,
                          ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 展开播放页：参照椒盐音乐（Salt Player）的播放界面重排。
///
/// - 背景：封面模糊染色 + 主题表面渐变，文字直接落在背景上；
/// - 顶部：左上歌名/歌手，右上保留保存器的音频输出入口；
/// - 中部：居中大封面，封面下紧跟两行左对齐的迷你歌词；
/// - 底部：细进度线、时间、简洁三键播控，以及模式/收藏/保存/列表入口；
/// - 点按迷你歌词：同一页切换为全屏同步歌词（封面与播控让位给歌词），
///   点按返回键或左上收起按钮回到封面播放页，共用同一份歌词，不重复请求。
class SaverNowPlayingPage extends StatefulWidget {
  const SaverNowPlayingPage({
    super.key,
    required this.player,
    required this.favorites,
    required this.onSave,
    this.outputMode,
    this.lyrics,
  });

  final SaverPlayerController player;
  final SaverFavoritesController favorites;
  final Future<void> Function(Song song) onSave;
  final SaverOutputModeController? outputMode;

  /// 可选的外部歌词控制器（测试或页面复用）；为空时播放页自行创建并释放。
  final SaverLyricsController? lyrics;

  @override
  State<SaverNowPlayingPage> createState() => _SaverNowPlayingPageState();
}

const double _kSaverPlaybackToolbarHeight = 64;
const double _kSaverMiniLyricsStageHeight = 76;
/// 封面上下留白、迷你歌词、细进度线、状态行、三键播控、底部图标行与底部留白之和。
const double _kSaverPlayerFixedHeight = 336;

class _SaverNowPlayingPageState extends State<SaverNowPlayingPage> {
  late final SaverLyricsController _lyrics;
  late final bool _ownsLyrics;
  bool _lyricsExpanded = false;

  @override
  void initState() {
    super.initState();
    _ownsLyrics = widget.lyrics == null;
    _lyrics = widget.lyrics ?? SaverLyricsController();
  }

  @override
  void dispose() {
    if (_ownsLyrics) _lyrics.dispose();
    super.dispose();
  }

  void _expandLyrics() {
    if (_lyricsExpanded) return;
    setState(() => _lyricsExpanded = true);
  }

  void _collapseLyrics() {
    if (!_lyricsExpanded) return;
    setState(() => _lyricsExpanded = false);
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final favorites = widget.favorites;
    return ListenableBuilder(
      listenable: Listenable.merge([player, favorites]),
      builder: (context, _) {
        final ThemeData theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final song = player.currentSong;
        final Widget content;
        if (song == null) {
          content = Center(
            child: Text(
              '当前没有正在播放的歌曲',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          );
        } else if (_lyricsExpanded) {
          content = _buildFullScreenLyrics(context, player);
        } else {
          content = _buildPlayerBody(context, player, favorites, song);
        }
        return PopScope(
          canPop: !_lyricsExpanded,
          onPopInvokedWithResult: (didPop, result) {
            // 全屏歌词时返回键先收起歌词，回到封面播放页而不是直接退出播放页。
            if (!didPop && _lyricsExpanded) _collapseLyrics();
          },
          child: Scaffold(
            extendBodyBehindAppBar: true,
            appBar: _buildPlaybackAppBar(context, player, song),
            body: Stack(
              fit: StackFit.expand,
              children: [
                if (song != null)
                  _SaverAmbientBackdrop(
                    song: song,
                    dark: theme.brightness == Brightness.dark,
                  )
                else
                  const _SaverFallbackBackdrop(),
                content,
              ],
            ),
          ),
        );
      },
    );
  }

  PreferredSizeWidget _buildPlaybackAppBar(
    BuildContext context,
    SaverPlayerController player,
    Song? song,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return AppBar(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      toolbarHeight: _kSaverPlaybackToolbarHeight,
      leading: IconButton(
        key: const Key('saver-now-playing-back'),
        onPressed: () {
          if (_lyricsExpanded) {
            _collapseLyrics();
          } else {
            Navigator.of(context).maybePop();
          }
        },
        tooltip: _lyricsExpanded ? '收起歌词' : '返回',
        icon: Icon(
          Icons.keyboard_arrow_down_rounded,
          size: 30,
          color: scheme.onSurface,
        ),
      ),
      titleSpacing: 0,
      title: song == null
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  song.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                    height: 1.16,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  song.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurface.withValues(alpha: 0.68),
                    height: 1.2,
                  ),
                ),
              ],
            ),
      actions: [
        if (widget.outputMode != null && widget.outputMode!.supported)
          ListenableBuilder(
            listenable: widget.outputMode!,
            builder: (context, _) {
              final mode = widget.outputMode!;
              return IconButton(
                key: const Key('saver-now-playing-output-mode'),
                onPressed: () => unawaited(showSaverOutputModeSheet(context, mode)),
                tooltip: mode.enabled
                    ? '音频输出：${mode.statusLabel}'
                    : 'USB 独占输出',
                icon: Icon(
                  mode.enabled ? Icons.usb_rounded : Icons.usb_outlined,
                  color: scheme.onSurface.withValues(alpha: 0.86),
                ),
              );
            },
          ),
        const SizedBox(width: 8),
      ],
    );
  }

  Widget _buildPlayerBody(
    BuildContext context,
    SaverPlayerController player,
    SaverFavoritesController favorites,
    Song song,
  ) {
    final media = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final double topInset =
            media.padding.top + _kSaverPlaybackToolbarHeight;
        final double bottomInset = media.padding.bottom;
        final double availableHeight = math.max(
          0.0,
          constraints.maxHeight - topInset - bottomInset,
        );
        final double width = constraints.maxWidth;
        // 与椒盐音乐一致的封面尺寸：左右各留约 30dp，矮屏时按可用高度收缩。
        final double byWidth = (width - 60).clamp(160.0, 360.0).toDouble();
        // 324dp 为封面上下留白、迷你歌词与播控的大致固定高度，另留 12dp 底部呼吸。
        final double byHeight = math.max(
          availableHeight - _kSaverPlayerFixedHeight,
          160.0,
        );
        final double coverSize = math
            .min(byWidth, byHeight)
            .clamp(160.0, 360.0)
            .toDouble();
        // 不把 LayoutBuilder 包进 IntrinsicHeight；直接按剩余空间分配到歌词与播控之间，
        // 空间不足时保留最小间距并交给外层滚动。
        final double controlsGap = math.max(
          18.0,
          availableHeight - coverSize - _kSaverPlayerFixedHeight,
        );
        return SingleChildScrollView(
          padding: EdgeInsets.only(top: topInset, bottom: bottomInset + 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 8),
              Center(
                child: _SaverNowPlayingCover(song: song, size: coverSize),
              ),
              const SizedBox(height: 24),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 30),
                child: SaverLyricsPanel(
                  player: player,
                  controller: _lyrics,
                  mode: SaverLyricsPanelMode.mini,
                  height: _kSaverMiniLyricsStageHeight,
                  onMiniLyricsTap: _expandLyrics,
                ),
              ),
              SizedBox(height: controlsGap),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildProgressSection(context, player),
                    const SizedBox(height: 4),
                    _buildTransport(context, player),
                    const SizedBox(height: 6),
                    _buildBottomActions(context, player, favorites, song),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFullScreenLyrics(
    BuildContext context,
    SaverPlayerController player,
  ) {
    final media = MediaQuery.of(context);
    return Padding(
      key: const Key('saver-fullscreen-lyrics'),
      padding: EdgeInsets.only(
        top: media.padding.top + _kSaverPlaybackToolbarHeight,
      ),
      child: Column(
        children: [
          Expanded(
            child: SaverLyricsPanel(player: player, controller: _lyrics),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildProgressSection(context, player),
                  const SizedBox(height: 2),
                  _buildTransport(context, player),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProgressSection(
    BuildContext context,
    SaverPlayerController player,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final total = player.duration;
    final totalMs = total?.inMilliseconds ?? 0;
    final positionMs = player.position.inMilliseconds.clamp(
      0,
      totalMs > 0 ? totalMs : 1 << 31,
    );
    final busy = player.resolving || player.recovering;
    final canSeek = player.hasUrl && !busy && totalMs > 0;
    final error = player.error;
    final status = saverPlaybackStatus(player);
    final timeStyle = textTheme.labelMedium?.copyWith(
      color: scheme.onSurface.withValues(alpha: 0.70),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            activeTrackColor: scheme.onSurface,
            inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.22),
            disabledActiveTrackColor: scheme.onSurface.withValues(alpha: 0.38),
            disabledInactiveTrackColor: scheme.onSurface.withValues(alpha: 0.16),
            thumbColor: scheme.onSurface,
            disabledThumbColor: scheme.onSurface.withValues(alpha: 0.38),
            overlayColor: scheme.onSurface.withValues(alpha: 0.10),
            thumbShape: const RoundSliderThumbShape(
              enabledThumbRadius: 6,
              disabledThumbRadius: 4,
            ),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
          ),
          child: Slider(
            key: const Key('saver-now-playing-progress'),
            value: positionMs.toDouble(),
            max: totalMs > 0 ? totalMs.toDouble() : 1.0,
            onChanged: canSeek
                ? (value) => unawaited(
                    player.seek(Duration(milliseconds: value.round())),
                  )
                : null,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(saverFormatDuration(player.position), style: timeStyle),
              Text(
                saverFormatDuration(total ?? Duration.zero),
                style: timeStyle,
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: Text(
                status,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: textTheme.labelSmall?.copyWith(
                  color: error != null
                      ? scheme.error
                      : scheme.onSurface.withValues(alpha: 0.54),
                ),
              ),
            ),
            if (error != null)
              TextButton(
                onPressed: () => unawaited(player.retry()),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('重试'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildTransport(BuildContext context, SaverPlayerController player) {
    final busy = player.resolving || player.recovering;
    final compact = MediaQuery.sizeOf(context).width < 340;
    return _TransportRow(
      isPlaying: player.playing,
      busy: busy,
      hasError: player.error != null,
      hasPrevious: player.hasPrevious && !busy,
      hasNext: player.hasNext && !busy,
      compact: compact,
      onPrevious: player.hasPrevious && !busy
          ? () => unawaited(player.previous())
          : null,
      onPlayPause: busy ? null : () => unawaited(player.togglePlayback()),
      onNext: player.hasNext && !busy ? () => unawaited(player.next()) : null,
    );
  }

  Widget _buildBottomActions(
    BuildContext context,
    SaverPlayerController player,
    SaverFavoritesController favorites,
    Song song,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final favorite = favorites.isFavorite(song.id);
    final updatingFavorite = favorites.isFavoriteUpdating(song.id);
    final Color idleColor = scheme.onSurface.withValues(alpha: 0.86);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        IconButton(
          key: const Key('saver-play-mode-button'),
          onPressed: () => unawaited(player.cyclePlayMode()),
          tooltip: '${player.playMode.label} · 点击切换',
          icon: Icon(_saverPlayModeIcon(player.playMode), size: 26, color: idleColor),
        ),
        IconButton(
          key: const Key('saver-now-playing-favorite'),
          onPressed: updatingFavorite
              ? null
              : () => unawaited(saverToggleFavorite(context, favorites, song)),
          tooltip: favorite ? '取消收藏' : '收藏到我喜欢',
          icon: updatingFavorite
              ? SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: idleColor,
                  ),
                )
              : Icon(
                  favorite
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  size: 26,
                  color: favorite ? const Color(0xFFE54865) : idleColor,
                ),
        ),
        IconButton(
          key: const Key('saver-now-playing-save'),
          onPressed: () => unawaited(widget.onSave(song)),
          tooltip: '保存高品质音频',
          icon: Icon(Icons.save_alt_rounded, size: 26, color: idleColor),
        ),
        IconButton(
          key: const Key('saver-now-playing-queue'),
          onPressed: () => showSaverQueueSheet(
            context,
            player: player,
            favorites: favorites,
          ),
          tooltip: '播放列表（${player.queue.length} 首）',
          icon: Icon(Icons.queue_music_rounded, size: 27, color: idleColor),
        ),
      ],
    );
  }
}

class _SaverFallbackBackdrop extends StatelessWidget {
  const _SaverFallbackBackdrop();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primaryContainer.withValues(alpha: 0.48),
            scheme.surface,
            scheme.surface,
          ],
        ),
      ),
    );
  }
}

/// 椒盐音乐式封面染色背景：把专辑封面放大模糊铺底，再叠一层主题表面渐变，
/// 保证前景歌名、迷你歌词与播控在明暗主题下都有足够对比度。
class _SaverAmbientBackdrop extends StatelessWidget {
  const _SaverAmbientBackdrop({required this.song, required this.dark});

  final Song song;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bool hasArtwork = saverArtworkDisplayUri(song.artworkUri) != null;
    final double width = MediaQuery.sizeOf(context).width;
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.lerp(
                    scheme.primaryContainer,
                    scheme.surface,
                    dark ? 0.40 : 0.20,
                  )!,
                  scheme.surface,
                  Color.lerp(
                    scheme.secondaryContainer,
                    scheme.surface,
                    dark ? 0.55 : 0.35,
                  )!,
                ],
              ),
            ),
          ),
          if (hasArtwork) ...[
            ExcludeSemantics(
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(
                  sigmaX: 46,
                  sigmaY: 46,
                  tileMode: ui.TileMode.decal,
                ),
                child: Transform.scale(
                  scale: 1.3,
                  child: Center(
                    child: SaverSongArtwork(
                      artworkUri: song.artworkUri,
                      size: width * 1.12,
                      borderRadius: 0,
                      iconSize: 0,
                    ),
                  ),
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    scheme.surface.withValues(alpha: dark ? 0.52 : 0.68),
                    scheme.surface.withValues(alpha: dark ? 0.68 : 0.78),
                    scheme.surface.withValues(alpha: dark ? 0.90 : 0.90),
                  ],
                  stops: const [0.0, 0.55, 1.0],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SaverNowPlayingCover extends StatelessWidget {
  const _SaverNowPlayingCover({required this.song, required this.size});

  final Song song;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const Key('saver-now-playing-cover'),
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: scheme.shadow.withValues(alpha: 0.18),
            blurRadius: 28,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: SaverSongArtwork(
        artworkUri: song.artworkUri,
        size: size,
        borderRadius: 12,
        highResolution: true,
        iconSize: size * 0.24,
      ),
    );
  }
}

/// 椒盐音乐式简洁三键播控：上一首 / 播放暂停 / 下一首。
/// 使用无填充底色的前景色大图标，按下略微压缩，禁用态降低不透明度；
/// 不使用旧版圆角矩形填充按钮，也不带 TV/遥控器逻辑。
class _TransportRow extends StatelessWidget {
  const _TransportRow({
    required this.isPlaying,
    required this.busy,
    required this.hasError,
    required this.hasPrevious,
    required this.hasNext,
    required this.compact,
    required this.onPrevious,
    required this.onPlayPause,
    required this.onNext,
  });

  final bool isPlaying;
  final bool busy;
  final bool hasError;
  final bool hasPrevious;
  final bool hasNext;
  final bool compact;
  final VoidCallback? onPrevious;
  final VoidCallback? onPlayPause;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final side = compact ? 46.0 : 56.0;
    final play = compact ? 60.0 : 72.0;
    final spacing = compact ? 12.0 : 24.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _PressableTransportButton(
          size: side,
          tooltip: '上一首',
          onTap: onPrevious,
          child: Icon(
            Icons.skip_previous_rounded,
            size: compact ? 32 : 38,
            color: scheme.onSurface.withValues(
              alpha: onPrevious == null ? 0.32 : 0.92,
            ),
          ),
        ),
        SizedBox(width: spacing),
        _PressableTransportButton(
          size: play,
          tooltip: hasError ? '重试' : isPlaying ? '暂停' : '播放',
          onTap: onPlayPause,
          child: busy
              ? SizedBox(
                  width: compact ? 26 : 30,
                  height: compact ? 26 : 30,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: scheme.onSurface,
                  ),
                )
              : Icon(
                  hasError
                      ? Icons.refresh_rounded
                      : isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  size: compact ? 44 : 50,
                  color: scheme.onSurface,
                ),
        ),
        SizedBox(width: spacing),
        _PressableTransportButton(
          size: side,
          tooltip: '下一首',
          onTap: onNext,
          child: Icon(
            Icons.skip_next_rounded,
            size: compact ? 32 : 38,
            color: scheme.onSurface.withValues(
              alpha: onNext == null ? 0.32 : 0.92,
            ),
          ),
        ),
      ],
    );
  }
}

class _PressableTransportButton extends StatefulWidget {
  const _PressableTransportButton({
    required this.size,
    required this.tooltip,
    required this.onTap,
    required this.child,
  });

  final double size;
  final String tooltip;
  final VoidCallback? onTap;
  final Widget child;

  @override
  State<_PressableTransportButton> createState() =>
      _PressableTransportButtonState();
}

class _PressableTransportButtonState extends State<_PressableTransportButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Tooltip(
      message: widget.tooltip,
      child: AnimatedScale(
        scale: _pressed && enabled ? 0.88 : 1.0,
        duration: const Duration(milliseconds: 100),
        curve: Curves.easeOut,
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            customBorder: const CircleBorder(),
            onHighlightChanged: (value) {
              if (value == _pressed) return;
              setState(() => _pressed = value);
            },
            child: SizedBox(
              width: widget.size,
              height: widget.size,
              child: AnimatedOpacity(
                opacity: enabled ? 1 : 0.36,
                duration: const Duration(milliseconds: 120),
                child: Center(child: widget.child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 音频输出面板：USB 独占开关、系统 Direct PCM 方案与设备状态。
Future<void> showSaverOutputModeSheet(
  BuildContext context,
  SaverOutputModeController mode,
) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) {
      return ListenableBuilder(
        listenable: mode,
        builder: (context, _) {
          final scheme = Theme.of(context).colorScheme;
          final textTheme = Theme.of(context).textTheme;
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: scheme.primaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.usb_rounded,
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          '音频输出',
                          style: textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      Chip(
                        label: Text(mode.statusLabel),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    mode.statusText,
                    style: textTheme.bodySmall?.copyWith(
                      color: mode.lastError != null
                          ? scheme.error
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: scheme.outlineVariant.withValues(alpha: 0.6),
                      ),
                    ),
                    child: Column(
                      children: [
                        SwitchListTile(
                          key: const Key('saver-output-usb-switch'),
                          secondary: const Icon(Icons.usb_rounded),
                          title: const Text('USB 独占输出'),
                          subtitle: Text(
                            mode.deviceConnected
                                ? '已检测到 USB 音频设备'
                                : '请连接 USB DAC 后再开启',
                          ),
                          value: mode.enabled,
                          onChanged: mode.busy || (!mode.enabled && !mode.canEnable)
                              ? null
                              : (value) => unawaited(
                                  mode.setEnabled(value).then((_) {}),
                                ),
                        ),
                        if (mode.enabled) ...[
                          const Divider(height: 1, indent: 72),
                          SwitchListTile(
                            key: const Key('saver-output-direct-pcm-switch'),
                            secondary: const Icon(Icons.tune_rounded),
                            title: const Text('使用系统 Direct PCM'),
                            subtitle: const Text('兼容性更好；关闭时走 USB 独占直写'),
                            value: mode.viaSystem,
                            onChanged: mode.busy
                                ? null
                                : (value) => unawaited(
                                    mode.setViaSystem(value).then((_) {}),
                                  ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: mode.busy
                              ? null
                              : () => unawaited(mode.refresh()),
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('刷新设备状态'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          child: const Text('完成'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

/// 可编辑播放列表面板：播放模式、拖动排序、移除歌曲与点选切歌。
Future<void> showSaverQueueSheet(
  BuildContext context, {
  required SaverPlayerController player,
  required SaverFavoritesController favorites,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) {
      return ListenableBuilder(
        listenable: Listenable.merge([player, favorites]),
        builder: (context, _) {
          final scheme = Theme.of(context).colorScheme;
          final textTheme = Theme.of(context).textTheme;
          final queue = player.queue;
          final maxHeight = MediaQuery.sizeOf(context).height * 0.72;
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                  child: Row(
                    children: [
                      Icon(Icons.queue_music_rounded, color: scheme.primary),
                      const SizedBox(width: 10),
                      Text(
                        '播放列表',
                        style: textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${queue.length} 首',
                        style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    alignment: WrapAlignment.center,
                    children: [
                      for (final mode in SaverPlayMode.values)
                        ChoiceChip(
                          key: ValueKey<String>('saver-queue-mode-${mode.name}'),
                          avatar: Icon(_saverPlayModeIcon(mode), size: 17),
                          label: Text(mode.label),
                          selected: player.playMode == mode,
                          onSelected: (_) => unawaited(player.setPlayMode(mode)),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                    ],
                  ),
                ),
                Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                if (queue.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 40, 24, 48),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.queue_music_rounded, size: 44, color: scheme.outline),
                        const SizedBox(height: 12),
                        Text('播放列表为空', style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 6),
                        Text(
                          '从搜索结果或「收藏」中点一首歌即可开始播放',
                          textAlign: TextAlign.center,
                          style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  )
                else
                  Flexible(
                    child: ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                      itemCount: queue.length,
                      onReorder: (oldIndex, newIndex) {
                        var target = newIndex;
                        if (target > oldIndex) target -= 1;
                        unawaited(player.move(oldIndex, target));
                      },
                      itemBuilder: (context, index) {
                        final item = queue[index];
                        final current = index == player.currentIndex;
                        return Padding(
                          key: ValueKey<String>('saver-queue-item-${item.id}'),
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Material(
                            color: current
                                ? scheme.secondaryContainer.withValues(alpha: 0.72)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(14),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                            onTap: () {
                              Navigator.of(sheetContext).pop();
                              if (!current) unawaited(player.playAt(index));
                            },
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(8, 7, 12, 7),
                              child: Row(
                                children: [
                                  SaverSongArtwork(
                                    artworkUri: item.artworkUri,
                                    size: 44,
                                    borderRadius: 10,
                                    iconSize: 20,
                                  ),
                                  const SizedBox(width: 11),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          item.displayName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: textTheme.titleSmall?.copyWith(
                                            fontWeight: FontWeight.w700,
                                            color: current ? scheme.onSecondaryContainer : scheme.onSurface,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          item.artist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (current)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 4, right: 2),
                                      child: Icon(
                                        player.playing
                                            ? Icons.graphic_eq_rounded
                                            : Icons.volume_up_rounded,
                                        color: scheme.primary,
                                        semanticLabel: '当前播放',
                                      ),
                                    ),
                                  IconButton(
                                    key: ValueKey<String>(
                                      'saver-queue-remove-${item.id}',
                                    ),
                                    onPressed: () => unawaited(player.removeAt(index)),
                                    tooltip: '从播放列表移除',
                                    icon: const Icon(Icons.remove_circle_outline_rounded, size: 21),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  Tooltip(
                                    message: '拖动调整顺序',
                                    child: ReorderableDragStartListener(
                                      index: index,
                                      child: Padding(
                                        padding: const EdgeInsets.all(8),
                                        child: Icon(
                                          Icons.drag_handle_rounded,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          );
        },
      );
    },
  );
}
