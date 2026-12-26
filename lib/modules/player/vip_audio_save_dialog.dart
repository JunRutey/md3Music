import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, debugPrint;
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import '../../core/services/vip_audio_save_service.dart';
import '../../data/models/song.dart';
import '../../services/kugou_api/kugou_download_quality.dart';

/// 打开 VIP 音频保存对话框：先查询可用音质，必须由用户手动点选并确认后
/// 才会发起取流与下载；打开对话框本身不会自动下载任何档位。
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

  void _startDownload() {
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
        final bool choosing = !_flowStarted;
        return PopScope(
          canPop: !busy,
          child: Dialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(28),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 460,
                maxHeight: MediaQuery.sizeOf(context).height * 0.86,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          choosing ? Icons.high_quality_outlined : Icons.save_alt_rounded,
                          color: cs.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            choosing ? '选择下载音质' : '保存音频',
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
                    else if (choosing)
                      _buildPicker(tt, cs)
                    else
                      _buildStage(stage, tt, cs),
                    const SizedBox(height: 16),
                    _buildActions(context, choosing, busy, stage),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPicker(TextTheme tt, ColorScheme cs) {
    if (_loadingOptions) {
      return Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text('正在用当前账号核验本歌曲实际可下载的音质…', style: tt.bodyMedium),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '请选择本次要下载的档位。不会自动取最高档；核验只解析地址、不下载音频，点「开始下载」后才会保存文件。',
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
        if (_optionsError != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cs.errorContainer.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline_rounded, color: cs.error, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _optionsError!,
                    style: tt.bodySmall?.copyWith(color: cs.error),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        for (final option in _options)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _buildOptionTile(option, tt, cs),
          ),
        if (_optionsError == null && _options.every((o) => !o.selectable)) ...[
          const SizedBox(height: 4),
          Text(
            '当前没有可点选的音质档位，请重试查询或检查账号凭证。',
            style: tt.bodySmall?.copyWith(color: cs.error),
          ),
        ],
      ],
    );
  }

  Widget _buildOptionTile(KugouQualityOption option, TextTheme tt, ColorScheme cs) {
    final spec = KugouDownloadQuality.byCode(option.quality);
    final label = spec?.label ?? option.label;
    final selectable = option.selectable && spec != null;
    final selected = selectable && _selectedQuality == option.quality;
    final detail = option.detailText;
    final dspNotice = option.dspNotice ??
        (spec?.requiresClientDsp == true
            ? KugouDownloadQuality.dspRawDecodeNotice
            : null);
    final foreground = selectable ? cs.onSurface : cs.onSurfaceVariant;
    return Material(
      color: selectable
          ? (selected ? cs.primaryContainer : cs.surfaceContainerLow)
          : cs.surfaceContainerLowest.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey<String>('vip-download-quality-${option.quality}'),
        borderRadius: BorderRadius.circular(16),
        onTap: selectable
            ? () => setState(() => _selectedQuality = option.quality)
            : null,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected
                  ? cs.primary
                  : (selectable ? cs.outlineVariant : cs.outlineVariant.withValues(alpha: 0.45)),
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
                  color: selected ? cs.primary : (selectable ? cs.onSurfaceVariant : cs.outline),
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
                            label,
                            style: tt.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: foreground,
                            ),
                          ),
                        ),
                        if (detail != null && selectable) ...[
                          const SizedBox(width: 8),
                          Text(
                            detail,
                            style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      selectable ? (spec?.description ?? '') : option.statusText,
                      style: tt.bodySmall?.copyWith(
                        color: selectable ? cs.onSurfaceVariant : cs.outline,
                        height: 1.35,
                      ),
                    ),
                    if (selectable && dspNotice != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        dspNotice,
                        key: ValueKey<String>(
                          'vip-download-dsp-${option.quality}',
                        ),
                        style: tt.bodySmall?.copyWith(
                          color: cs.tertiary,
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

  Widget _buildActions(
    BuildContext context,
    bool choosing,
    bool busy,
    VipAudioSaveStage stage,
  ) {
    if (choosing) {
      return Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        runSpacing: 4,
        children: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          if (!_loadingOptions && _optionsError != null)
            TextButton(
              onPressed: () => unawaited(_loadOptions()),
              child: const Text('重试查询'),
            ),
          FilledButton(
            key: const ValueKey<String>('vip-download-start'),
            onPressed: _loadingOptions || _optionsError != null || _selectedQuality == null
                ? null
                : _startDownload,
            child: const Text('开始下载'),
          ),
        ],
      );
    }
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 4,
      children: [
        if (busy && stage != VipAudioSaveStage.publishing)
          TextButton(
            onPressed: _service.cancel,
            child: const Text('取消'),
          ),
        if (!busy) ...[
          if (stage == VipAudioSaveStage.failed || stage == VipAudioSaveStage.canceled) ...[
            TextButton(
              onPressed: () => unawaited(_loadOptions()),
              child: const Text('重新选择音质'),
            ),
            TextButton(
              onPressed: _selectedQuality == null ? null : _retry,
              child: const Text('重试'),
            ),
          ],
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('完成'),
          ),
        ],
      ],
    );
  }

  Widget _buildStage(VipAudioSaveStage stage, TextTheme tt, ColorScheme cs) {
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
                '正在获取所选「${_selectedLabel()}」的音频地址…',
                style: tt.bodyMedium,
              ),
            ),
          ],
        );
      case VipAudioSaveStage.downloading:
        final double? progress = _service.progress;
        final String label = _service.qualityLabel ?? _selectedLabel();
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
              '已按你选择的档位取流，不会自动切换档位；原始音频直接写入本机，不转码、不二次压缩。',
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
                    '已保存 ${_service.qualityLabel ?? _selectedLabel()}',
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
