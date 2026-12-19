import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// 从原完整播放器 `playerArtworkDisplayUri` 精简复用的高清封面规则：
/// 酷狗 `stdmusic/<size>/...` 的缩略图地址可以升到更高尺寸档；
/// 其它域名/无尺寸段/本地 URI 原样返回。
String? saverArtworkDisplayUri(String? raw, {bool highResolution = false}) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  if (!highResolution) return trimmed;
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      (uri.host != 'imge.kugou.com' && uri.host != 'imgessl.kugou.com')) {
    return trimmed;
  }
  final segments = uri.pathSegments;
  final index = segments.indexOf('stdmusic');
  if (index < 0 || index + 1 >= segments.length) return trimmed;
  final size = int.tryParse(segments[index + 1]);
  if (size == null || size >= 1440) return trimmed;
  final upgraded = List<String>.of(segments);
  upgraded[index + 1] = '1440';
  return uri.replace(pathSegments: upgraded).toString();
}

/// 保存器歌曲封面：收藏/搜索列表用缩略图，播放条与展开播放页用高清档。
/// 无封面或加载失败时显示与主题协调的音符占位，不把网络错误抛给页面。
class SaverSongArtwork extends StatelessWidget {
  const SaverSongArtwork({
    super.key,
    required this.artworkUri,
    required this.size,
    this.borderRadius = 12,
    this.highResolution = false,
    this.iconSize,
  });

  final String? artworkUri;
  final double size;
  final double borderRadius;
  final bool highResolution;
  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(borderRadius);
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.secondaryContainer,
            scheme.primaryContainer.withValues(alpha: 0.85),
          ],
        ),
      ),
      alignment: Alignment.center,
      child: Icon(
        Icons.music_note_rounded,
        size: iconSize ?? (size * 0.46).clamp(16.0, 72.0).toDouble(),
        color: scheme.onSecondaryContainer,
      ),
    );
    final url = saverArtworkDisplayUri(artworkUri, highResolution: highResolution);
    if (url == null) {
      return SizedBox(width: size, height: size, child: fallback);
    }
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final decode = (size * dpr).round().clamp(64, 1600).toInt();
    return SizedBox(
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: radius,
        child: CachedNetworkImage(
          key: ValueKey<String>(url),
          imageUrl: url,
          width: size,
          height: size,
          fit: BoxFit.cover,
          memCacheWidth: decode,
          memCacheHeight: decode,
          fadeInDuration: const Duration(milliseconds: 160),
          placeholder: (_, _) => fallback,
          errorWidget: (_, _, _) => fallback,
        ),
      ),
    );
  }
}

/// 列表用歌曲缩略图：与旧列表的圆形占位不同，这里显示真实专辑封面；
/// 当前播放/解析中时在右下角叠加小状态徽标，保留原有播放态辨识度。
class SaverSongThumbnail extends StatelessWidget {
  const SaverSongThumbnail({
    super.key,
    required this.artworkUri,
    this.size = 52,
    this.isCurrent = false,
    this.isPlaying = false,
    this.isResolving = false,
  });

  final String? artworkUri;
  final double size;
  final bool isCurrent;
  final bool isPlaying;
  final bool isResolving;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          SaverSongArtwork(
            artworkUri: artworkUri,
            size: size,
            borderRadius: 13,
            iconSize: size * 0.42,
          ),
          if (isCurrent)
            Positioned(
              right: -3,
              bottom: -3,
              child: Container(
                width: 21,
                height: 21,
                decoration: BoxDecoration(
                  color: scheme.primary,
                  shape: BoxShape.circle,
                  border: Border.all(color: scheme.surface, width: 2),
                ),
                alignment: Alignment.center,
                child: isResolving
                    ? SizedBox(
                        width: 10,
                        height: 10,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.6,
                          color: scheme.onPrimary,
                        ),
                      )
                    : Icon(
                        isPlaying
                            ? Icons.graphic_eq_rounded
                            : Icons.music_note_rounded,
                        size: 12,
                        color: scheme.onPrimary,
                      ),
              ),
            ),
        ],
      ),
    );
  }
}
