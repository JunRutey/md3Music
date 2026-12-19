import 'dart:async';

import 'package:flutter/material.dart';

import '../core/services/vip_audio_save_service.dart';
import '../data/models/song.dart';

/// 弹出极简保存进度框；打开后立即开始解析 → 下载 → 写入系统音乐库。
Future<void> showSaverSaveDialog(
  BuildContext context, {
  required Song song,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => SaverSaveDialog(song: song),
  );
}

class SaverSaveDialog extends StatefulWidget {
  const SaverSaveDialog({super.key, required this.song});

  final Song song;

  @override
  State<SaverSaveDialog> createState() => _SaverSaveDialogState();
}

class _SaverSaveDialogState extends State<SaverSaveDialog> {
  final VipAudioSaveService _service = VipAudioSaveService.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _start();
    });
  }

  void _start() {
    if (_service.isBusy) return;
    unawaited(_service.saveSong(widget.song));
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    final mb = bytes / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final stage = _service.stage == VipAudioSaveStage.idle
            ? VipAudioSaveStage.resolving
            : _service.stage;
        final busy = _service.isBusy || _service.stage == VipAudioSaveStage.idle;
        final song = widget.song;
        return PopScope(
          canPop: !busy,
          child: AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.save_alt_rounded),
                SizedBox(width: 10),
                Expanded(child: Text('保存高品质音频')),
              ],
            ),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(song.displayName, maxLines: 2, overflow: TextOverflow.ellipsis, style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(song.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 20),
                  ..._buildBody(context, stage, scheme, textTheme),
                ],
              ),
            ),
            actions: _buildActions(context, stage, busy),
          ),
        );
      },
    );
  }

  List<Widget> _buildBody(BuildContext context, VipAudioSaveStage stage, ColorScheme scheme, TextTheme textTheme) {
    switch (stage) {
      case VipAudioSaveStage.idle:
      case VipAudioSaveStage.resolving:
        return const [
          LinearProgressIndicator(),
          SizedBox(height: 14),
          Text('正在核对 VIP 凭证并解析无损音源…', textAlign: TextAlign.center),
        ];
      case VipAudioSaveStage.downloading:
        final progress = _service.progress;
        final quality = _service.qualityLabel ?? '高品质';
        final received = _formatBytes(_service.receivedBytes);
        final total = _service.totalBytes > 0 ? ' / ${_formatBytes(_service.totalBytes)}' : '';
        return [
          LinearProgressIndicator(value: progress),
          const SizedBox(height: 14),
          Text(progress == null ? '正在下载 $quality 音频…' : '正在下载 $quality 音频 ${(progress * 100).clamp(0, 100).toStringAsFixed(0)}%', textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text('$received$total', textAlign: TextAlign.center, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        ];
      case VipAudioSaveStage.publishing:
        return const [
          LinearProgressIndicator(),
          SizedBox(height: 14),
          Text('下载完成，正在保存到系统音乐库…', textAlign: TextAlign.center),
        ];
      case VipAudioSaveStage.completed:
        final quality = _service.qualityLabel;
        final fileName = _service.fileName;
        return [
          Icon(Icons.check_circle_rounded, size: 52, color: scheme.primary),
          const SizedBox(height: 12),
          Text('保存成功', textAlign: TextAlign.center, style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          if (quality != null) Text('音质：$quality', textAlign: TextAlign.center),
          if (fileName != null) ...[
            const SizedBox(height: 6),
            SelectableText(fileName, textAlign: TextAlign.center, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          ],
          const SizedBox(height: 12),
          Text('已写入 Music/MD3Music，第三方播放器可直接扫描播放。仅供个人离线使用，请勿传播或商用。', textAlign: TextAlign.center, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        ];
      case VipAudioSaveStage.failed:
        return [
          Icon(Icons.error_outline_rounded, size: 48, color: scheme.error),
          const SizedBox(height: 12),
          Text('保存失败', textAlign: TextAlign.center, style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(_service.error ?? '保存失败，请稍后重试', textAlign: TextAlign.center, style: textTheme.bodyMedium?.copyWith(color: scheme.error)),
        ];
      case VipAudioSaveStage.canceled:
        return const [
          Icon(Icons.cancel_outlined, size: 48),
          SizedBox(height: 12),
          Text('已取消保存', textAlign: TextAlign.center),
        ];
    }
  }

  List<Widget> _buildActions(BuildContext context, VipAudioSaveStage stage, bool busy) {
    final widgets = <Widget>[];
    if (busy && stage != VipAudioSaveStage.publishing) {
      widgets.add(TextButton(onPressed: _service.cancel, child: const Text('取消')));
    }
    if (!busy && (stage == VipAudioSaveStage.failed || stage == VipAudioSaveStage.canceled)) {
      widgets.add(TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('关闭')));
      widgets.add(FilledButton.icon(onPressed: _start, icon: const Icon(Icons.refresh_rounded), label: const Text('重试')));
    } else if (!busy) {
      widgets.add(FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('完成')));
    }
    return widgets;
  }
}
