import 'dart:async';

import 'package:flutter/material.dart';

import '../core/services/vip_audio_save_service.dart';
import '../data/models/song.dart';
import '../services/kugou_api/kugou_download_quality.dart';

/// 弹出保存对话框；先展示权益允许的音质列表，用户手动选择并点「开始下载」
/// 后才解析 → 下载 → 写入系统音乐库。打开对话框不会自动开始下载。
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
  bool _loadingOptions = true;
  String? _optionsError;
  List<KugouQualityOption> _options = const <KugouQualityOption>[];
  String? _selectedQuality;
  bool _flowStarted = false;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadOptions());
    });
  }

  Future<void> _loadOptions() async {
    final generation = ++_loadGeneration;
    setState(() {
      _loadingOptions = true;
      _optionsError = null;
      _selectedQuality = null;
      _flowStarted = false;
    });
    VipDownloadOptionsResult result;
    try {
      result = await _service.loadDownloadOptions(widget.song);
    } catch (e) {
      debugPrint('[VipAudioSave] 加载音质列表失败: $e');
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loadingOptions = false;
        _options = const <KugouQualityOption>[];
        _optionsError = '加载音质列表失败，请检查网络后重试';
      });
      return;
    }
    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      _loadingOptions = false;
      _options = result.options;
      _optionsError = result.error;
    });
  }

  void _beginDownload() {
    final quality = _selectedQuality;
    if (quality == null || _loadingOptions || _optionsError != null) return;
    setState(() => _flowStarted = true);
    unawaited(_service.saveSong(widget.song, quality: quality));
  }

  void _retry() {
    final quality = _selectedQuality;
    if (quality == null) return;
    setState(() => _flowStarted = true);
    unawaited(_service.saveSong(widget.song, quality: quality));
  }

  String _selectedLabel() {
    final code = _selectedQuality;
    if (code == null) return '所选音质';
    return KugouDownloadQuality.byCode(code)?.label ?? code;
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
        final stage = _flowStarted ? _service.stage : VipAudioSaveStage.idle;
        final busy = _flowStarted && _service.isBusy;
        final choosing = !_flowStarted;
        final belongs = _service.songId == null || _service.songId == widget.song.id;
        final song = widget.song;
        return PopScope(
          canPop: !busy,
          child: AlertDialog(
            title: Row(
              children: [
                Icon(choosing ? Icons.tune_rounded : Icons.save_alt_rounded),
                const SizedBox(width: 10),
                Expanded(child: Text(choosing ? '选择下载音质' : '保存音频')),
              ],
            ),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(song.displayName, maxLines: 2, overflow: TextOverflow.ellipsis, style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text(song.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                    const SizedBox(height: 18),
                    if (choosing)
                      ..._buildPicker(scheme, textTheme)
                    else if (!belongs)
                      Text('当前有其他音频正在保存，请稍候再试。', style: textTheme.bodyMedium)
                    else
                      ..._buildBody(stage, scheme, textTheme),
                  ],
                ),
              ),
            ),
            actions: _buildActions(context, choosing, busy, stage),
          ),
        );
      },
    );
  }

  List<Widget> _buildPicker(ColorScheme scheme, TextTheme textTheme) {
    if (_loadingOptions) {
      return const [
        LinearProgressIndicator(),
        SizedBox(height: 14),
        Text('正在用当前账号核验本歌曲实际可下载的音质…', textAlign: TextAlign.center),
      ];
    }
    return [
      Text(
        '请手动选择本次下载的音质。不会自动取最高档；核验只解析地址、不下载音频，确认后才会保存文件。',
        style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
      if (_optionsError != null) ...[
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.errorContainer.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(_optionsError!, style: textTheme.bodySmall?.copyWith(color: scheme.error)),
        ),
      ],
      const SizedBox(height: 12),
      for (final option in _options)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _buildOptionTile(option, scheme, textTheme),
        ),
    ];
  }

  Widget _buildOptionTile(KugouQualityOption option, ColorScheme scheme, TextTheme textTheme) {
    final spec = KugouDownloadQuality.byCode(option.quality);
    final selectable = option.selectable && spec != null;
    final selected = selectable && _selectedQuality == option.quality;
    final detail = option.detailText;
    final probeGuidance = option.probeGuidance;
    final dspNotice = option.dspNotice ??
        (spec?.requiresClientDsp == true
            ? KugouDownloadQuality.dspRawDecodeNotice
            : null);
    return Material(
      color: selectable
          ? (selected ? scheme.primaryContainer : scheme.surfaceContainerLow)
          : scheme.surfaceContainerLowest.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey<String>('saver-download-quality-${option.quality}'),
        borderRadius: BorderRadius.circular(14),
        onTap: selectable ? () => setState(() => _selectedQuality = option.quality) : null,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant.withValues(alpha: selectable ? 1 : 0.45),
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  !selectable
                      ? Icons.lock_outline_rounded
                      : selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_unchecked_rounded,
                  size: 21,
                  color: selected ? scheme.primary : (selectable ? scheme.onSurfaceVariant : scheme.outline),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            spec?.label ?? option.label,
                            style: textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: selectable ? scheme.onSurface : scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (detail != null && selectable) ...[
                          const SizedBox(width: 8),
                          Text(detail, style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      selectable ? (spec?.description ?? '') : option.statusText,
                      style: textTheme.bodySmall?.copyWith(
                        color: selectable ? scheme.onSurfaceVariant : scheme.outline,
                        height: 1.35,
                      ),
                    ),
                    if (!selectable && probeGuidance != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        probeGuidance,
                        key: ValueKey<String>(
                          'saver-download-probe-guidance-${option.quality}',
                        ),
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.tertiary,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                        ),
                      ),
                    ],
                    if (selectable && dspNotice != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        dspNotice,
                        key: ValueKey<String>(
                          'saver-download-dsp-${option.quality}',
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

  List<Widget> _buildActions(
    BuildContext context,
    bool choosing,
    bool busy,
    VipAudioSaveStage stage,
  ) {
    if (choosing) {
      return [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
        if (!_loadingOptions && _optionsError != null)
          TextButton(onPressed: () => unawaited(_loadOptions()), child: const Text('重试查询')),
        FilledButton.icon(
          key: const ValueKey<String>('saver-download-start'),
          onPressed: _loadingOptions || _optionsError != null || _selectedQuality == null ? null : _beginDownload,
          icon: const Icon(Icons.download_rounded),
          label: const Text('开始下载'),
        ),
      ];
    }
    final widgets = <Widget>[];
    if (busy && stage != VipAudioSaveStage.publishing) {
      widgets.add(TextButton(onPressed: _service.cancel, child: const Text('取消')));
    }
    if (!busy) {
      if (stage == VipAudioSaveStage.failed || stage == VipAudioSaveStage.canceled) {
        widgets.add(TextButton(onPressed: () => unawaited(_loadOptions()), child: const Text('重新选择音质')));
        widgets.add(TextButton(onPressed: _selectedQuality == null ? null : _retry, child: const Text('重试')));
        widgets.add(FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('关闭')));
      } else {
        widgets.add(FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('完成')));
      }
    }
    return widgets;
  }

  List<Widget> _buildBody(VipAudioSaveStage stage, ColorScheme scheme, TextTheme textTheme) {
    switch (stage) {
      case VipAudioSaveStage.idle:
      case VipAudioSaveStage.resolving:
        return [
          const LinearProgressIndicator(),
          const SizedBox(height: 14),
          Text('正在获取所选「${_selectedLabel()}」的音频地址…', textAlign: TextAlign.center),
        ];
      case VipAudioSaveStage.downloading:
        final progress = _service.progress;
        final quality = _service.qualityLabel ?? _selectedLabel();
        final received = _formatBytes(_service.receivedBytes);
        final total = _service.totalBytes > 0 ? ' / ${_formatBytes(_service.totalBytes)}' : '';
        return [
          LinearProgressIndicator(value: progress),
          const SizedBox(height: 14),
          Text(
            progress == null
                ? '正在下载 $quality 音频…'
                : '正在下载 $quality 音频 ${(progress * 100).clamp(0, 100).toStringAsFixed(0)}%',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),
          Text('$received$total', textAlign: TextAlign.center, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 8),
          Text('仅下载所选档位，不会自动降级或替换音质。', textAlign: TextAlign.center, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        ];
      case VipAudioSaveStage.publishing:
        return const [
          LinearProgressIndicator(),
          SizedBox(height: 14),
          Text('下载完成，正在写入音乐标签并保存到系统音乐库…', textAlign: TextAlign.center),
        ];
      case VipAudioSaveStage.completed:
        final quality = _service.qualityLabel;
        final fileName = _service.fileName;
        final metadataSummary = _service.metadataSummary;
        final metadataWarning = _service.metadataWarning;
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
          if (metadataSummary != null) ...[
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.sell_outlined, size: 16, color: scheme.primary),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '元数据：$metadataSummary',
                    textAlign: TextAlign.center,
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (metadataWarning != null) ...[
            const SizedBox(height: 6),
            Text(
              metadataWarning,
              textAlign: TextAlign.center,
              style: textTheme.bodySmall?.copyWith(color: scheme.tertiary),
            ),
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
}
