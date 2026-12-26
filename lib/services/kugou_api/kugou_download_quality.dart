import 'dart:convert' as convert;

import 'kugou_models.dart';

/// 下载面板固定展示的五档已验证音质（从高到低）。
///
/// 其余六档（全景声3.0 / 全景声 / 蝰蛇HiFi / 超清 / super / 多轨）只在权益诊断中出现，
/// 容器、声道、解码兼容性尚未经真实样本验证，因此不开放下载，也不自动替用户选择。
class KugouDownloadQuality {
  const KugouDownloadQuality({
    required this.code,
    required this.label,
    required this.description,
    this.requiresClientDsp = false,
  });

  final String code;
  final String label;
  final String description;
  /// 该档在官方客户端依赖原生 DSP；本应用只能按原始码流解码。
  final bool requiresClientDsp;

  static const String dspRawDecodeNotice =
      '需官方客户端原生音效引擎支持（本应用按原始码流解码）';

  /// 蝰蛇母带探针未确认时的身份/权益说明。
  ///
  /// 仅用于“歌曲提供该档但当前取址核验未取得完整音频”的场景；
  /// 上游已明确标记不可获取/未提供的档位不展示此说明，避免误导。
  static const String viperTapeProbeGuidance =
      '蝰蛇母带通常需要标准版 SVIP 权益，概念版最高常规档位为 Hi-Res。'
      '可切换到标准版并重新登录验证；实际以本歌曲核验结果为准。';

  static const String standard = KugouQuality.standard;
  static const String high = KugouQuality.high;
  static const String lossless = KugouQuality.lossless;
  static const String hires = KugouQuality.hires;
  static const String master = KugouQuality.viperTape;

  static const List<KugouDownloadQuality> catalog = <KugouDownloadQuality>[
    KugouDownloadQuality(
      code: master,
      label: '蝰蛇母带',
      description: '最高优先尝试的母带档；需要账号具备对应超级 VIP 权益，且歌曲有母带源。',
      requiresClientDsp: true,
    ),
    KugouDownloadQuality(
      code: hires,
      label: 'Hi-Res',
      description: '高解析音源，通常为 24bit / 96kHz 或以上；不等同于蝰蛇母带。',
    ),
    KugouDownloadQuality(
      code: lossless,
      label: '无损音质',
      description: 'CD 规格无损压缩，通常为 16bit / 44.1kHz；保存原始 FLAC。',
    ),
    KugouDownloadQuality(
      code: high,
      label: '高品音质',
      description: '320kbps 有损压缩，体积小于无损档。',
    ),
    KugouDownloadQuality(
      code: standard,
      label: '标准音质',
      description: '128kbps 有损压缩，体积最小。',
    ),
  ];

  static KugouDownloadQuality? byCode(String code) {
    final normalized = normalizeCode(code);
    for (final item in catalog) {
      if (item.code == normalized) return item;
    }
    return null;
  }

  /// 与服务端档位代号别名对齐；未知值保留小写原文，绝不映射成更高档。
  static String normalizeCode(String raw) {
    return KugouQuality.normalizeCode(raw);
  }
}

bool _flag(dynamic value) {
  if (value == true || value == 1) return true;
  if (value is String) {
    final v = value.trim().toLowerCase();
    return v == '1' || v == 'true' || v == 'yes';
  }
  if (value is num) return value != 0;
  return false;
}

bool? _optionalFlag(dynamic value) {
  if (value == null) return null;
  return _flag(value);
}

num? _numberOf(dynamic value) {
  if (value is num) return value.isFinite && value > 0 ? value : null;
  if (value is String) {
    final n = num.tryParse(value.trim());
    if (n != null && n.isFinite && n > 0) return n;
  }
  return null;
}

int? _intOf(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

Map<String, dynamic>? _asMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), v));
  }
  return null;
}

List<dynamic> _asList(dynamic value) {
  if (value is List) return value;
  return const <dynamic>[];
}

/// 某一档在当前账号/当前歌曲下的规范化能力状态。
class KugouQualityOption {
  const KugouQualityOption({
    required this.quality,
    required this.label,
    this.reported = false,
    this.exists = false,
    this.obtainable,
    this.freeListen = false,
    this.needVip = false,
    this.requireVipType,
    this.filesize,
    this.sizeText,
    this.bitrate,
    this.container,
    this.selectable = false,
    this.reason = '',
    this.typeId,
    this.defaultListenGate,
    this.requiresClientDsp = false,
  });

  final String quality;
  final String label;
  final bool reported;
  final bool exists;
  /// null 表示上游没有返回可判断的字段；不能当作已确认可获取。
  final bool? obtainable;
  final bool freeListen;
  final bool needVip;
  final String? requireVipType;
  final num? filesize;
  final String? sizeText;
  final num? bitrate;
  final String? container;
  /// 仅当档位已验证可下载、歌曲有该档资源且当前账号可获取时才为 true。
  final bool selectable;
  final String reason;
  /// v0.4.0+ quality_capabilities.options 提供的官方音质 type_id。
  final int? typeId;
  /// v0.4.0+ 默认试听门槛（官方 listen gate，仅诊断用）。
  final String? defaultListenGate;
  /// v0.4.0+ 是否需要官方客户端原生音效链（VNS/DRL/SRNet/Panoramic 等）。
  /// 本应用用普通解码器播放，只能按原始码流解码，不自带蝰蛇 DSP 效果。
  final bool requiresClientDsp;

  bool get isKnownDownloadTier => KugouDownloadQuality.byCode(quality) != null;

  /// 复制能力条目并替换指定字段；用于把实际取址核验结果写回元数据。
  KugouQualityOption copyWith({
    bool? reported,
    bool? exists,
    bool? obtainable,
    bool? selectable,
    String? reason,
  }) {
    return KugouQualityOption(
      quality: quality,
      label: label,
      reported: reported ?? this.reported,
      exists: exists ?? this.exists,
      obtainable: obtainable ?? this.obtainable,
      freeListen: freeListen,
      needVip: needVip,
      requireVipType: requireVipType,
      filesize: filesize,
      sizeText: sizeText,
      bitrate: bitrate,
      container: container,
      selectable: selectable ?? this.selectable,
      reason: reason ?? this.reason,
      typeId: typeId,
      defaultListenGate: defaultListenGate,
      requiresClientDsp: requiresClientDsp,
    );
  }

  String? get vipRequirementLabel {
    final raw = requireVipType?.trim().toLowerCase() ?? '';
    if (raw.isEmpty) return needVip ? 'VIP' : null;
    if (raw == 'suvip') return '超级 VIP';
    if (raw == 'concept') return '概念版 VIP';
    return requireVipType!.trim();
  }

  /// 面向用户的简短状态说明；不把推断或歌曲有资源等同于账号可下载。
  String get statusText {
    if (selectable) return '账号可获取';
    switch (reason) {
      case 'not_obtainable':
        final requirement = vipRequirementLabel;
        return requirement == null
            ? '当前账号不可获取此档位'
            : '当前账号不可获取此档位（需 $requirement）';
      case 'free_listen_only':
        return '仅可试听，不能保存完整音频';
      case 'unsupported_tier':
        return requiresClientDsp
            ? '需官方原生音效引擎，本应用仅按原始码流解码，暂不开放下载'
            : '解析/解码兼容性尚未验证，暂不开放下载';
      case 'not_provided':
        return '本歌曲未提供此档位';
      case 'not_reported':
      case 'query_unavailable':
        return '音质信息未返回此档位';
      case 'obtainability_not_reported':
        return '上游未返回可获取状态，无法确认';
      case 'probe_not_obtainable':
        final requirement = vipRequirementLabel;
        return requirement == null
            ? '当前账号未取得此档位的完整音频'
            : '当前账号未取得此档位的完整音频（需 $requirement）';
      default:
        return '当前不可下载';
    }
  }

  String? get detailText {
    final parts = <String>[];
    final c = container?.trim();
    if (c != null && c.isNotEmpty) parts.add(c.toUpperCase());
    final size = sizeText?.trim();
    if (size != null && size.isNotEmpty) {
      parts.add(size);
    } else if (filesize != null && filesize! > 0) {
      parts.add(formatQualityFileSize(filesize!));
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// 对需要原生音效引擎的档位给出如实说明，避免把原始码流误认为带蝰蛇 DSP。
  String? get dspNotice => requiresClientDsp
      ? KugouDownloadQuality.dspRawDecodeNotice
      : null;

  /// 探针未确认的蝰蛇母带补充说明；只对“歌曲有该档、但实际取址未取得”
  /// 的未确认结果给出身份/权益提示，不覆盖上游已知的不可获取原因。
  String? get probeGuidance {
    if (selectable || reason != 'probe_not_obtainable') return null;
    if (quality != KugouQuality.viperTape) return null;
    return KugouDownloadQuality.viperTapeProbeGuidance;
  }
}

String formatQualityFileSize(num bytes) {
  if (bytes <= 0 || !bytes.isFinite) return '';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  final mb = bytes / (1024 * 1024);
  if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
  return '${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB';
}

/// `/privilege/lite` 的规范化音质能力。优先读取 Rust 注入的
/// `quality_capabilities`；若连接的是旧版 Rust 库，则直接解析原始
/// `quality_vip` / `relate_goods`，行为口径保持一致。
class KugouQualityCapabilities {
  const KugouQualityCapabilities({
    required this.source,
    required this.options,
    this.bestQuality,
    this.bestDownloadable,
  });

  final String source;
  final List<KugouQualityOption> options;
  final String? bestQuality;
  final String? bestDownloadable;

  static const KugouQualityCapabilities unavailable = KugouQualityCapabilities(
    source: 'unavailable',
    options: <KugouQualityOption>[],
  );

  bool get hasSelectable => options.any((o) => o.selectable && o.isKnownDownloadTier);

  /// 歌曲确实提供、但上游没有给出当前账号 `obtainable` 的已验证下载档位。
  ///
  /// 上游 `/v2/get_res_privilege/lite` 的原始响应可能只有 `relate_goods`，
  /// 其中的 `privilege/status` 是歌曲的付费门槛，不是当前登录账号的授权结果。
  /// 这些档位必须由服务层用当前凭证实际取址核验，不能直接放行或直接判死。
  List<String> get tiersNeedingEntitlementProbe => options
      .where(
        (o) =>
            o.exists &&
            o.isKnownDownloadTier &&
            !o.selectable &&
            o.reason == 'obtainability_not_reported',
      )
      .map((o) => o.quality)
      .toList(growable: false);

  /// 写入账号实际取址核验的结果。
  ///
  /// [confirmed] 只能包含“已解析到与档位严格一致、非试听的完整音频地址”的档位。
  /// 只在元数据未给出 `obtainable` 的档位上生效：上游明确标记不可获取、仅试听、
  /// 未提供的档位不会因为一次探针调用而被提升为可选。
  KugouQualityCapabilities withProbedObtainability(Set<String> confirmed) {
    final normalized = confirmed
        .map(KugouDownloadQuality.normalizeCode)
        .toSet();
    final updated = <KugouQualityOption>[];
    for (final o in options) {
      final canApplyProbe =
          o.exists &&
          o.isKnownDownloadTier &&
          !o.selectable &&
          o.reason == 'obtainability_not_reported';
      if (!canApplyProbe) {
        updated.add(o);
        continue;
      }
      final ok = normalized.contains(o.quality);
      updated.add(
        o.copyWith(
          reported: true,
          obtainable: ok,
          selectable: ok,
          reason: ok ? 'available' : 'probe_not_obtainable',
        ),
      );
    }
    return _finalize(
      source: '$source+url_probe',
      options: updated,
    );
  }

  List<KugouQualityOption> get selectableOptions {
    final byCode = <String, KugouQualityOption>{
      for (final o in options) o.quality: o,
    };
    return <KugouQualityOption>[
      for (final spec in KugouDownloadQuality.catalog)
        if (byCode[spec.code]?.selectable == true) byCode[spec.code]!,
    ];
  }

  /// 下载面板展示：始终按固定从高到低顺序给出五档；未返回的档位显示为不可用，
  /// 不擅自替用户选默认，也不虚构账号权益。
  List<KugouQualityOption> get downloadOptions {
    final byCode = <String, KugouQualityOption>{
      for (final o in options) o.quality: o,
    };
    return <KugouQualityOption>[
      for (final spec in KugouDownloadQuality.catalog)
        byCode[spec.code] ??
            KugouQualityOption(
              quality: spec.code,
              label: spec.label,
              reason: source == 'unavailable' ? 'query_unavailable' : 'not_reported',
            ),
    ];
  }

  KugouQualityOption? optionFor(String code) {
    final canonical = KugouDownloadQuality.normalizeCode(code);
    for (final o in options) {
      if (o.quality == canonical) return o;
    }
    if (KugouDownloadQuality.byCode(canonical) != null) {
      for (final o in downloadOptions) {
        if (o.quality == canonical) return o;
      }
    }
    return null;
  }

  static KugouQualityCapabilities parse(
    Map<String, dynamic>? resp,
    String hash,
  ) {
    if (resp == null) return unavailable;
    final targetHash = hash.trim().toLowerCase();

    final enriched = _asMap(resp['quality_capabilities']);
    if (enriched != null) {
      final songs = _asList(enriched['songs']);
      for (final rawSong in songs) {
        final song = _asMap(rawSong);
        if (song == null) continue;
        if ((song['hash']?.toString().trim().toLowerCase() ?? '') != targetHash) {
          continue;
        }
        final opts = <KugouQualityOption>[];
        for (final rawOpt in _asList(song['options'])) {
          final m = _asMap(rawOpt);
          if (m == null) continue;
          final o = _optionFromEnriched(m);
          if (o.quality.isNotEmpty) opts.add(o);
        }
        return KugouQualityCapabilities._finalize(
          source: enriched['source']?.toString() ?? 'quality_vip',
          options: opts,
        );
      }
    }

    // 旧版 Rust 库没有 quality_capabilities：与 Rust 同口径从原始 quality_vip 归一化。
    var qualityVip = resp['quality_vip'];
    if (qualityVip is String) {
      try {
        qualityVip = convert.jsonDecode(qualityVip);
      } catch (_) {
        qualityVip = null;
      }
    }
    for (final rawEntry in _asList(qualityVip)) {
      final entry = _asMap(rawEntry);
      if (entry == null) continue;
      if ((entry['hash']?.toString().trim().toLowerCase() ?? '') != targetHash) {
        continue;
      }
      final opts = <KugouQualityOption>[];
      for (final rawQuality in _asList(entry['qualities'])) {
        final m = _asMap(rawQuality);
        if (m == null) continue;
        final o = _optionFromRawQualityVip(m);
        if (o.quality.isNotEmpty) opts.add(o);
      }
      if (opts.isEmpty) continue;
      return KugouQualityCapabilities._finalize(
        source: 'quality_vip',
        options: opts,
      );
    }

    // 最后才使用 relate_goods：只能说明歌曲目录有该档，不代表账号可获取。
    final records = _asList(resp['data']);
    for (final rawRecord in records) {
      final rec = _asMap(rawRecord);
      if (rec == null) continue;
      final recHash = rec['hash']?.toString().trim().toLowerCase() ?? '';
      if (recHash.isNotEmpty && recHash != targetHash) continue;
      final goods = _asList(rec['relate_goods']);
      if (goods.isEmpty) continue;
      final byCode = <String, KugouQualityOption>{};
      for (final rawGood in goods) {
        final good = _asMap(rawGood);
        if (good == null) continue;
        final code = KugouDownloadQuality.normalizeCode(
          good['quality']?.toString() ?? '',
        );
        final label = KugouQuality.labels[code];
        if (code.isEmpty || label == null || byCode.containsKey(code)) continue;
        byCode[code] = KugouQualityOption(
          quality: code,
          label: label,
          reported: true,
          exists: true,
          obtainable: null,
          reason: 'obtainability_not_reported',
          requiresClientDsp: KugouQuality.requiresClientDsp(code),
        );
      }
      if (byCode.isNotEmpty) {
        return KugouQualityCapabilities._finalize(
          source: 'relate_goods',
          options: byCode.values.toList(growable: false),
        );
      }
    }
    return unavailable;
  }

  static KugouQualityOption _optionFromEnriched(Map<String, dynamic> m) {
    final code = KugouDownloadQuality.normalizeCode(
      m['quality']?.toString() ?? '',
    );
    final spec = KugouDownloadQuality.byCode(code);
    final reported = _flag(m['reported']);
    final exists = _flag(m['exists']);
    final obtainable = _optionalFlag(m['obtainable']);
    final freeListen = _flag(m['free_listen']);
    final selectable =
        spec != null && reported && exists && obtainable == true;
    return KugouQualityOption(
      quality: code,
      label: _nonEmptyString(m['label']) ?? KugouQuality.labelOf(code),
      reported: reported,
      exists: exists,
      obtainable: obtainable,
      freeListen: freeListen,
      needVip: _flag(m['need_vip']),
      requireVipType: _nonEmptyString(m['require_vip_type']),
      filesize: _numberOf(m['filesize']),
      sizeText: _nonEmptyString(m['size_text']),
      bitrate: _numberOf(m['bitrate']),
      container: _nonEmptyString(m['container']),
      selectable: selectable,
      reason: _rawReason(
        reported: reported,
        specKnown: spec != null,
        exists: exists,
        obtainable: obtainable,
        freeListen: freeListen,
      ),
      typeId: _intOf(m['type_id']),
      defaultListenGate: _nonEmptyString(m['default_listen_gate']),
      requiresClientDsp: _flag(m['requires_client_dsp']),
    );
  }

  static KugouQualityOption _optionFromRawQualityVip(Map<String, dynamic> m) {
    final code = KugouDownloadQuality.normalizeCode(
      m['quality']?.toString() ?? '',
    );
    final spec = KugouDownloadQuality.byCode(code);
    final exists = _flag(m['exists']);
    final obtainable = _optionalFlag(m['obtainable']);
    final freeListen = _flag(m['free_listen']);
    final selectable = spec != null && exists && obtainable == true;
    return KugouQualityOption(
      quality: code,
      label: KugouQuality.labelOf(code),
      reported: true,
      exists: exists,
      obtainable: obtainable,
      freeListen: freeListen,
      needVip: _flag(m['need_vip']),
      requireVipType: _nonEmptyString(m['require_vip_type']),
      filesize: _numberOf(m['size'] ?? m['filesize']),
      sizeText: _nonEmptyString(m['size_text']),
      bitrate: _numberOf(m['bitrate'] ?? m['bit_rate']),
      container: _nonEmptyString(m['extname'] ?? m['extName'] ?? m['ext']),
      selectable: selectable,
      reason: _rawReason(
        reported: true,
        specKnown: spec != null,
        exists: exists,
        obtainable: obtainable,
        freeListen: freeListen,
      ),
      requiresClientDsp: KugouQuality.requiresClientDsp(code),
    );
  }

  static String _rawReason({
    required bool reported,
    required bool specKnown,
    required bool exists,
    required bool? obtainable,
    required bool freeListen,
  }) {
    if (!reported) return 'not_reported';
    if (!exists) return 'not_provided';
    if (!specKnown) return 'unsupported_tier';
    if (obtainable == true) return 'available';
    if (obtainable == null) return 'obtainability_not_reported';
    if (freeListen) return 'free_listen_only';
    return 'not_obtainable';
  }

  static String? _nonEmptyString(dynamic value) {
    if (value == null) return null;
    final s = value.toString().trim();
    return s.isEmpty ? null : s;
  }

  static KugouQualityCapabilities _finalize({
    required String source,
    required List<KugouQualityOption> options,
  }) {
    // 同档位重复条目：保留第一条；下载展示顺序固定走 downloadOptions。
    final seen = <String>{};
    final unique = <KugouQualityOption>[];
    for (final o in options) {
      if (seen.add(o.quality)) unique.add(o);
    }
    const diagnosticOrder = <String>[
      'viper_tape',
      'viper_atmos3',
      'viper_atmos',
      'viper_hifi',
      'viper_clear',
      'super',
      'high',
      'flac',
      '320',
      '128',
      'multitrack',
    ];
    String? bestQuality;
    for (final code in diagnosticOrder) {
      if (unique.any((o) => o.quality == code && o.exists)) {
        bestQuality = code;
        break;
      }
    }
    // 可下载的最佳档位只覆盖已验证的五档，不把特殊档位纳入下载承诺。
    String? bestDownloadable;
    for (final spec in KugouDownloadQuality.catalog) {
      if (unique.any((o) => o.quality == spec.code && o.selectable)) {
        bestDownloadable = spec.code;
        break;
      }
    }
    return KugouQualityCapabilities(
      source: source,
      options: List<KugouQualityOption>.unmodifiable(unique),
      bestQuality: bestQuality,
      bestDownloadable: bestDownloadable,
    );
  }
}
