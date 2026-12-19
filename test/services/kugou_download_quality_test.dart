import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/services/kugou_api/kugou_download_quality.dart';

Map<String, dynamic> _respWithQualityVip(List<Map<String, dynamic>> qualities) => {
  'status': 1,
  'data': [
    {
      'hash': 'ABC',
      'relate_goods': [
        {'quality': 'high'},
        {'quality': 'viper_tape'},
      ],
    },
  ],
  'quality_vip': [
    {'hash': 'abc', 'qualities': qualities},
  ],
};

void main() {
  group('KugouDownloadQuality 目录', () {
    test('固定五档且从高到低；未验证特殊档位不开放下载', () {
      expect(
        KugouDownloadQuality.catalog.map((q) => q.code).toList(),
        ['viper_tape', 'high', 'flac', '320', '128'],
      );
      expect(KugouDownloadQuality.byCode('viper_atmos'), isNull);
      expect(KugouDownloadQuality.byCode('viper_clear'), isNull);
      expect(KugouDownloadQuality.byCode('super'), isNull);
      expect(KugouDownloadQuality.byCode('multitrack'), isNull);
    });

    test('别名归一化，未知值不冒充高档', () {
      expect(KugouDownloadQuality.normalizeCode('HI-RES'), 'high');
      expect(KugouDownloadQuality.normalizeCode(' SQ '), 'flac');
      expect(KugouDownloadQuality.normalizeCode('lossless'), 'flac');
      expect(KugouDownloadQuality.normalizeCode('wav'), 'wav');
      expect(KugouDownloadQuality.byCode('wav'), isNull);
    });
  });

  group('原始 quality_vip 解析', () {
    test('只有 exists 且 obtainable 才可点选；试听与未知不当作可下载', () {
      final caps = KugouQualityCapabilities.parse(
        _respWithQualityVip([
          {
            'quality': 'viper_tape',
            'exists': 1,
            'obtainable': 1,
            'need_vip': 1,
            'require_vip_type': 'suvip',
            'size_text': '145.2M',
            'extname': 'flac',
          },
          {'quality': 'viper_atmos', 'exists': 1, 'obtainable': 1},
          {'quality': 'high', 'exists': 1, 'obtainable': 0},
          {'quality': 'flac', 'exists': 1, 'obtainable': 0, 'free_listen': 1},
          {'quality': '320', 'exists': 1},
          {'quality': '128', 'exists': 1, 'obtainable': 1},
        ]),
        'abc',
      );
      expect(caps.source, 'quality_vip');
      expect(caps.hasSelectable, isTrue);
      expect(caps.selectableOptions.map((o) => o.quality), ['viper_tape', '128']);
      expect(caps.bestDownloadable, 'viper_tape');
      expect(caps.downloadOptions.map((o) => o.quality), [
        'viper_tape',
        'high',
        'flac',
        '320',
        '128',
      ]);

      final tape = caps.optionFor('viper_tape')!;
      expect(tape.selectable, isTrue);
      expect(tape.detailText, 'FLAC · 145.2M');
      expect(tape.statusText, '账号可获取');

      final high = caps.optionFor('high')!;
      expect(high.selectable, isFalse);
      expect(high.statusText, contains('当前账号不可获取'));

      final flac = caps.optionFor('flac')!;
      expect(flac.freeListen, isTrue);
      expect(flac.selectable, isFalse, reason: '试听权益不能当作完整下载');
      expect(flac.statusText, contains('仅可试听'));

      final q320 = caps.optionFor('320')!;
      expect(q320.obtainable, isNull);
      expect(q320.selectable, isFalse);
      expect(q320.statusText, contains('无法确认'));

      // 全景声虽可获取，但不是已验证可下载档位，不进入下载面板。
      expect(caps.downloadOptions.any((o) => o.quality == 'viper_atmos'), isFalse);
    });

    test('UTF-8 JSON 字符串形式的 quality_vip 也能解析', () {
      final raw = _respWithQualityVip([
        {'quality': 'flac', 'exists': 1, 'obtainable': 1},
      ]);
      raw['quality_vip'] = jsonEncode(raw['quality_vip']);
      final caps = KugouQualityCapabilities.parse(raw, 'abc');
      expect(caps.selectableOptions.map((o) => o.quality), ['flac']);
    });
  });

  group('Rust 注入的 quality_capabilities 解析', () {
    test('优先读取规范化结果，仍只开放已验证的五档', () {
      final resp = <String, dynamic>{
        'status': 1,
        'quality_capabilities': {
          'schema': 1,
          'source': 'quality_vip',
          'songs': [
            {
              'hash': 'abc',
              'best_quality': 'viper_tape',
              'best_downloadable': 'viper_tape',
              'options': [
                {
                  'quality': 'viper_tape',
                  'label': '蝰蛇母带',
                  'reported': true,
                  'exists': true,
                  'obtainable': true,
                  'free_listen': false,
                  'require_vip_type': 'suvip',
                  'size_text': '145.2M',
                  'container': 'flac',
                  'downloadable': true,
                  'selectable': true,
                  'reason': 'available',
                },
                {
                  'quality': 'viper_clear',
                  'label': '蝰蛇超清',
                  'reported': true,
                  'exists': true,
                  'obtainable': true,
                  'downloadable': false,
                  'selectable': false,
                  'reason': 'unsupported_tier',
                },
                {
                  'quality': 'high',
                  'label': 'Hi-Res',
                  'reported': true,
                  'exists': true,
                  'obtainable': false,
                  'require_vip_type': 'concept',
                  'downloadable': true,
                  'selectable': false,
                  'reason': 'not_obtainable',
                },
              ],
            },
          ],
        },
      };
      final caps = KugouQualityCapabilities.parse(resp, 'ABC');
      expect(caps.source, 'quality_vip');
      expect(caps.selectableOptions.map((o) => o.quality), ['viper_tape']);
      expect(caps.downloadOptions.length, 5);
      expect(caps.downloadOptions.first.selectable, isTrue);
      expect(caps.optionFor('high')!.statusText, contains('概念版 VIP'));
      expect(caps.optionFor('flac')!.reason, 'not_reported');
      expect(caps.optionFor('viper_clear'), isNotNull);
      expect(caps.downloadOptions.any((o) => o.quality == 'viper_clear'), isFalse);
    });

    test('缺少 obtainable 或伪造 selectable 时不放行', () {
      final resp = <String, dynamic>{
        'quality_capabilities': {
          'source': 'quality_vip',
          'songs': [
            {
              'hash': 'h',
              'options': [
                {
                  'quality': 'viper_tape',
                  'exists': true,
                  'obtainable': false,
                  'downloadable': true,
                  'selectable': true,
                  'reason': 'available',
                },
                {'quality': 'high', 'exists': true},
                {'quality': 'viper_atmos', 'exists': true, 'obtainable': true},
              ],
            },
          ],
        },
      };
      final caps = KugouQualityCapabilities.parse(resp, 'h');
      expect(caps.hasSelectable, isFalse);
      expect(caps.optionFor('viper_tape')!.selectable, isFalse);
      expect(caps.optionFor('high')!.selectable, isFalse);
      expect(caps.optionFor('viper_atmos')!.selectable, isFalse);
    });
  });

  group('兼容与失败路径', () {
    test('只有 relate_goods 时只报告歌曲有该档，不声称账号可下载', () {
      final caps = KugouQualityCapabilities.parse(
        {
          'status': 1,
          'data': [
            {
              'hash': 'H1',
              'relate_goods': [
                {'quality': 'high'},
                {'quality': 'flac'},
              ],
            },
          ],
        },
        'h1',
      );
      expect(caps.source, 'relate_goods');
      expect(caps.hasSelectable, isFalse);
      expect(caps.optionFor('high')!.exists, isTrue);
      expect(caps.optionFor('high')!.obtainable, isNull);
      expect(caps.optionFor('high')!.selectable, isFalse);
      expect(caps.downloadOptions.length, 5);
    });

    test('hash 不匹配、空响应、非法响应均为不可用且不崩溃', () {
      final resp = _respWithQualityVip([
        {'quality': 'flac', 'exists': 1, 'obtainable': 1},
      ]);
      expect(KugouQualityCapabilities.parse(resp, 'different').hasSelectable, isFalse);
      expect(KugouQualityCapabilities.parse(null, 'abc').source, 'unavailable');
      expect(KugouQualityCapabilities.parse(<String, dynamic>{}, 'abc').source, 'unavailable');
      expect(
        KugouQualityCapabilities.parse({'quality_capabilities': 'bad'}, 'abc').hasSelectable,
        isFalse,
      );
    });
  });
}
