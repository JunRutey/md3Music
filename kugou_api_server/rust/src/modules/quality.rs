//! 音质档位元数据与判定内核。
//!
//! `/song/url/new`（`/v6/priv_url`）与 `/song/url`（`/v5/url`）共用这里：
//! - 多链接数组按 `QUALITIES` 下标对齐时，档位以**下标**为准，不再拿码率覆盖；
//! - 单链接或无法对齐时，才用上游声明、容器、码率、位深/采样率做证据化推断；
//! - 证据不足时返回 `unknown`，不把高码率一律冒充 Hi-Res，也不冒充蝰蛇母带；
//! - `quality_info` 保留判定来源、置信度、依据与请求档位，供客户端如实展示/诊断。
//!
//! 这里只做标签与证据判定，不改变请求的权益、不绕过任何会员校验。

use serde_json::{json, Map, Value};
use std::collections::HashMap;

/// 上传给 `/v6/priv_url` 的音质档位；顺序即上游 `url` 数组的下标顺序。
pub const QUALITIES: [&str; 9] = [
    "128",
    "320",
    "flac",
    "high",
    "multitrack",
    "viper_atmos",
    "viper_tape",
    "viper_clear",
    "super",
];

pub const UNKNOWN_QUALITY: &str = "unknown";

#[derive(Debug, Clone, Copy)]
pub struct QualitySpec {
    pub code: &'static str,
    pub label: &'static str,
    /// 产品展示/诊断排序用的优先级；**不是**对未验证特殊档位实际规格的承诺。
    pub priority: u16,
    /// 当前下载管线已验证过、允许出现在手动下载选项中的档位。
    /// 其余四档（多轨/全景声/超清/super）只在能力诊断中如实报告，不开放下载。
    pub downloadable: bool,
    /// 无损容器档（仅用于展示/筛选，不用于权益放行）。
    pub lossless: bool,
}

/// 档位元数据。展示顺序：蝰蛇母带 → 全景声 → 超清 → super → Hi-Res → 无损 → 320 → 128 → 多轨。
/// 特殊档位是否真可用、具体编码/声道以有效凭证下的真实样本为准。
pub const SPECS: [QualitySpec; 9] = [
    QualitySpec { code: "viper_tape", label: "蝰蛇母带", priority: 900, downloadable: true, lossless: true },
    QualitySpec { code: "viper_atmos", label: "蝰蛇全景声", priority: 800, downloadable: false, lossless: false },
    QualitySpec { code: "viper_clear", label: "蝰蛇超清", priority: 700, downloadable: false, lossless: false },
    QualitySpec { code: "super", label: "Super", priority: 650, downloadable: false, lossless: false },
    QualitySpec { code: "high", label: "Hi-Res", priority: 500, downloadable: true, lossless: true },
    QualitySpec { code: "flac", label: "无损音质", priority: 400, downloadable: true, lossless: true },
    QualitySpec { code: "320", label: "高音质", priority: 300, downloadable: true, lossless: false },
    QualitySpec { code: "128", label: "标准音质", priority: 200, downloadable: true, lossless: false },
    QualitySpec { code: "multitrack", label: "多轨", priority: 100, downloadable: false, lossless: false },
];

pub fn spec(code: &str) -> Option<&'static QualitySpec> {
    SPECS.iter().find(|s| s.code == code)
}

/// 归一化请求/上游档位代号。兼容常见别名，未知值返回 `None`（不臆造档位）。
pub fn normalize_code(raw: &str) -> Option<&'static str> {
    let s = raw.trim().to_ascii_lowercase();
    let code = match s.as_str() {
        "128" | "standard" => "128",
        "320" | "hq" => "320",
        "flac" | "lossless" | "sq" => "flac",
        "high" | "hires" | "hi-res" | "hi_res" => "high",
        "viper_tape" | "vipertape" | "tape" => "viper_tape",
        "viper_atmos" | "viperatmos" | "atmos" => "viper_atmos",
        "viper_clear" | "viperclear" => "viper_clear",
        "super" => "super",
        "multitrack" => "multitrack",
        _ => return None,
    };
    Some(code)
}

pub fn label_of(code: &str) -> &str {
    spec(code).map(|s| s.label).unwrap_or("未知音质")
}

pub fn is_lossless_or_better(code: &str) -> bool {
    spec(code).map(|s| s.lossless).unwrap_or(false)
}

/// 一次音质判定的可审计结果。
#[derive(Debug, Clone, PartialEq)]
pub struct QualityResolution {
    pub code: &'static str,
    pub requested: String,
    /// `index` = 数组下标；`declared` = 上游明确声明；`inferred` = 元数据推断；`unknown` = 证据不足。
    pub source: &'static str,
    /// `exact` / `high` / `medium` / `low` / `unknown`。只有 index/declared 属于事实，其余为推断。
    pub confidence: &'static str,
    /// 响应数组是否按 QUALITIES 下标对齐。
    pub aligned: bool,
    pub url_index: Option<usize>,
    pub container: Option<String>,
    pub bitrate_kbps: Option<f64>,
    pub bit_depth: Option<u32>,
    pub sample_rate: Option<u32>,
    /// 机器可读的判定说明。
    pub reason: &'static str,
}

impl QualityResolution {
    pub fn to_json(&self) -> Value {
        let mut m = Map::new();
        m.insert("code".into(), json!(self.code));
        m.insert("label".into(), json!(if self.code == UNKNOWN_QUALITY { "未知音质" } else { label_of(self.code) }));
        m.insert("requested".into(), json!(self.requested));
        m.insert("source".into(), json!(self.source));
        m.insert("confidence".into(), json!(self.confidence));
        m.insert("aligned".into(), json!(self.aligned));
        m.insert("url_index".into(), json!(self.url_index));
        m.insert("container".into(), json!(self.container));
        m.insert("bitrate_kbps".into(), self.bitrate_kbps.map(|v| json!((v * 10.0).round() / 10.0)).unwrap_or(Value::Null));
        m.insert("bit_depth".into(), json!(self.bit_depth));
        m.insert("sample_rate".into(), json!(self.sample_rate));
        m.insert("reason".into(), json!(self.reason));
        Value::Object(m)
    }
}

/// 从请求档位得到回退链：普通档只沿已验证的品质阶梯向下退，
/// **跳过未验证的特殊档位**（不能请求母带却悄悄落到全景声/多轨）。
/// 明确请求特殊档位时先尝试它本身，再回到常规阶梯。
pub fn fallback_chain(requested: &str) -> Vec<&'static str> {
    let target = normalize_code(requested).unwrap_or("128");
    let mut chain: Vec<&'static str> = Vec::with_capacity(6);
    if !matches!(target, "viper_tape" | "high" | "flac" | "320" | "128") {
        chain.push(target);
    }
    let tail: &[&'static str] = match target {
        "viper_tape" => &["viper_tape", "high", "flac", "320", "128"],
        "high" => &["high", "flac", "320", "128"],
        "flac" => &["flac", "320", "128"],
        "320" => &["320", "128"],
        "128" => &["128"],
        // 其它已验证的显式特殊档（atmos/clear/super/multitrack）不可用时，
        // 只沿常规品质阶梯向下退，不落到另一个特殊档。
        _ => &["high", "flac", "320", "128"],
    };
    for q in tail {
        if !chain.contains(q) {
            chain.push(q);
        }
    }
    chain
}

fn value_as_f64(v: Option<&Value>) -> Option<f64> {
    let v = v?;
    let n = match v {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.trim().parse::<f64>().ok(),
        _ => None,
    }?;
    n.is_finite().then_some(n)
}

fn first_number(data: &Value, keys: &[&str]) -> Option<f64> {
    keys.iter().find_map(|k| value_as_f64(data.get(*k)))
}

/// 估算码率（kbps）。优先 `fileSize * 8 / timeLength`，两者单位恒定时不受
/// `bitRate` 字段 bps/kbps 混用影响；拿不到时长才退回 `bitRate`（<1000 视为 kbps）。
pub fn bitrate_kbps(data: &Value) -> Option<f64> {
    let file_size = first_number(data, &["fileSize", "file_size", "FileSize", "filesize"]).unwrap_or(0.0);
    let time_length = first_number(data, &["timeLength", "time_length", "duration"]).unwrap_or(0.0);
    let mut bps = if file_size > 0.0 && time_length > 0.0 {
        file_size * 8.0 / time_length
    } else {
        0.0
    };
    if bps <= 0.0 {
        bps = first_number(data, &["bitRate", "bit_rate", "BitRate", "bitrate"]).unwrap_or(0.0);
        if bps > 0.0 && bps < 1000.0 {
            bps *= 1000.0;
        }
    }
    if bps.is_finite() && bps > 0.0 {
        Some(bps / 1000.0)
    } else {
        None
    }
}

fn normalize_ext(raw: &str) -> Option<String> {
    let s = raw.trim().trim_start_matches('.').to_ascii_lowercase();
    if s.is_empty() || s.len() > 12 || !s.chars().all(|c| c.is_ascii_alphanumeric()) {
        return None;
    }
    Some(s)
}

/// 容器格式：优先 `extName/extname/ext`，其次 URL 路径后缀。
pub fn container_ext(data: &Value) -> Option<String> {
    if let Some(raw) = data
        .get("extName")
        .or_else(|| data.get("extname"))
        .or_else(|| data.get("ext"))
        .and_then(|v| v.as_str())
    {
        if let Some(ext) = normalize_ext(raw) {
            return Some(ext);
        }
    }
    if let Some(url) = data.get("url").and_then(|v| v.as_str()) {
        if let Some(ext) = ext_from_url(url) {
            return Some(ext);
        }
    }
    let first = data.get("url").and_then(|v| v.as_array()).and_then(|a| {
        a.iter()
            .find(|v| v.as_str().map(is_http_url).unwrap_or(false))
            .and_then(|v| v.as_str())
    });
    first.and_then(ext_from_url)
}

fn ext_from_url(url: &str) -> Option<String> {
    let without_query = url.split(['?', '#']).next().unwrap_or(url);
    let file = without_query.rsplit('/').next().unwrap_or("");
    let (_, ext) = file.rsplit_once('.')?;
    normalize_ext(ext)
}

fn positive_u32(data: &Value, keys: &[&str]) -> Option<u32> {
    let v = first_number(data, keys)?;
    if v > 0.0 && v <= u32::MAX as f64 {
        Some(v.round() as u32)
    } else {
        None
    }
}

pub fn is_http_url(s: &str) -> bool {
    let lower = s.trim().to_ascii_lowercase();
    let rest = lower
        .strip_prefix("https://")
        .or_else(|| lower.strip_prefix("http://"));
    rest.map(|r| !r.is_empty()).unwrap_or(false)
}

fn is_lossy_ext(ext: &str) -> bool {
    matches!(ext, "mp3" | "ogg" | "oga" | "opus" | "aac" | "m4a" | "wma" | "mp4" | "webm")
}

fn is_lossless_ext(ext: &str) -> bool {
    matches!(ext, "flac" | "wav" | "wave" | "ape" | "wv" | "dsf" | "dff" | "aiff" | "aif" | "alac" | "mlp" | "w64")
}

/// 单链接推断。只有多链接无法对齐时才应走这里。
///
/// `trust_declared`：`/v6/priv_url` 请求体不带单档 quality，上游若返回可识别的
/// `quality` 字段可视为声明；`/v5/url` 请求本身带 quality，上游可能回显请求值，
/// 因此不信任该字段、只用容器与码率证据。
pub fn infer_single(data: &Value, requested_raw: &str, trust_declared: bool) -> QualityResolution {
    let requested = normalize_code(requested_raw).unwrap_or("128");
    let ext = container_ext(data);
    let bitrate = bitrate_kbps(data);
    let bit_depth = positive_u32(data, &["bitDepth", "bit_depth", "bitdepth", "bits", "bitsPerSample"]);
    let sample_rate = positive_u32(data, &["sampleRate", "sample_rate", "samplerate", "sample_frequency"]);

    let base = |code: &'static str, source: &'static str, confidence: &'static str, reason: &'static str| QualityResolution {
        code,
        requested: requested.to_string(),
        source,
        confidence,
        aligned: false,
        url_index: None,
        container: ext.clone(),
        bitrate_kbps: bitrate,
        bit_depth,
        sample_rate,
        reason,
    };

    if trust_declared {
        if let Some(raw) = data.get("quality").and_then(|v| v.as_str()) {
            if let Some(code) = normalize_code(raw) {
                return base(code, "declared", "high", "upstream_declared_quality");
            }
        }
    }

    let Some(kbps) = bitrate else {
        return base(UNKNOWN_QUALITY, "unknown", "unknown", "missing_bitrate_evidence");
    };

    if let Some(ref e) = ext {
        if is_lossy_ext(e) {
            return if kbps <= 200.0 {
                base("128", "inferred", "medium", "lossy_container_and_bitrate")
            } else {
                base("320", "inferred", "medium", "lossy_container_and_bitrate")
            };
        }
    }

    // 位深/采样率是容器元数据，不是上游承诺的档位：只能说明「至少是这一规格」。
    let hires_format = bit_depth.map(|b| b > 16).unwrap_or(false)
        || sample_rate.map(|r| r > 48000).unwrap_or(false);
    let cd_format = bit_depth.map(|b| b > 0 && b <= 16).unwrap_or(false)
        && sample_rate.map(|r| r > 0 && r <= 48000).unwrap_or(false);

    let lossless_container = ext.as_deref().map(is_lossless_ext).unwrap_or(false);
    if hires_format {
        // 24bit/96kHz 的 FLAC 既可能是 Hi-Res 也可能由母带档返回；不能据此宣称蝰蛇母带。
        return base("high", "inferred", "medium", "format_metadata_above_cd");
    }
    if cd_format && lossless_container {
        return base("flac", "inferred", "high", "cd_format_metadata_and_lossless_container");
    }

    if kbps > 1500.0 {
        if lossless_container || ext.is_none() {
            return base("high", "inferred", "low", "bitrate_above_1500kbps_without_tier_evidence");
        }
        // 有损容器已在上面拦截；未知容器不做高码率无损承诺。
        return base(UNKNOWN_QUALITY, "unknown", "unknown", "high_bitrate_unrecognized_container");
    }
    if kbps > 500.0 {
        if lossless_container {
            return base("flac", "inferred", "medium", "lossless_container_and_bitrate");
        }
        if ext.is_none() {
            return base("flac", "inferred", "low", "bitrate_in_lossless_band_without_container");
        }
        return base(UNKNOWN_QUALITY, "unknown", "unknown", "bitrate_band_with_unrecognized_container");
    }
    if kbps > 200.0 {
        return base("320", "inferred", if lossless_container { "low" } else { "medium" }, "bitrate_in_320_band");
    }
    base("128", "inferred", if lossless_container { "low" } else { "medium" }, "bitrate_in_128_band")
}

/// 兼容旧调用：仅根据元数据推断（不信任请求/上游声明）。无证据返回 `unknown`。
pub fn quality_from_bitrate(data: &Value) -> &'static str {
    infer_single(data, "128", false).code
}

/// 从响应 data.url 中按 `QUALITIES` 选出链接，并把真实档位与证据写回。
///
/// 多链接（长度 2..=9）视为与 QUALITIES 前缀对齐：优先请求档，不可用沿安全回退链
/// 向下找；实际档位一律取命中的槽位名，绝不用码率改写下标事实。
/// 单链接或超长/异常数组：取第一个可播 HTTP(S) 链接，再按元数据推断。
/// 没有任何可播链接时写回空 `url` + `unknown`，避免客户端退回请求值造成虚标。
pub fn apply_quality(data: &mut Value, quality: &str) {
    // 在持有可变借用之前读取只读元数据，避免同一作用域内同时借用 data。
    let pre_ext = container_ext(data);
    let pre_bitrate = bitrate_kbps(data);
    let Some(m) = data.as_object_mut() else { return };
    let raw_url = m.get("url").cloned();
    let (urls, original_array): (Vec<String>, bool) = match raw_url {
        Some(Value::Array(a)) => {
            let list = a
                .iter()
                .map(|v| v.as_str().map(|s| s.trim().to_string()).unwrap_or_default())
                .collect::<Vec<_>>();
            (list, true)
        }
        Some(Value::String(s)) => (vec![s.trim().to_string()], false),
        _ => return,
    };

    let mut resolution;
    let chosen: Option<(String, Option<usize>)>;
    if urls.len() > 1 && urls.len() <= QUALITIES.len() {
        let chain = fallback_chain(quality);
        let mut picked: Option<usize> = None;
        for code in &chain {
            if let Some(idx) = QUALITIES.iter().position(|q| q == code) {
                if idx < urls.len() && is_http_url(&urls[idx]) {
                    picked = Some(idx);
                    break;
                }
            }
        }
        let requested_norm = normalize_code(quality).unwrap_or("128");
        let ext = pre_ext;
        let bitrate = pre_bitrate;
        if let Some(idx) = picked {
            let code = QUALITIES[idx];
            let reason = if code == requested_norm { "aligned_requested_slot" } else { "aligned_fallback_slot" };
            resolution = QualityResolution {
                code,
                requested: requested_norm.to_string(),
                source: "index",
                confidence: "exact",
                aligned: true,
                url_index: Some(idx),
                container: ext,
                bitrate_kbps: bitrate,
                bit_depth: None,
                sample_rate: None,
                reason,
            };
            chosen = Some((urls[idx].clone(), Some(idx)));
        } else {
            resolution = QualityResolution {
                code: UNKNOWN_QUALITY,
                requested: requested_norm.to_string(),
                source: "unknown",
                confidence: "unknown",
                aligned: true,
                url_index: None,
                container: ext,
                bitrate_kbps: bitrate,
                bit_depth: None,
                sample_rate: None,
                reason: "no_playable_url_in_fallback_chain",
            };
            chosen = None;
        }
    } else {
        let picked = urls.iter().position(|u| is_http_url(u));
        if let Some(idx) = picked {
            // 单链接时先把候选 URL 放到 data.url，供 container_ext 从 URL 后缀取扩展名。
            m.insert("url".to_string(), json!(urls[idx]));
            resolution = infer_single(&Value::Object(m.clone()), quality, true);
            resolution.url_index = Some(idx);
            chosen = Some((urls[idx].clone(), Some(idx)));
        } else {
            let mut r = infer_single(&Value::Object(m.clone()), quality, true);
            r.code = UNKNOWN_QUALITY;
            r.source = "unknown";
            r.confidence = "unknown";
            r.reason = "no_playable_url";
            resolution = r;
            chosen = None;
        }
    }
    let actual = resolution.code;
    resolution.aligned = urls.len() > 1 && urls.len() <= QUALITIES.len();
    m.insert("quality".to_string(), json!(actual));
    m.insert("quality_info".to_string(), resolution.to_json());
    match chosen {
        Some((url, _)) => {
            m.insert("url".to_string(), json!(url));
        }
        None => {
            m.insert("url".to_string(), json!(""));
        }
    }
    if original_array {
        m.insert("url_list".to_string(), json!(urls));
    }
}

fn flag(v: Option<&Value>) -> bool {
    match v {
        Some(Value::Bool(b)) => *b,
        Some(Value::Number(n)) => n.as_f64().map(|x| x != 0.0).unwrap_or(false),
        Some(Value::String(s)) => matches!(s.trim().to_ascii_lowercase().as_str(), "1" | "true" | "yes"),
        _ => false,
    }
}

fn optional_flag(v: Option<&Value>) -> Option<bool> {
    match v {
        None | Some(Value::Null) => None,
        _ => Some(flag(v)),
    }
}

fn opt_number(v: Option<&Value>) -> Option<f64> {
    value_as_f64(v).filter(|n| *n > 0.0)
}

fn opt_text(v: Option<&Value>) -> Option<String> {
    match v? {
        Value::String(s) if !s.trim().is_empty() => Some(s.trim().to_string()),
        Value::Number(n) => Some(n.to_string()),
        _ => None,
    }
}

fn quality_capability_report(hash: &str, entries: HashMap<&'static str, Value>, raw_extras: Vec<String>) -> Value {
    let mut options = Vec::with_capacity(SPECS.len());
    let mut best_quality: Option<(&'static str, u16)> = None;
    let mut best_downloadable: Option<(&'static str, u16)> = None;

    for s in SPECS.iter() {
        let entry = entries.get(s.code);
        let reported = entry.is_some();
        let exists = entry.map(|e| flag(e.get("exists"))).unwrap_or(false);
        let obtainable = entry.and_then(|e| optional_flag(e.get("obtainable")));
        let free_listen = entry.map(|e| flag(e.get("free_listen"))).unwrap_or(false);
        let need_vip = entry.map(|e| flag(e.get("need_vip"))).unwrap_or(false);
        let require_vip_type = entry.and_then(|e| opt_text(e.get("require_vip_type")));
        let filesize = entry.and_then(|e| opt_number(e.get("size").or_else(|| e.get("filesize"))));
        let size_text = entry.and_then(|e| opt_text(e.get("size_text")));
        let bitrate = entry.and_then(|e| opt_number(e.get("bitrate").or_else(|| e.get("bit_rate"))));
        let container = entry.and_then(|e| {
            e.get("extname")
                .or_else(|| e.get("extName"))
                .or_else(|| e.get("ext"))
                .and_then(|v| v.as_str())
                .and_then(normalize_ext)
        });

        let selectable = s.downloadable && reported && exists && obtainable == Some(true);
        let reason = if !s.downloadable {
            if !reported {
                "not_reported"
            } else if !exists {
                "not_provided"
            } else {
                "unsupported_tier"
            }
        } else if !reported {
            "not_reported"
        } else if !exists {
            "not_provided"
        } else if obtainable == Some(true) {
            "available"
        } else if obtainable.is_none() {
            "obtainability_not_reported"
        } else if free_listen {
            "free_listen_only"
        } else {
            "not_obtainable"
        };

        if exists && best_quality.map(|(_, p)| s.priority > p).unwrap_or(true) {
            best_quality = Some((s.code, s.priority));
        }
        if selectable && best_downloadable.map(|(_, p)| s.priority > p).unwrap_or(true) {
            best_downloadable = Some((s.code, s.priority));
        }

        options.push(json!({
            "quality": s.code,
            "label": s.label,
            "reported": reported,
            "exists": exists,
            "obtainable": obtainable,
            "free_listen": free_listen,
            "need_vip": need_vip,
            "require_vip_type": require_vip_type,
            "filesize": filesize,
            "size_text": size_text,
            "bitrate": bitrate,
            "container": container,
            "downloadable": s.downloadable,
            "selectable": selectable,
            "reason": reason,
        }));
    }

    json!({
        "hash": hash.trim().to_ascii_lowercase(),
        "best_quality": best_quality.map(|(code, _)| code),
        "best_downloadable": best_downloadable.map(|(code, _)| code),
        "options": options,
        "unrecognized_qualities": raw_extras,
    })
}

/// 给 `/privilege/lite` 的原始响应附加 `quality_capabilities`（不删改任何上游字段）。
///
/// 逐档状态来自当前凭证下的 `quality_vip`：`exists` 表示歌曲有该档资源，
/// `obtainable` 表示当前账号可获取，两者都为真且档位已验证可下载时才会
/// `selectable=true`。`free_listen` 单独保留，不当作完整下载权益。
/// 若上游没有返回 `quality_vip`，只把 `relate_goods` 当作「歌曲有该档」的线索，
/// 此时 obtainable 为 null、selectable 为 false，不猜测账号权益。
pub fn enrich_privilege_capabilities(resp: &mut Value) {
    let Some(obj) = resp.as_object_mut() else { return };
    let quality_vip = match obj.get("quality_vip").cloned() {
        Some(Value::String(s)) => serde_json::from_str::<Value>(&s).ok(),
        other => other,
    };
    let data = obj.get("data").cloned();

    let mut songs: Vec<Value> = Vec::new();
    let mut source = "unavailable";
    let mut any_quality_vip = false;

    if let Some(entries) = quality_vip.as_ref().and_then(|v| v.as_array()) {
        for entry in entries {
            let Some(record) = entry.as_object() else { continue };
            let Some(hash) = record.get("hash").and_then(|v| v.as_str()) else { continue };
            let mut known: HashMap<&'static str, Value> = HashMap::new();
            let mut extras: Vec<String> = Vec::new();
            if let Some(qualities) = record.get("qualities").and_then(|v| v.as_array()) {
                for item in qualities {
                    let Some(q) = item.get("quality").and_then(|v| v.as_str()) else { continue };
                    match normalize_code(q) {
                        Some(code) => {
                            known.insert(code, item.clone());
                        }
                        None => extras.push(q.to_string()),
                    }
                }
            }
            if !known.is_empty() || !extras.is_empty() {
                any_quality_vip = true;
                songs.push(quality_capability_report(hash, known, extras));
            }
        }
    }

    if any_quality_vip {
        source = "quality_vip";
    } else if let Some(records) = data.as_ref().and_then(|v| v.as_array()) {
        // 兼容上游 quality_vip 缺失：仅报告歌曲目录中存在哪些档，不推断可获取性。
        for record in records {
            let Some(rec) = record.as_object() else { continue };
            let Some(hash) = rec.get("hash").and_then(|v| v.as_str()) else { continue };
            let mut known: HashMap<&'static str, Value> = HashMap::new();
            let mut extras: Vec<String> = Vec::new();
            if let Some(goods) = rec.get("relate_goods").and_then(|v| v.as_array()) {
                for item in goods {
                    let Some(q) = item.get("quality").and_then(|v| v.as_str()) else { continue };
                    match normalize_code(q) {
                        Some(code) => {
                            known.entry(code).or_insert_with(|| json!({"exists": 1}));
                        }
                        None => {
                            if !extras.iter().any(|x| x == q) {
                                extras.push(q.to_string());
                            }
                        }
                    }
                }
            }
            if !known.is_empty() || !extras.is_empty() {
                source = "relate_goods";
                songs.push(quality_capability_report(hash, known, extras));
            }
        }
    }

    obj.insert(
        "quality_capabilities".to_string(),
        json!({
            "schema": 1,
            "source": source,
            "songs": songs,
        }),
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn aliases_and_unknown_are_normalized() {
        assert_eq!(normalize_code("HI-RES"), Some("high"));
        assert_eq!(normalize_code("Viper_Tape"), Some("viper_tape"));
        assert_eq!(normalize_code("lossless"), Some("flac"));
        assert_eq!(normalize_code("wav"), None);
        assert_eq!(fallback_chain("viper_tape"), vec!["viper_tape", "high", "flac", "320", "128"]);
        assert_eq!(fallback_chain("viper_atmos"), vec!["viper_atmos", "high", "flac", "320", "128"]);
        assert_eq!(fallback_chain("unknown"), vec!["128"]);
    }
}
