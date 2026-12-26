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
      // v0.4.0：viper_clear2 家族归一到 viper_clear，新增两档不进入下载目录。
      expect(KugouDownloadQuality.normalizeCode('viper_clear2'), 'viper_clear');
      expect(KugouDownloadQuality.normalizeCode('VIPERCLEAR2'), 'viper_clear');
      expect(KugouDownloadQuality.normalizeCode('viper_hifi'), 'viper_hifi');
      expect(KugouDownloadQuality.normalizeCode('atmos3'), 'viper_atmos3');
      expect(KugouDownloadQuality.byCode('viper_hifi'), isNull);
      expect(KugouDownloadQuality.byCode('viper_atmos3'), isNull);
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

    test('v0.4.0 诊断字段与新增档位：只报告、不放行下载，并给出 DSP 边界说明', () {
      final resp = <String, dynamic>{
        'quality_capabilities': {
          'source': 'quality_vip',
          'songs': [
            {
              'hash': 'abc',
              'options': [
                {
                  'quality': 'viper_tape',
                  'label': '蝰蛇母带',
                  'type_id': 30,
                  'default_listen_gate': 'svip_user_type_bit16',
                  'requires_client_dsp': true,
                  'reported': true,
                  'exists': true,
                  'obtainable': true,
                  'need_vip': true,
                  'require_vip_type': 'suvip',
                  'downloadable': true,
                  'selectable': true,
                  'reason': 'available',
                  'size_text': '145.2M',
                  'container': 'flac',
                },
                {
                  'quality': 'viper_atmos3',
                  'label': '蝰蛇全景声3.0',
                  'type_id': 99,
                  'default_listen_gate': 'svip_user_type_bit16',
                  'requires_client_dsp': true,
                  'reported': true,
                  'exists': true,
                  'obtainable': true,
                  'downloadable': false,
                  'selectable': false,
                  'reason': 'unsupported_tier',
                },
                {
                  'quality': 'viper_hifi',
                  'label': '蝰蛇HiFi',
                  'type_id': 53,
                  'requires_client_dsp': true,
                  'reported': true,
                  'exists': true,
                  'obtainable': true,
                  'downloadable': false,
                  'selectable': false,
                  'reason': 'unsupported_tier',
                },
                {
                  'quality': '320',
                  'label': '高品音质',
                  'type_id': 2,
                  'default_listen_gate': 'tier1_open_default',
                  'requires_client_dsp': false,
                  'reported': true,
                  'exists': true,
                  'obtainable': true,
                  'downloadable': true,
                  'selectable': true,
                  'reason': 'available',
                },
              ],
            },
          ],
        },
      };
      final caps = KugouQualityCapabilities.parse(resp, 'ABC');
      expect(caps.bestQuality, 'viper_tape');
      expect(caps.bestDownloadable, 'viper_tape');
      expect(caps.hasSelectable, isTrue);
      expect(caps.downloadOptions.map((o) => o.quality), [
        'viper_tape',
        'high',
        'flac',
        '320',
        '128',
      ]);
      final atmos3 = caps.optionFor('viper_atmos3')!;
      expect(atmos3.typeId, 99);
      expect(atmos3.defaultListenGate, 'svip_user_type_bit16');
      expect(atmos3.requiresClientDsp, isTrue);
      expect(atmos3.dspNotice, contains('官方客户端原生音效引擎'));
      expect(atmos3.selectable, isFalse);
      expect(atmos3.statusText, contains('仅按原始码流解码'));
      final tape = caps.optionFor('viper_tape')!;
      expect(tape.typeId, 30);
      expect(tape.label, '蝰蛇母带');
      expect(tape.selectable, isTrue);
      expect(tape.requiresClientDsp, isTrue);
      expect(tape.dspNotice, contains('官方客户端原生音效引擎'));
      expect(KugouDownloadQuality.catalog.first.requiresClientDsp, isTrue);
      expect(caps.optionFor('320')!.label, '高品音质');
      expect(caps.optionFor('320')!.defaultListenGate, 'tier1_open_default');
      expect(caps.optionFor('320')!.dspNotice, isNull);
    });

    test('特殊档已上报但歌曲未提供：保持上游 not_provided 语义', () {
      final resp = <String, dynamic>{
        'quality_capabilities': {
          'source': 'quality_vip',
          'songs': [
            {
              'hash': 'abc',
              'options': [
                {
                  'quality': 'viper_hifi',
                  'label': '蝰蛇HiFi',
                  'type_id': 53,
                  'default_listen_gate': 'svip_user_type_bit16',
                  'requires_client_dsp': true,
                  'reported': true,
                  'exists': false,
                  'obtainable': false,
                  'downloadable': false,
                  'selectable': false,
                  'reason': 'not_provided',
                },
              ],
            },
          ],
        },
      };
      final caps = KugouQualityCapabilities.parse(resp, 'abc');
      final hifi = caps.optionFor('viper_hifi')!;
      expect(hifi.reason, 'not_provided');
      expect(hifi.statusText, '本歌曲未提供此档位');
      expect(hifi.label, '蝰蛇HiFi');
      expect(hifi.typeId, 53);
      expect(hifi.defaultListenGate, 'svip_user_type_bit16');
      expect(hifi.requiresClientDsp, isTrue);
    });

    test('旧内核原始 quality_vip 回退识别新档位并补全标签/DSP 元数据', () {
      final resp = <String, dynamic>{
        'status': 1,
        'quality_vip': [
          {
            'hash': 'abc',
            'qualities': [
              {'quality': 'viper_hifi', 'exists': 1, 'obtainable': 1},
              {'quality': 'viper_atmos3', 'exists': 1, 'obtainable': 0},
              {'quality': 'viper_clear2', 'exists': 1, 'obtainable': 1},
            ],
          },
        ],
      };
      final caps = KugouQualityCapabilities.parse(resp, 'abc');
      final hifi = caps.optionFor('viper_hifi')!;
      expect(hifi.label, '蝰蛇HiFi');
      expect(hifi.requiresClientDsp, isTrue);
      expect(hifi.selectable, isFalse);
      expect(caps.optionFor('atmos3')!.label, '蝰蛇全景声3.0');
      expect(caps.optionFor('viper_clear2')!.label, '蝰蛇超清');
      expect(caps.bestQuality, 'viper_atmos3');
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

  group('上游仅返回 relate_goods 时的账号实际取址核验', () {
    // 2026-12-20 对参考实现实际请求观察到的原始响应形状：顶层没有
    // quality_vip；relate_goods 中 privilege=10/status=0/pay_type=3 只表示
    // 这是一首需要会员或付费的歌曲，不能据此断言已登录的 SVIP 无权获取。
    Map<String, dynamic> paidSongWithoutQualityVip() => {
      'status': 1,
      'error_code': 0,
      'data': [
        {
          'hash': 'ABC',
          'relate_goods': [
            {
              'quality': '128',
              'level': 2,
              'privilege': 10,
              'status': 0,
              'pay_type': 3,
              'info': {'filesize': 3284949, 'bitrate': 128, 'extname': 'mp3'},
            },
            {
              'quality': '320',
              'level': 4,
              'privilege': 10,
              'status': 0,
              'pay_type': 3,
              'info': {'filesize': 8212061, 'bitrate': 320, 'extname': 'mp3'},
            },
            {
              'quality': 'flac',
              'level': 5,
              'privilege': 10,
              'status': 0,
              'pay_type': 3,
              'info': {'filesize': 22210018, 'bitrate': 865, 'extname': 'flac'},
            },
            {
              'quality': 'high',
              'level': 6,
              'privilege': 10,
              'status': 0,
              'pay_type': 3,
              'info': {'filesize': 41932127, 'bitrate': 1634, 'extname': 'flac'},
            },
            {
              'quality': 'viper_tape',
              'level': 0,
              'privilege': 10,
              'status': 0,
              'pay_type': 3,
              'info': {'filesize': 8212061, 'bitrate': 320, 'extname': ''},
            },
            {
              'quality': 'viper_atmos',
              'level': 0,
              'privilege': 10,
              'status': 0,
              'pay_type': 3,
            },
            {
              'quality': 'viper_clear',
              'level': 0,
              'privilege': 10,
              'status': 0,
              'pay_type': 3,
            },
          ],
        },
      ],
    };

    test('原始响应没有 quality_vip：付费门槛不被当成账号无权，五档等待核验', () {
      final caps = KugouQualityCapabilities.parse(
        paidSongWithoutQualityVip(),
        'abc',
      );
      expect(caps.source, 'relate_goods');
      expect(caps.hasSelectable, isFalse);
      expect(caps.downloadOptions.map((o) => o.quality).toList(), [
        'viper_tape',
        'high',
        'flac',
        '320',
        '128',
      ]);
      for (final o in caps.downloadOptions) {
        expect(o.exists, isTrue, reason: o.quality);
        expect(o.obtainable, isNull, reason: o.quality);
        expect(o.selectable, isFalse, reason: o.quality);
        expect(o.reason, 'obtainability_not_reported', reason: o.quality);
      }
      expect(caps.tiersNeedingEntitlementProbe.toSet(), {
        'viper_tape',
        'high',
        'flac',
        '320',
        '128',
      });
      // 全景声/超清只在诊断里出现，不送进取址核验，也不进入下载面板。
      expect(caps.tiersNeedingEntitlementProbe, isNot(contains('viper_atmos')));
      expect(caps.tiersNeedingEntitlementProbe, isNot(contains('viper_clear')));
    });

    test('只把实际解析到完整音频的档位写成可选，失败档位不冒充可获取', () {
      final caps = KugouQualityCapabilities.parse(
        paidSongWithoutQualityVip(),
        'abc',
      );
      final probed = caps.withProbedObtainability({
        'high',
        'flac',
        '320',
        '128',
      });
      expect(probed.source, 'relate_goods+url_probe');
      expect(probed.hasSelectable, isTrue);
      expect(
        probed.selectableOptions.map((o) => o.quality).toList(),
        ['high', 'flac', '320', '128'],
      );
      expect(probed.bestDownloadable, 'high');
      for (final code in ['high', 'flac', '320', '128']) {
        final option = probed.optionFor(code)!;
        expect(option.obtainable, isTrue, reason: code);
        expect(option.selectable, isTrue, reason: code);
        expect(option.reason, 'available', reason: code);
        expect(option.statusText, '账号可获取', reason: code);
      }
      final tape = probed.optionFor('viper_tape')!;
      expect(tape.exists, isTrue);
      expect(tape.obtainable, isFalse);
      expect(tape.selectable, isFalse);
      expect(tape.reason, 'probe_not_obtainable');
      expect(tape.statusText, '当前账号未取得此档位的完整音频');
      expect(tape.statusText, isNot(contains('上游未返回')));
      expect(tape.probeGuidance, KugouDownloadQuality.viperTapeProbeGuidance);
      expect(tape.probeGuidance, contains('标准版 SVIP'));
      expect(tape.probeGuidance, contains('Hi-Res'));
      expect(probed.optionFor('high')!.probeGuidance, isNull);
      expect(probed.tiersNeedingEntitlementProbe, isEmpty);
      expect(probed.downloadOptions.length, 5);
    });

    test('全部档位核验失败时仍然没有可点选档位', () {
      final caps = KugouQualityCapabilities.parse(
        paidSongWithoutQualityVip(),
        'abc',
      );
      final probed = caps.withProbedObtainability(const <String>{});
      expect(probed.hasSelectable, isFalse);
      expect(probed.selectableOptions, isEmpty);
      expect(probed.bestDownloadable, isNull);
      for (final option in probed.downloadOptions) {
        expect(option.selectable, isFalse, reason: option.quality);
        expect(option.obtainable, isFalse, reason: option.quality);
        expect(option.reason, 'probe_not_obtainable', reason: option.quality);
      }
    });

    test('取址结果不能提升上游明确拒绝、仅试听或未提供的档位', () {
      final caps = KugouQualityCapabilities.parse(
        _respWithQualityVip([
          {'quality': 'viper_tape', 'exists': 1, 'obtainable': 0},
          {'quality': 'high', 'exists': 0, 'obtainable': 0},
          {
            'quality': 'flac',
            'exists': 1,
            'obtainable': 0,
            'free_listen': 1,
          },
          {'quality': '320', 'exists': 1},
        ]),
        'abc',
      );
      expect(caps.tiersNeedingEntitlementProbe, ['320']);
      final probed = caps.withProbedObtainability({
        'viper_tape',
        'high',
        'flac',
        '320',
      });
      expect(probed.selectableOptions.map((o) => o.quality).toList(), ['320']);
      expect(probed.bestDownloadable, '320');
      final tape = probed.optionFor('viper_tape')!;
      expect(tape.reason, 'not_obtainable');
      expect(tape.selectable, isFalse);
      final high = probed.optionFor('high')!;
      expect(high.reason, 'not_provided');
      expect(high.selectable, isFalse);
      final flac = probed.optionFor('flac')!;
      expect(flac.reason, 'free_listen_only');
      expect(flac.selectable, isFalse);
      final q320 = probed.optionFor('320')!;
      expect(q320.reason, 'available');
      expect(q320.selectable, isTrue);
    });

    test('母带探针失败但已有可获取档位时保留已有项，并补充所需权益与身份引导', () {
      final caps = KugouQualityCapabilities.parse(
        _respWithQualityVip([
          {
            'quality': 'viper_tape',
            'exists': 1,
            'need_vip': 1,
            'require_vip_type': 'suvip',
          },
          {'quality': 'high', 'exists': 1, 'obtainable': 1},
          {'quality': 'flac', 'exists': 1, 'obtainable': 1},
        ]),
        'abc',
      );
      expect(caps.hasSelectable, isTrue);
      expect(caps.tiersNeedingEntitlementProbe, ['viper_tape']);

      // 母带探针没有拿到完整音频：不得把已有可选项降级，也不得虚构母带可获取。
      final probed = caps.withProbedObtainability(const <String>{});
      expect(probed.source, 'quality_vip+url_probe');
      expect(
        probed.selectableOptions.map((o) => o.quality).toList(),
        ['high', 'flac'],
      );
      expect(probed.bestDownloadable, 'high');
      expect(probed.optionFor('high')!.reason, 'available');
      expect(probed.optionFor('flac')!.reason, 'available');

      final tape = probed.optionFor('viper_tape')!;
      expect(tape.selectable, isFalse);
      expect(tape.obtainable, isFalse);
      expect(tape.reason, 'probe_not_obtainable');
      expect(tape.statusText, '当前账号未取得此档位的完整音频（需 超级 VIP）');
      expect(tape.probeGuidance, KugouDownloadQuality.viperTapeProbeGuidance);
      expect(tape.probeGuidance, contains('标准版 SVIP'));
      expect(tape.probeGuidance, contains('概念版最高常规档位为 Hi-Res'));
      expect(tape.probeGuidance, contains('以本歌曲核验结果为准'));
      expect(probed.optionFor('high')!.probeGuidance, isNull);
      expect(probed.optionFor('flac')!.probeGuidance, isNull);
    });

    test('上游已明确不可获取的母带只提示所需权益，不显示探针身份引导', () {
      final caps = KugouQualityCapabilities.parse(
        _respWithQualityVip([
          {
            'quality': 'viper_tape',
            'exists': 1,
            'obtainable': 0,
            'need_vip': 1,
            'require_vip_type': 'suvip',
          },
          {'quality': 'high', 'exists': 1, 'obtainable': 1},
        ]),
        'abc',
      );
      expect(caps.tiersNeedingEntitlementProbe, isEmpty);
      final tape = caps.optionFor('viper_tape')!;
      expect(tape.selectable, isFalse);
      expect(tape.reason, 'not_obtainable');
      expect(tape.statusText, '当前账号不可获取此档位（需 超级 VIP）');
      expect(tape.probeGuidance, isNull);

      final probed = caps.withProbedObtainability({'viper_tape'});
      final stillDenied = probed.optionFor('viper_tape')!;
      expect(stillDenied.reason, 'not_obtainable');
      expect(stillDenied.selectable, isFalse);
      expect(stillDenied.probeGuidance, isNull);
      expect(probed.optionFor('high')!.selectable, isTrue);
    });
  });
}
