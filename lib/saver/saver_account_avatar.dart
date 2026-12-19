import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// 保存器账号头像：优先显示酷狗头像，缺失或加载失败时退回账号图标。
class SaverAccountAvatar extends StatelessWidget {
  const SaverAccountAvatar({
    super.key,
    required this.avatarUrl,
    this.radius = 18,
    this.fallbackIcon = Icons.person_rounded,
  });

  final String? avatarUrl;
  final double radius;
  final IconData fallbackIcon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final size = radius * 2;
    final fallback = Icon(
      fallbackIcon,
      size: radius * 1.12,
      color: scheme.onPrimaryContainer,
    );
    final url = avatarUrl?.trim();
    return CircleAvatar(
      radius: radius,
      backgroundColor: scheme.primaryContainer,
      child: url == null || url.isEmpty
          ? fallback
          : ClipOval(
              child: CachedNetworkImage(
                key: ValueKey<String>(url),
                imageUrl: url,
                width: size,
                height: size,
                fit: BoxFit.cover,
                memCacheWidth: (size * 3).round(),
                memCacheHeight: (size * 3).round(),
                fadeInDuration: const Duration(milliseconds: 120),
                placeholder: (_, _) => fallback,
                errorWidget: (_, _, _) => fallback,
              ),
            ),
    );
  }
}
