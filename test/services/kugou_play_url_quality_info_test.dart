import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:md3music/services/kugou_api/kugou_download_quality.dart';

void main() {
  group('KugouPlayUrl quality_info (v0.4.0)', () {
    test('未知档保留判定证据，展示为中文未知音质而不是英文 unknown', () {
      final play = KugouPlayUrl.fromJson({
        'status': 1,
        'data': {
          'url': ['https://cdn.example/opaque'],
          'quality': 'unknown',
          'quality_info': {
            'code': 'unknown',
            'label': '未知音质',
            'type_id': null,
            'requires_client_dsp': false,
            'requested': 'flac',
            'source': 'unknown',
            'confidence': 'unknown',
            'aligned': false,
            'url_index': null,
            'container': 'mp3',
            'bitrate_kbps': null,
            'bit_depth': null,
            'sample_rate': null,
            'reason': 'missing_bitrate_evidence',
          },
        },
      });
      expect(play.quality, 'unknown');
      expect(KugouQuality.labelOf(play.quality), '未知音质');
      final info = play.qualityInfo!;
      expect(info.code, 'unknown');
      expect(info.label, '未知音质');
      expect(info.requested, 'flac');
      expect(info.source, 'unknown');
      expect(info.confidence, 'unknown');
      expect(info.reason, 'missing_bitrate_evidence');
      expect(info.typeId, isNull);
      expect(info.requiresClientDsp, isFalse);
      expect(info.container, 'mp3');
      expect(info.aligned, isFalse);
    });

    test('保留 viper_clear2 精确 requested 与 type_id/DSP/位深采样率', () {
      final play = KugouPlayUrl.fromJson({
        'status': 1,
        'data': {
          'url': ['https://cdn.example/clear.flac'],
          'quality': 'flac',
          'quality_info': {
            'code': 'flac',
            'label': '无损音质',
            'type_id': 3,
            'requires_client_dsp': false,
            'requested': 'viper_clear2',
            'source': 'inferred',
            'confidence': 'high',
            'aligned': true,
            'url_index': 0,
            'container': 'flac',
            'bitrate_kbps': 1411.0,
            'bit_depth': 16,
            'sample_rate': 44100,
            'reason': 'lossless_bitrate_evidence',
          },
        },
      });
      // 顶层 quality 是规范化家族 flac；精确请求原串只在 quality_info.requested。
      expect(play.quality, 'flac');
      expect(KugouDownloadQuality.normalizeCode('viper_clear2'), 'viper_clear');
      expect(KugouQuality.typeIdOf('viper_clear2'), 33);
      final info = play.qualityInfo!;
      expect(info.code, 'flac');
      expect(info.typeId, 3);
      expect(info.requested, 'viper_clear2');
      expect(info.bitrateKbps, 1411.0);
      expect(info.bitDepth, 16);
      expect(info.sampleRate, 44100);
      expect(info.aligned, isTrue);
      expect(info.urlIndex, 0);
      expect(info.reason, 'lossless_bitrate_evidence');
    });

    test('DSP 档位的 requires_client_dsp 原样保留', () {
      final play = KugouPlayUrl.fromJson({
        'status': 1,
        'data': {
          'url': 'https://cdn.example/master.flac',
          'quality': 'viper_tape',
          'quality_info': {
            'code': 'viper_tape',
            'label': '蝰蛇母带',
            'type_id': 30,
            'requires_client_dsp': true,
            'requested': 'viper_tape',
            'source': 'declared',
            'confidence': 'exact',
            'reason': 'single_declared_code',
          },
        },
      });
      expect(play.qualityInfo, isNotNull);
      expect(play.qualityInfo!.typeId, 30);
      expect(play.qualityInfo!.requiresClientDsp, isTrue);
      expect(play.qualityInfo!.requested, 'viper_tape');
    });
  });
}
