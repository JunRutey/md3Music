import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';

void main() {
  group('蝰蛇母带音质降级链', () {
    test('viper_tape 从母带逐级退到标准', () {
      expect(
        KugouApiClient.downgradeChain(KugouQuality.viperTape),
        [
          KugouQuality.viperTape,
          KugouQuality.hires,
          KugouQuality.lossless,
          KugouQuality.high,
          KugouQuality.standard,
        ],
      );
    });

    test('既有档位降级链不回退', () {
      expect(
        KugouApiClient.downgradeChain(KugouQuality.hires),
        [KugouQuality.hires, KugouQuality.lossless, KugouQuality.high, KugouQuality.standard],
      );
      expect(
        KugouApiClient.downgradeChain(KugouQuality.lossless),
        [KugouQuality.lossless, KugouQuality.high, KugouQuality.standard],
      );
      expect(
        KugouApiClient.downgradeChain(KugouQuality.high),
        [KugouQuality.high, KugouQuality.standard],
      );
      expect(KugouApiClient.downgradeChain(KugouQuality.standard), [KugouQuality.standard]);
    });

    test('音质排序：母带 > Hi-Res > 无损 > 320 > 128', () {
      // 数值对齐上游 v0.4.0 SPECS.priority。
      expect(KugouApiClient.qualityRank(KugouQuality.viperTape), 900);
      expect(KugouApiClient.qualityRank(KugouQuality.viperAtmos3), 850);
      expect(KugouApiClient.qualityRank(KugouQuality.viperAtmos), 800);
      expect(KugouApiClient.qualityRank(KugouQuality.viperHifi), 750);
      expect(KugouApiClient.qualityRank(KugouQuality.viperClear), 700);
      expect(KugouApiClient.qualityRank(KugouQuality.superQuality), 650);
      expect(KugouApiClient.qualityRank(KugouQuality.hires), 500);
      expect(KugouApiClient.qualityRank(KugouQuality.lossless), 400);
      expect(KugouApiClient.qualityRank(KugouQuality.high), 300);
      expect(KugouApiClient.qualityRank(KugouQuality.standard), 200);
      expect(KugouApiClient.qualityRank('HI-RES'), 500);
      expect(KugouApiClient.qualityRank('atmos3'), 850);
      expect(KugouApiClient.qualityRank('wav'), -1);
    });

    test('新档位/别名按上游 fallback_chain 降级，未知值只回退标准', () {
      expect(
        KugouApiClient.downgradeChain('viper_hifi'),
        ['viper_hifi', 'high', 'flac', '320', '128'],
      );
      expect(
        KugouApiClient.downgradeChain('atmos3'),
        ['viper_atmos3', 'high', 'flac', '320', '128'],
      );
      expect(
        KugouApiClient.downgradeChain('viper-clear2'),
        ['viper_clear', 'high', 'flac', '320', '128'],
      );
      expect(
        KugouApiClient.downgradeChain('super'),
        ['super', 'high', 'flac', '320', '128'],
      );
      expect(
        KugouApiClient.downgradeChain('hi-res'),
        ['high', 'flac', '320', '128'],
      );
      expect(KugouApiClient.downgradeChain('hq'), ['320', '128']);
      expect(KugouApiClient.downgradeChain('wav'), ['128']);
    });

    test('VIP 高品质落盘只接受无损及以上', () {
      expect(KugouApiClient.isLosslessOrBetter(KugouQuality.viperTape), isTrue);
      expect(KugouApiClient.isLosslessOrBetter(KugouQuality.hires), isTrue);
      expect(KugouApiClient.isLosslessOrBetter(KugouQuality.lossless), isTrue);
      expect(KugouApiClient.isLosslessOrBetter(KugouQuality.high), isFalse);
      expect(KugouApiClient.isLosslessOrBetter(KugouQuality.standard), isFalse);
      // v0.4.0：super/蝰蛇HiFi/超清等优先级虽高于 high，但非无损档。
      expect(KugouApiClient.isLosslessOrBetter(KugouQuality.superQuality), isFalse);
      expect(KugouApiClient.isLosslessOrBetter(KugouQuality.viperHifi), isFalse);
      expect(KugouApiClient.isLosslessOrBetter(KugouQuality.viperClear), isFalse);
      expect(KugouApiClient.isLosslessOrBetter('hi-res'), isTrue);
    });
  });

  group('蝰蛇母带标签', () {
    test('labelOf 返回中文标签', () {
      expect(KugouQuality.labelOf(KugouQuality.viperTape), '蝰蛇母带');
    });

    test('v0.4.0 标签与 type_id 对齐上游 SPECS', () {
      expect(KugouQuality.labels[KugouQuality.high], '高品音质');
      expect(KugouQuality.labels[KugouQuality.superQuality], 'Hi-Res(super)');
      expect(KugouQuality.labels[KugouQuality.viperHifi], '蝰蛇HiFi');
      expect(KugouQuality.labels[KugouQuality.viperAtmos3], '蝰蛇全景声3.0');
      expect(KugouQuality.typeIdOf(KugouQuality.viperTape), 30);
      expect(KugouQuality.typeIdOf(KugouQuality.viperHifi), 53);
      expect(KugouQuality.typeIdOf(KugouQuality.viperAtmos3), 99);
      expect(KugouQuality.typeIdOf(KugouQuality.high), 2);
      // typeIdOf/labelOf 先按上游别名归一。
      expect(KugouQuality.typeIdOf('viper_clear2'), 33);
      expect(KugouQuality.typeIdOf('viper-clear2'), 33);
      expect(KugouQuality.typeIdOf('atmos3'), 99);
      expect(KugouQuality.typeIdOf('hi-res'), 4);
      expect(KugouQuality.typeIdOf('wav'), isNull);
      expect(KugouQuality.labelOf('viper_clear2'), '蝰蛇超清');
      expect(KugouQuality.labelOf('hi-res'), 'Hi-Res');
      expect(KugouQuality.labelOf('unknown'), '未知音质');
      expect(KugouQuality.labelOf('wav'), '未知音质');
    });
  });
}
