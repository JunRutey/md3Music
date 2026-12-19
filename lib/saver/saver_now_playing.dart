import 'dart:async';

import 'package:flutter/material.dart';

import '../data/models/song.dart';
import 'saver_favorites.dart';
import 'saver_player.dart';
import 'saver_song_artwork.dart';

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

/// 展开播放页：保留原 MD3 播放器的封面、歌名歌手、进度、三键切歌、
/// 红心收藏与播放列表；不包含歌词、MV、音效、投屏、评论、倍速等扩展功能。
class SaverNowPlayingPage extends StatelessWidget {
  const SaverNowPlayingPage({
    super.key,
    required this.player,
    required this.favorites,
    required this.onSave,
  });

  final SaverPlayerController player;
  final SaverFavoritesController favorites;
  final Future<void> Function(Song song) onSave;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([player, favorites]),
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final song = player.currentSong;
        return Scaffold(
          extendBodyBehindAppBar: true,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            leading: IconButton(
              onPressed: () => Navigator.of(context).maybePop(),
              tooltip: '返回',
              icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 30),
            ),
            title: Text(
              '正在播放',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: scheme.onSurface,
              ),
            ),
            actions: [
              if (song != null)
                IconButton(
                  onPressed: () => unawaited(onSave(song)),
                  tooltip: '保存高品质音频',
                  icon: const Icon(Icons.save_alt_rounded),
                ),
              const SizedBox(width: 4),
            ],
          ),
          body: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  scheme.primaryContainer.withValues(alpha: 0.48),
                  scheme.surface,
                  scheme.surface,
                ],
                stops: const [0.0, 0.52, 1.0],
              ),
            ),
            child: song == null
                ? Center(
                    child: Text(
                      '当前没有正在播放的歌曲',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  )
                : _SaverNowPlayingBody(
                    player: player,
                    favorites: favorites,
                    song: song,
                  ),
          ),
        );
      },
    );
  }
}

class _SaverNowPlayingBody extends StatelessWidget {
  const _SaverNowPlayingBody({
    required this.player,
    required this.favorites,
    required this.song,
  });

  final SaverPlayerController player;
  final SaverFavoritesController favorites;
  final Song song;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final media = MediaQuery.of(context);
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
    final favorite = favorites.isFavorite(song.id);
    final updatingFavorite = favorites.isFavoriteUpdating(song.id);
    final compact = media.size.width < 340;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(24, media.padding.top + kToolbarHeight + 4, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final coverSize = (constraints.maxWidth - 12)
                  .clamp(210.0, 336.0)
                  .toDouble();
              return Center(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 260),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  child: Container(
                    key: ValueKey<String>('cover-${song.id}'),
                    width: coverSize,
                    height: coverSize,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(30),
                      boxShadow: [
                        BoxShadow(
                          color: scheme.shadow.withValues(alpha: 0.24),
                          blurRadius: 32,
                          offset: const Offset(0, 16),
                        ),
                      ],
                    ),
                    child: SaverSongArtwork(
                      artworkUri: song.artworkUri,
                      size: coverSize,
                      borderRadius: 30,
                      highResolution: true,
                      iconSize: 74,
                    ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 26),
          Text(
            song.displayName,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            song.artist,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.titleMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (song.album.trim().isNotEmpty && song.album != '未知专辑') ...[
            const SizedBox(height: 2),
            Text(
              song.album,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant.withValues(alpha: 0.86),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Text(saverFormatDuration(player.position), style: textTheme.labelMedium),
              Expanded(
                child: Slider(
                  value: positionMs.toDouble(),
                  max: totalMs > 0 ? totalMs.toDouble() : 1.0,
                  onChanged: canSeek
                      ? (value) => unawaited(
                          player.seek(Duration(milliseconds: value.round())),
                        )
                      : null,
                ),
              ),
              Text(saverFormatDuration(total ?? Duration.zero), style: textTheme.labelMedium),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: textTheme.bodySmall?.copyWith(
                    color: error != null ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (error != null) ...[
                const SizedBox(width: 4),
                TextButton(
                  onPressed: () => unawaited(player.retry()),
                  child: const Text('重试'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _RoundAction(
                icon: favorite
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                label: favorite ? '已收藏' : '收藏',
                tooltip: favorite ? '取消收藏' : '收藏到我喜欢',
                size: compact ? 40 : 44,
                iconColor: favorite ? const Color(0xFFE54865) : scheme.onSurfaceVariant,
                background: scheme.surfaceContainerHighest.withValues(alpha: 0.72),
                busy: updatingFavorite,
                onTap: updatingFavorite
                    ? null
                    : () => unawaited(saverToggleFavorite(context, favorites, song)),
              ),
              _TransportRow(
                isPlaying: player.playing,
                busy: busy,
                hasError: error != null,
                hasPrevious: player.hasPrevious && !busy,
                hasNext: player.hasNext && !busy,
                compact: compact,
                onPrevious: player.hasPrevious && !busy
                    ? () => unawaited(player.previous())
                    : null,
                onPlayPause: busy ? null : () => unawaited(player.togglePlayback()),
                onNext: player.hasNext && !busy
                    ? () => unawaited(player.next())
                    : null,
              ),
              _RoundAction(
                icon: Icons.queue_music_rounded,
                label: '列表',
                tooltip: '播放列表（${player.queue.length} 首）',
                size: compact ? 40 : 44,
                iconColor: scheme.onSurfaceVariant,
                background: scheme.surfaceContainerHighest.withValues(alpha: 0.72),
                onTap: () => showSaverQueueSheet(
                  context,
                  player: player,
                  favorites: favorites,
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          Center(
            child: Text(
              player.hasNext || player.hasPrevious
                  ? '第 ${player.currentIndex + 1} / ${player.queue.length} 首 · 点击列表或「列表」可切换歌曲'
                  : '播放列表中的第 ${player.currentIndex + 1} / ${player.queue.length} 首',
              textAlign: TextAlign.center,
              style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

/// 原 MD3 三键播放控件的精简版：上一首 / 中央播放暂停 / 下一首。
/// 保留圆角矩形、中央键更大、按下压缩与切歌图标轻移的交互，不带 TV/遥控器逻辑。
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
    final side = compact ? 44.0 : 52.0;
    final play = compact ? 60.0 : 68.0;
    final spacing = compact ? 6.0 : 10.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _PressableTransportButton(
          size: side,
          tooltip: '上一首',
          onTap: onPrevious,
          child: Icon(
            Icons.skip_previous_rounded,
            size: 29,
            color: scheme.onSecondaryContainer,
          ),
        ),
        SizedBox(width: spacing),
        _PressableTransportButton(
          size: play,
          tooltip: hasError ? '重试' : isPlaying ? '暂停' : '播放',
          onTap: onPlayPause,
          primary: true,
          child: busy
              ? SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: scheme.onPrimary,
                  ),
                )
              : Icon(
                  hasError
                      ? Icons.refresh_rounded
                      : isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  size: 36,
                  color: scheme.onPrimary,
                ),
        ),
        SizedBox(width: spacing),
        _PressableTransportButton(
          size: side,
          tooltip: '下一首',
          onTap: onNext,
          child: Icon(
            Icons.skip_next_rounded,
            size: 29,
            color: scheme.onSecondaryContainer,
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
    this.primary = false,
  });

  final double size;
  final String tooltip;
  final VoidCallback? onTap;
  final Widget child;
  final bool primary;

  @override
  State<_PressableTransportButton> createState() => _PressableTransportButtonState();
}

class _PressableTransportButtonState extends State<_PressableTransportButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = widget.onTap != null;
    final background = widget.primary
        ? scheme.primary
        : scheme.secondaryContainer;
    return Tooltip(
      message: widget.tooltip,
      child: AnimatedScale(
        scale: _pressed && enabled ? 0.92 : 1.0,
        duration: const Duration(milliseconds: 100),
        curve: Curves.easeOut,
        child: Material(
          color: background,
          borderRadius: BorderRadius.circular(widget.size * 0.32),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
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

class _RoundAction extends StatelessWidget {
  const _RoundAction({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.size,
    required this.iconColor,
    required this.background,
    required this.onTap,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final double size;
  final Color iconColor;
  final Color background;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: tooltip,
          child: Material(
            color: background,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox(
                width: size,
                height: size,
                child: Center(
                  child: busy
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: iconColor,
                          ),
                        )
                      : Icon(icon, size: size * 0.52, color: iconColor),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: onTap == null ? scheme.onSurfaceVariant : scheme.onSurface,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

/// 极简播放队列面板：只显示当前队列、当前曲目标记与点选切歌。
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
                    child: ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                      itemCount: queue.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 4),
                      itemBuilder: (context, index) {
                        final item = queue[index];
                        final current = index == player.currentIndex;
                        return Material(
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
                                    Icon(
                                      player.playing
                                          ? Icons.graphic_eq_rounded
                                          : Icons.volume_up_rounded,
                                      color: scheme.primary,
                                      semanticLabel: '当前播放',
                                    ),
                                ],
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
