import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import '../../core/services/vip_audio_save_service.dart';
import '../../data/models/song.dart';

/// 打开 VIP 高品质音频保存对话框；打开即开始解析并下载。
Future<void> showVipAudioSaveDialog(
  BuildContext context, {
  required Song song,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => VipAudioSaveDialog(song: song),
  );
}

class VipAudioSaveDialog extends StatefulWidget {
  const VipAudioSaveDialog({super.key, required this.song});

  final Song song;

  @override
  State<VipAudioSaveDialog> createState() => _VipAudioSaveDialogState();
}

class _VipAudioSaveDialogState extends State<VipAudioSaveDialog> {
  final VipAudioSaveService _service = VipAudioSaveService.instance;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _started) return;
      _started = true;
      unawaited(_service.saveSong(widget.song));
    });
  }

  void _retry() {
    unawaited(_service.saveSong(widget.song));
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    final mb = kb / 1024;
    if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
    return '${(mb / 1024).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextTheme tt = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final VipAudioSaveStage stage = _service.stage;
        final bool busy = _service.isBusy;
        final bool belongsToThisSong =
            _service.songId == null || _service.songId == widget.song.id;
        return PopScope(
          canPop: !busy,
          child: Dialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(28),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.high_quality_outlined, color: cs.primary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '保存高品质音频',
                            style: tt.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      widget.song.displayName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: tt.titleSmall,
                    ),
                    if (widget.song.artist.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        widget.song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    if (!belongsToThisSong)
                      Text(
                        '当前有其他音频正在保存，请稍候再试。',
                        style: tt.bodyMedium,
                      )
                    else
                      _buildStage(context, stage, tt, cs),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (busy && stage != VipAudioSaveStage.publishing)
                          TextButton(
                            onPressed: _service.cancel,
                            child: const Text('取消'),
                          ),
                        if (!busy) ...[
                          if (stage == VipAudioSaveStage.failed ||
                              stage == VipAudioSaveStage.canceled)
                            TextButton(
                              onPressed: _retry,
                              child: const Text('重试'),
                            ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('完成'),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildStage(
    BuildContext context,
    VipAudioSaveStage stage,
    TextTheme tt,
    ColorScheme cs,
  ) {
    switch (stage) {
      case VipAudioSaveStage.idle:
      case VipAudioSaveStage.resolving:
        return Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '正在确认 VIP 权益并获取母带 / Hi-Res / 无损音频地址…',
                style: tt.bodyMedium,
              ),
            ),
          ],
        );
      case VipAudioSaveStage.downloading:
        final double? progress = _service.progress;
        final String label = _service.qualityLabel ?? '高品质音频';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('正在保存 $label…', style: tt.bodyMedium),
            const SizedBox(height: 10),
            LinearProgressIndicator(value: progress),
            const SizedBox(height: 8),
            Text(
              progress == null
                  ? '已下载 ${_formatBytes(_service.receivedBytes)}'
                  : '${(progress * 100).toStringAsFixed(0)}% · '
                        '${_formatBytes(_service.receivedBytes)} / '
                        '${_formatBytes(_service.totalBytes)}',
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Text(
              '原始音频直接写入本机，不转码、不二次压缩。',
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
        );
      case VipAudioSaveStage.publishing:
        return Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                defaultTargetPlatform == TargetPlatform.android
                    ? '正在写入系统音乐库…'
                    : '正在写入下载目录…',
                style: tt.bodyMedium,
              ),
            ),
          ],
        );
      case VipAudioSaveStage.completed:
        final bool isAndroid =
            defaultTargetPlatform == TargetPlatform.android;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.check_circle_outline, color: cs.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '已保存 ${_service.qualityLabel ?? '高品质音频'}',
                    style: tt.titleSmall?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (_service.fileName != null)
              Text(_service.fileName!, style: tt.bodyMedium),
            const SizedBox(height: 6),
            Text(
              isAndroid
                  ? '位置：系统音乐库 / Music/MD3Music，第三方播放器可扫描到。'
                  : '位置：下载目录 / MD3Music，第三方播放器可直接打开。',
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
            if (!isAndroid && _service.savedPath != null) ...[
              const SizedBox(height: 6),
              SelectableText(
                _service.savedPath!,
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
            const SizedBox(height: 6),
            Text(
              '仅限当前 VIP 账号个人离线收听，请勿传播或用于商业用途。',
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
        );
      case VipAudioSaveStage.failed:
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline, color: cs.error),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _service.error ?? '保存失败，请稍后重试',
                style: tt.bodyMedium?.copyWith(color: cs.error),
              ),
            ),
          ],
        );
      case VipAudioSaveStage.canceled:
        return Text('已取消保存。', style: tt.bodyMedium);
    }
  }
}
