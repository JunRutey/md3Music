import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../core/services/vip_audio_save_service.dart';
import '../data/models/song.dart';
import '../services/kugou_api/kugou_download_quality.dart';

typedef SaverSingleSongSaver =
    Future<VipAudioSaveResult> Function(Song song, {String? quality});
typedef SaverSaveCanceller = void Function();

enum SaverBatchItemState { pending, running, completed, failed, canceled, skipped }

class SaverBatchEntry {
  SaverBatchEntry(this.song);

  final Song song;
  SaverBatchItemState state = SaverBatchItemState.pending;
  String? qualityLabel;
  String? fileName;
  String? savedPath;
  String? error;

  bool get isFinished =>
      state == SaverBatchItemState.completed ||
      state == SaverBatchItemState.failed ||
      state == SaverBatchItemState.canceled ||
      state == SaverBatchItemState.skipped;
}

/// 收藏批量保存队列：逐首复用单曲落盘服务，避免并发下载争抢带宽和写库。
///
/// 只能由页面/对话框创建；每次调用 [start] 按顺序处理一份队列。停止时先
/// 取消当前正在解析/下载的歌曲，之后尚未开始的条目标记为「已跳过」；正在
/// 写入系统音乐库的最后一首会等待落盘完成，不会丢文件。
class SaverBatchSaveController extends ChangeNotifier {
  SaverBatchSaveController({
    required Iterable<Song> songs,
    SaverSingleSongSaver? saveSong,
    SaverSaveCanceller? cancelCurrent,
  }) : _save = saveSong ?? VipAudioSaveService.instance.saveSong,
       _cancelCurrent = cancelCurrent ?? VipAudioSaveService.instance.cancel {
    final seen = <String>{};
    for (final song in songs) {
      if (!seen.add(song.id)) continue;
      _entries.add(SaverBatchEntry(song));
    }
  }

  final SaverSingleSongSaver _save;
  final SaverSaveCanceller _cancelCurrent;
  final List<SaverBatchEntry> _entries = <SaverBatchEntry>[];

  bool _running = false;
  bool _stopRequested = false;
  bool _disposed = false;
  int _currentIndex = -1;
  int _completed = 0;
  int _failed = 0;
  int _canceled = 0;
  String? _quality;

  List<SaverBatchEntry> get entries => UnmodifiableListView(_entries);
  bool get running => _running;
  bool get stopRequested => _stopRequested;
  int get total => _entries.length;
  int get currentIndex => _currentIndex;
  int get completedCount => _completed;
  int get failedCount => _failed;
  int get canceledCount => _canceled;
  int get skippedCount =>
      _entries.where((e) => e.state == SaverBatchItemState.skipped).length;
  /// 用户为本批手动选择的音质；开始前为 null，不设默认最高档。
  String? get selectedQuality => _quality;

  /// 已出结果（成功失败取消）的数量；跳过的不计。
  int get finishedCount => _completed + _failed + _canceled;

  SaverBatchEntry? get currentEntry {
    final index = _currentIndex;
    if (index < 0 || index >= _entries.length) return null;
    return _entries[index];
  }

  List<SaverBatchEntry> get failures => List<SaverBatchEntry>.unmodifiable(
    _entries.where((e) => e.state == SaverBatchItemState.failed),
  );

  double get progress {
    if (_entries.isEmpty) return 0;
    return (finishedCount / _entries.length).clamp(0.0, 1.0);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start({required String quality}) async {
    if (_running || _disposed || _entries.isEmpty) return;
    _quality = KugouDownloadQuality.normalizeCode(quality);
    _running = true;
    _stopRequested = false;
    _notify();
    try {
      for (var i = 0; i < _entries.length; i++) {
        if (_stopRequested || _disposed) break;
        final entry = _entries[i];
        _currentIndex = i;
        entry.state = SaverBatchItemState.running;
        _notify();
        VipAudioSaveResult result;
        try {
          result = await _save(entry.song, quality: _quality);
        } catch (e) {
          debugPrint('[SaverBatchSave] 保存失败: $e');
          result = VipAudioSaveResult.failure('保存失败，请稍后重试');
        }
        if (_disposed) return;
        if (result.success) {
          entry.state = SaverBatchItemState.completed;
          entry.qualityLabel = result.qualityLabel;
          entry.fileName = result.fileName;
          entry.savedPath = result.path;
          _completed++;
        } else if (result.canceled) {
          entry.state = SaverBatchItemState.canceled;
          entry.error = '已取消';
          _canceled++;
          _stopRequested = true;
        } else {
          entry.state = SaverBatchItemState.failed;
          entry.error = result.error ?? '保存失败，请稍后重试';
          _failed++;
        }
        _notify();
      }
    } finally {
      if (!_disposed) {
        for (final entry in _entries) {
          if (entry.state == SaverBatchItemState.pending) {
            entry.state = SaverBatchItemState.skipped;
          }
        }
        _running = false;
        _currentIndex = -1;
        _notify();
      }
    }
  }

  /// 请求停止队列。空闲时无操作。
  void requestStop() {
    if (!_running || _disposed) return;
    if (_stopRequested) return;
    _stopRequested = true;
    _notify();
    try {
      _cancelCurrent();
    } catch (e) {
      debugPrint('[SaverBatchSave] 取消当前任务失败: $e');
    }
  }

  @override
  void dispose() {
    if (_running) {
      try {
        _cancelCurrent();
      } catch (_) {}
    }
    _disposed = true;
    super.dispose();
  }
}
