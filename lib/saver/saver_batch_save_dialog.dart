import 'dart:async';

import 'package:flutter/material.dart';

import '../data/models/song.dart';
import 'saver_batch_save.dart';

/// 弹出批量保存进度框；打开后立即按收藏选择顺序逐首保存。
Future<void> showSaverBatchSaveDialog(
  BuildContext context, {
  required List<Song> songs,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => SaverBatchSaveDialog(songs: songs),
  );
}

class SaverBatchSaveDialog extends StatefulWidget {
  const SaverBatchSaveDialog({super.key, required this.songs});

  final List<Song> songs;

  @override
  State<SaverBatchSaveDialog> createState() => _SaverBatchSaveDialogState();
}

class _SaverBatchSaveDialogState extends State<SaverBatchSaveDialog> {
  late final SaverBatchSaveController _controller;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _controller = SaverBatchSaveController(songs: widget.songs);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _started = true;
      unawaited(_controller.start());
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final running = !_started || _controller.running;
        final total = _controller.total;
        final current = _controller.currentEntry;
        final failures = _controller.failures;
        final finished = _started && !_controller.running;
        final stoppedWithPending =
            _controller.canceledCount > 0 || _controller.skippedCount > 0;
        final allCompleted =
            total > 0 && _controller.completedCount == total && !stoppedWithPending;
        final String resultTitle;
        if (failures.isNotEmpty) {
          resultTitle = '批量保存结束，有 ${failures.length} 首未成功';
        } else if (total == 0) {
          resultTitle = '没有可保存的歌曲';
        } else if (allCompleted) {
          resultTitle = '全部保存成功';
        } else {
          resultTitle = '已停止保存';
        }
        return PopScope(
          canPop: !running,
          child: AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.download_for_offline_rounded),
                SizedBox(width: 10),
                Expanded(child: Text('批量保存收藏')),
              ],
            ),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (running) ...[
                      Text(
                        _controller.stopRequested
                            ? '正在停止当前任务…'
                            : '正在保存 ${(_controller.currentIndex + 1).clamp(0, total)} / $total',
                        style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 10),
                      LinearProgressIndicator(value: _controller.progress),
                      const SizedBox(height: 14),
                      if (current != null) ...[
                        Text(
                          current.song.displayName,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          current.song.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '逐首解析无损及以上音源并写入系统音乐库，请保持网络畅通。',
                          style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ] else ...[
                      Row(
                        children: [
                          Icon(
                            (allCompleted || total == 0) && failures.isEmpty ? Icons.check_circle_rounded : Icons.info_rounded,
                            color: (allCompleted || total == 0) && failures.isEmpty ? scheme.primary : scheme.tertiary,
                            size: 30,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              resultTitle,
                              style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ],
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        Text('成功 ${_controller.completedCount}', style: textTheme.bodySmall?.copyWith(color: scheme.primary)),
                        if (_controller.failedCount > 0) Text('失败 ${_controller.failedCount}', style: textTheme.bodySmall?.copyWith(color: scheme.error)),
                        if (_controller.canceledCount > 0) Text('已取消 ${_controller.canceledCount}', style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                        if (_controller.skippedCount > 0) Text('未开始 ${_controller.skippedCount}', style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                      ],
                    ),
                    if (finished && failures.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 176),
                          child: ListView.separated(
                            shrinkWrap: true,
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            itemCount: failures.length,
                            separatorBuilder: (_, _) => Divider(height: 12, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                            itemBuilder: (context, index) {
                              final entry = failures[index];
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${entry.song.displayName} · ${entry.song.artist}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    entry.error ?? '保存失败',
                                    style: textTheme.bodySmall?.copyWith(color: scheme.error),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '失败歌曲未写入音乐库；可稍后检查网络或 VIP 凭证后重试。',
                        style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              if (running)
                TextButton.icon(
                  onPressed: _started && !_controller.stopRequested ? _controller.requestStop : null,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: Text(_controller.stopRequested ? '正在停止…' : '停止保存'),
                )
              else
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('完成'),
                ),
            ],
          ),
        );
      },
    );
  }
}
