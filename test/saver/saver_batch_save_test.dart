import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/vip_audio_save_service.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/saver/saver_batch_save.dart';

Song _song(String id) => Song(
  id: id,
  title: '歌曲$id',
  artist: '歌手$id',
  album: '专辑',
  duration: const Duration(minutes: 4),
  isOnline: true,
);

VipAudioSaveResult _ok(String name) => VipAudioSaveResult.success(
  path: '/Music/MD3Music/$name.flac',
  fileName: '$name.flac',
  qualityLabel: '无损音质',
);

void main() {
  group('SaverBatchSaveController', () {
    test('逐首保存，单首失败或异常不阻断后续歌曲，重复歌曲只保存一次', () async {
      final calls = <String>[];
      final qualities = <String?>[];
      final controller = SaverBatchSaveController(
        songs: [_song('1'), _song('2'), _song('3'), _song('1')],
        saveSong: (song, {String? quality}) async {
          calls.add(song.id);
          qualities.add(quality);
          if (song.id == '1') return VipAudioSaveResult.failure('网络中断');
          if (song.id == '2') return _ok('two');
          throw StateError('decoder crashed');
        },
        cancelCurrent: () {},
      );
      addTearDown(controller.dispose);

      expect(controller.total, 3);
      await controller.start(quality: 'flac');

      expect(calls, ['1', '2', '3']);
      expect(qualities, ['flac', 'flac', 'flac']);
      expect(controller.selectedQuality, 'flac');
      expect(controller.running, isFalse);
      expect(controller.completedCount, 1);
      expect(controller.failedCount, 2);
      expect(controller.canceledCount, 0);
      expect(controller.skippedCount, 0);
      expect(controller.finishedCount, 3);
      expect(controller.progress, 1.0);
      expect(controller.entries.map((e) => e.state), [
        SaverBatchItemState.failed,
        SaverBatchItemState.completed,
        SaverBatchItemState.failed,
      ]);
      expect(controller.entries[0].error, '网络中断');
      expect(controller.entries[1].qualityLabel, '无损音质');
      expect(controller.entries[1].fileName, 'two.flac');
      expect(controller.entries[2].error, '保存失败，请稍后重试');
      expect(controller.failures.map((e) => e.song.id), ['1', '3']);
      expect(controller.currentEntry, isNull);
    });

    test('停止时取消当前歌曲，尚未开始的条目标记为未开始且不再调用保存', () async {
      final startedSecond = Completer<void>();
      final cancelSecond = Completer<VipAudioSaveResult>();
      final calls = <String>[];
      final qualities = <String?>[];
      var cancelCalls = 0;
      final controller = SaverBatchSaveController(
        songs: [_song('1'), _song('2'), _song('3')],
        saveSong: (song, {String? quality}) {
          calls.add(song.id);
          qualities.add(quality);
          if (song.id == '1') return Future.value(_ok('one'));
          startedSecond.complete();
          return cancelSecond.future;
        },
        cancelCurrent: () {
          cancelCalls++;
          if (!cancelSecond.isCompleted) {
            cancelSecond.complete(VipAudioSaveResult.canceled());
          }
        },
      );
      addTearDown(controller.dispose);

      final run = controller.start(quality: '320');
      await startedSecond.future;
      expect(controller.running, isTrue);
      expect(controller.currentEntry?.song.id, '2');
      expect(controller.completedCount, 1);

      controller.requestStop();
      controller.requestStop();
      expect(controller.stopRequested, isTrue);
      expect(cancelCalls, 1);

      await run;
      expect(calls, ['1', '2']);
      expect(qualities, ['320', '320']);
      expect(controller.selectedQuality, '320');
      expect(controller.running, isFalse);
      expect(controller.completedCount, 1);
      expect(controller.canceledCount, 1);
      expect(controller.skippedCount, 1);
      expect(controller.finishedCount, 2);
      expect(controller.entries.map((e) => e.state), [
        SaverBatchItemState.completed,
        SaverBatchItemState.canceled,
        SaverBatchItemState.skipped,
      ]);
      expect(controller.progress, closeTo(2 / 3, 0.0001));

      // 完成后再次请求停止是空操作。
      controller.requestStop();
      expect(cancelCalls, 1);
    });

    test('释放控制器会取消正在进行的保存，且不再通知已销毁的监听器', () async {
      final started = Completer<void>();
      final pending = Completer<VipAudioSaveResult>();
      var cancelCalls = 0;
      final controller = SaverBatchSaveController(
        songs: [_song('1'), _song('2')],
        saveSong: (song, {String? quality}) {
          started.complete();
          return pending.future;
        },
        cancelCurrent: () {
          cancelCalls++;
          if (!pending.isCompleted) pending.complete(VipAudioSaveResult.canceled());
        },
      );
      var notifications = 0;
      controller.addListener(() => notifications++);
      final run = controller.start(quality: '128');
      await started.future;
      final beforeDispose = notifications;
      controller.dispose();
      expect(cancelCalls, 1);
      await run;
      expect(notifications, beforeDispose);
    });
  });
}
