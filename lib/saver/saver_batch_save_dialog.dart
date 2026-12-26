import 'dart:async';

import 'package:flutter/material.dart';

import '../data/models/song.dart';
import '../services/kugou_api/kugou_download_quality.dart';
import 'saver_batch_save.dart';

/// 弹出批量保存对话框：先让用户为整批手动选择统一音质，确认后才按收藏选择
/// 顺序逐首保存。打开对话框本身不会自动下载，也不会自动套用最高档。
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
  String? _selectedQuality;

  @override
  void initState() {
    super.initState();
    _controller = SaverBatchSaveController(songs: widget.songs);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _startDownload() {
    final quality = _selectedQuality;
    if (_started || quality == null || _controller.total == 0) return;
    setState(() => _started = true);
    unawaited(_controller.start(quality: quality));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final choosing = !_started;
        final running = _started && _controller.running;
        final total = _controller.total;
        final current = _controller.currentEntry;
        final failures = _controller.failures;
        final finished = _started && !_controller.running;
        final stoppedWithPending =
            _controller.canceledCount > 0 || _controller.skippedCount > 0;
        final allCompleted =
            total > 0 && _controller.completedCount == total && !stoppedWithPending;
        final selectedLabel = _selectedQuality == null
            ? ''
            : (KugouDownloadQuality.byCode(_selectedQuality!)?.label ?? _selectedQuality!);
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
            title: Row(
              children: [
                Icon(choosing ? Icons.tune_rounded : Icons.download_for_offline_rounded),
                const SizedBox(width: 10),
                Expanded(child: Text(choosing ? '选择下载音质' : '批量保存收藏')),
              ],
            ),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (choosing)
                      ..._buildPicker(scheme, textTheme, total)
                    else if (running) ...[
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
                          '已选音质：$selectedLabel。逐首严格按所选档位取流并写入系统音乐库；某首不可用时会记失败，不会自动降级。',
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
                      if (selectedLabel.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text('所选音质：$selectedLabel', style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                      ],
                      const SizedBox(height: 12),
                    ],
                    if (!choosing) ...[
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
                          '失败歌曲未写入音乐库；请确认歌曲是否提供所选音质、账号权益是否有效及网络是否正常。不会自动改用其他档位。',
                          style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
            actions: choosing
                ? [
                    TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
                    FilledButton.icon(
                      key: const ValueKey<String>('batch-download-start'),
                      onPressed: _selectedQuality == null || total == 0 ? null : _startDownload,
                      icon: const Icon(Icons.download_rounded),
                      label: const Text('开始下载'),
                    ),
                  ]
                : [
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

  List<Widget> _buildPicker(ColorScheme scheme, TextTheme textTheme, int total) {
    if (total == 0) {
      return [
        Text('没有可保存的歌曲。', style: textTheme.bodyMedium),
      ];
    }
    return [
      Text(
        '已选 $total 首歌曲。请手动选择本批统一的下载音质；确认前不会取流或下载。',
        style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 6),
      Text(
        '所选档位对每首歌单独校验：某首没有该档或账号不可获取时，该首会失败，不会自动降级。',
        style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
      const SizedBox(height: 12),
      for (final spec in KugouDownloadQuality.catalog)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _buildSpecTile(spec, scheme, textTheme),
        ),
    ];
  }

  Widget _buildSpecTile(
    KugouDownloadQuality spec,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    final selected = _selectedQuality == spec.code;
    return Material(
      color: selected ? scheme.primaryContainer : scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey<String>('batch-download-quality-${spec.code}'),
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() => _selectedQuality = spec.code),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 21,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      spec.label,
                      style: textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      spec.description,
                      style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.35),
                    ),
                    if (spec.requiresClientDsp) ...[
                      const SizedBox(height: 4),
                      Text(
                        KugouDownloadQuality.dspRawDecodeNotice,
                        key: ValueKey<String>(
                          'batch-download-dsp-${spec.code}',
                        ),
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.tertiary,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
