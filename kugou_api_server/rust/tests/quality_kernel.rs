//! 音质内核与权益能力规范化的无网络回归测试。

use kugou_server::modules::quality::{
    apply_quality, enrich_privilege_capabilities, fallback_chain, infer_single, is_http_url,
    normalize_code, quality_from_bitrate,
};
use serde_json::{json, Value};

fn urls9() -> Vec<Value> {
    (0..9).map(|_| json!("")).collect()
}

#[test]
fn aligned_array_uses_slot_truth_not_bitrate() {
    let mut slots = urls9();
    slots[3] = json!("https://cdn.example/high");
    let mut data = json!({
        "url": slots,
        "extName": "mp3",
        "bitRate": 128000,
        "fileSize": 1000,
        "timeLength": 240,
        "quality": "viper_tape"
    });
    apply_quality(&mut data, "high");
    assert_eq!(data["quality"], "high");
    assert_eq!(data["quality_info"]["source"], "index");
    assert_eq!(data["quality_info"]["confidence"], "exact");
    assert_eq!(data["quality_info"]["aligned"], true);
    assert_eq!(data["quality_info"]["url_index"], 3);
    assert_eq!(data["url"], "https://cdn.example/high");
    assert_eq!(data["url_list"].as_array().unwrap().len(), 9);
}

#[test]
fn master_request_skips_unverified_special_tiers_and_keeps_requested_downgrade_order() {
    // Only atmos/multitrack/hi-res exist: normal playback asking for master must NOT
    // silently land on spatial/multitrack. It should use Hi-Res and label it Hi-Res.
    let mut slots = urls9();
    slots[3] = json!("https://cdn.example/high");
    slots[4] = json!("https://cdn.example/multitrack");
    slots[5] = json!("https://cdn.example/atmos");
    let mut data = json!({"url": slots, "extName": "flac", "fileSize": 18241000});
    apply_quality(&mut data, "viper_tape");
    assert_eq!(data["url"], "https://cdn.example/high");
    assert_eq!(data["quality"], "high");
    assert_eq!(data["quality_info"]["reason"], "aligned_fallback_slot");
}

#[test]
fn explicit_special_request_tries_its_own_slot_first() {
    let mut slots = urls9();
    slots[3] = json!("https://cdn.example/high");
    slots[5] = json!("https://cdn.example/atmos");
    let mut data = json!({"url": slots});
    apply_quality(&mut data, "viper_atmos");
    assert_eq!(data["quality"], "viper_atmos");
    assert_eq!(data["url"], "https://cdn.example/atmos");

    // If the explicitly chosen special tier is absent, fall back to ordinary ladder only.
    let mut only_tape = urls9();
    only_tape[6] = json!("https://cdn.example/tape");
    let mut data2 = json!({"url": only_tape});
    apply_quality(&mut data2, "viper_atmos");
    assert_eq!(data2["quality"], "unknown");
    assert_eq!(data2["url"], "");
    assert_eq!(data2["quality_info"]["reason"], "no_playable_url_in_fallback_chain");
}

#[test]
fn all_empty_or_non_http_urls_do_not_leave_a_deceptive_raw_array() {
    let mut data = json!({"url": ["", "javascript:alert(1)", "ftp://cdn.example/a.mp3"]});
    apply_quality(&mut data, "high");
    assert_eq!(data["url"], "");
    assert_eq!(data["quality"], "unknown");
    assert_eq!(data["quality_info"]["source"], "unknown");
    assert_eq!(data["quality_info"]["reason"], "no_playable_url_in_fallback_chain");
    assert!(is_http_url("https://cdn.example/a"));
    assert!(is_http_url("HTTP://cdn.example/a"));
    assert!(!is_http_url(""));
    assert!(!is_http_url("https://"));
    assert!(!is_http_url("file:///tmp/a.flac"));
}

#[test]
fn single_link_without_evidence_is_unknown_not_128_or_requested_master() {
    let mut data = json!({"url": ["https://cdn.example/opaque"]});
    apply_quality(&mut data, "viper_tape");
    assert_eq!(data["quality"], "unknown");
    assert_eq!(data["quality_info"]["confidence"], "unknown");
    assert_eq!(data["quality_info"]["reason"], "missing_bitrate_evidence");
    assert_eq!(data["url"], "https://cdn.example/opaque");
    assert_eq!(quality_from_bitrate(&data), "unknown");
}

#[test]
fn single_link_inference_is_evidence_based_and_never_claims_master() {
    // 1663 kbps FLAC without tier declaration: can only infer Hi-Res band, with low confidence.
    let data = json!({
        "url": ["https://cdn.example/a.flac"],
        "fileSize": 37219528, "timeLength": 179, "extName": "flac"
    });
    let r = infer_single(&data, "viper_tape", true);
    assert_eq!(r.code, "high");
    assert_eq!(r.source, "inferred");
    assert_eq!(r.confidence, "low");
    assert_eq!(r.reason, "bitrate_above_1500kbps_without_tier_evidence");
    assert_ne!(r.code, "viper_tape");

    // 24bit/96kHz metadata is stronger than pure bitrate, but still not a marketing tier claim.
    let hires_meta = json!({
        "url": ["https://cdn.example/a.flac"],
        "extName": "flac", "bitDepth": 24, "sampleRate": 96000,
        "fileSize": 30000000, "timeLength": 180
    });
    let r2 = infer_single(&hires_meta, "viper_tape", true);
    assert_eq!(r2.code, "high");
    assert_eq!(r2.confidence, "medium");
    assert_eq!(r2.bit_depth, Some(24));
    assert_eq!(r2.sample_rate, Some(96000));
    assert_eq!(r2.to_json()["label"], "Hi-Res");

    let cd_meta = json!({
        "extName": "flac", "bitDepth": 16, "sampleRate": 44100,
        "fileSize": 21000000, "timeLength": 240
    });
    let r3 = infer_single(&cd_meta, "high", true);
    assert_eq!(r3.code, "flac");
    assert_eq!(r3.confidence, "high");
    assert_eq!(r3.reason, "cd_format_metadata_and_lossless_container");
}

#[test]
fn lossy_container_cannot_become_lossless_but_lossless_without_bitrate_is_unknown() {
    let ogg = json!({"extName": "ogg", "fileSize": 3194531, "timeLength": 259});
    assert_eq!(infer_single(&ogg, "high", true).code, "128");

    let mp3 = json!({"extName": "MP3", "bitRate": 320000});
    assert_eq!(infer_single(&mp3, "flac", true).code, "320");

    let flac_no_bitrate = json!({"extName": "flac"});
    let r = infer_single(&flac_no_bitrate, "high", true);
    assert_eq!(r.code, "unknown");
    assert_eq!(r.confidence, "unknown");
}

#[test]
fn declared_quality_only_trusted_when_policy_allows() {
    let data = json!({
        "url": "https://cdn.example/file",
        "quality": "viper_tape",
        "extName": "mp3", "bitRate": 128000
    });
    let trusted = infer_single(&data, "viper_tape", true);
    assert_eq!(trusted.code, "viper_tape");
    assert_eq!(trusted.source, "declared");

    // /v5/url echo must not override stronger container/bitrate evidence.
    let v5 = infer_single(&data, "viper_tape", false);
    assert_eq!(v5.code, "128");
    assert_eq!(v5.source, "inferred");
}

#[test]
fn url_extension_and_numeric_strings_are_supported() {
    let data = json!({
        "url": "https://cdn.example/path/song.FLAC?sign=abc.def&x=1",
        "fileSize": "24000000", "timeLength": "240.0"
    });
    let r = infer_single(&data, "high", true);
    assert_eq!(r.container.as_deref(), Some("flac"));
    assert_eq!(r.code, "flac");
    assert!((r.bitrate_kbps.unwrap() - 800.0).abs() < 0.001);
}

#[test]
fn aliases_and_fallback_chain_are_stable() {
    assert_eq!(normalize_code("HI-RES"), Some("high"));
    assert_eq!(normalize_code(" sq "), Some("flac"));
    assert_eq!(normalize_code("wav"), None);
    assert_eq!(fallback_chain("viper_tape"), vec!["viper_tape", "high", "flac", "320", "128"]);
    assert_eq!(fallback_chain("viper_atmos"), vec!["viper_atmos", "high", "flac", "320", "128"]);
    assert_eq!(fallback_chain("super"), vec!["super", "high", "flac", "320", "128"]);
    assert_eq!(fallback_chain("nonsense"), vec!["128"]);
}

fn capability(resp: &Value, quality: &str) -> Value {
    resp["quality_capabilities"]["songs"][0]["options"]
        .as_array()
        .unwrap()
        .iter()
        .find(|o| o["quality"] == quality)
        .cloned()
        .unwrap()
}

#[test]
fn privilege_capabilities_distinguish_exists_obtainable_and_downloadable() {
    let mut resp = json!({
        "status": 1,
        "data": [{"hash": "ABC", "privilege": 10, "relate_goods": [{"quality": "high"}, {"quality": "viper_tape"}]}],
        "quality_vip": [{
            "hash": "abc",
            "qualities": [
                {"quality": "viper_tape", "exists": 1, "obtainable": 1, "need_vip": 1, "require_vip_type": "suvip", "size_text": "145.2M", "size": 152253235, "extname": "flac", "bitrate": 4608000},
                {"quality": "viper_atmos", "exists": 1, "obtainable": 1, "require_vip_type": "suvip"},
                {"quality": "high", "exists": 1, "obtainable": 0, "need_vip": 1},
                {"quality": "flac", "exists": 1, "obtainable": 0, "free_listen": 1},
                {"quality": "320", "exists": 1},
                {"quality": "128", "exists": 1, "obtainable": 1},
                {"quality": "future_code", "exists": 1, "obtainable": 1}
            ]
        }]
    });
    enrich_privilege_capabilities(&mut resp);
    assert_eq!(resp["status"], 1, "原始响应字段必须保留");
    let cap = &resp["quality_capabilities"];
    assert_eq!(cap["schema"], 1);
    assert_eq!(cap["source"], "quality_vip");
    let song = &cap["songs"][0];
    assert_eq!(song["hash"], "abc");
    assert_eq!(song["best_quality"], "viper_tape");
    assert_eq!(song["best_downloadable"], "viper_tape");
    assert_eq!(song["unrecognized_qualities"], json!(["future_code"]));

    let tape = capability(&resp, "viper_tape");
    assert_eq!(tape["selectable"], true);
    assert_eq!(tape["reason"], "available");
    assert_eq!(tape["require_vip_type"], "suvip");
    assert_eq!(tape["container"], "flac");
    assert_eq!(tape["size_text"], "145.2M");

    let atmos = capability(&resp, "viper_atmos");
    assert_eq!(atmos["exists"], true);
    assert_eq!(atmos["obtainable"], true);
    assert_eq!(atmos["downloadable"], false);
    assert_eq!(atmos["selectable"], false);
    assert_eq!(atmos["reason"], "unsupported_tier");

    let high = capability(&resp, "high");
    assert_eq!(high["selectable"], false);
    assert_eq!(high["reason"], "not_obtainable");

    let flac = capability(&resp, "flac");
    assert_eq!(flac["obtainable"], false);
    assert_eq!(flac["free_listen"], true);
    assert_eq!(flac["selectable"], false);
    assert_eq!(flac["reason"], "free_listen_only", "试听不等于可完整下载");

    let q320 = capability(&resp, "320");
    assert_eq!(q320["obtainable"], Value::Null);
    assert_eq!(q320["selectable"], false, "缺少 obtainable 时不能猜可获取");
    assert_eq!(q320["reason"], "obtainability_not_reported");

    let standard = capability(&resp, "128");
    assert_eq!(standard["selectable"], true);

    let super_q = capability(&resp, "super");
    assert_eq!(super_q["reported"], false);
    assert_eq!(super_q["reason"], "not_reported");
}

#[test]
fn privilege_capabilities_fall_back_to_catalog_only_without_claiming_entitlement() {
    let mut resp = json!({
        "status": 1,
        "data": [{"hash": "H1", "relate_goods": [{"quality": "high"}, {"quality": "flac"}, {"quality": "high"}]}]
    });
    enrich_privilege_capabilities(&mut resp);
    assert_eq!(resp["quality_capabilities"]["source"], "relate_goods");
    assert_eq!(resp["quality_capabilities"]["songs"][0]["best_downloadable"], Value::Null);
    let high = capability(&resp, "high");
    assert_eq!(high["exists"], true);
    assert_eq!(high["obtainable"], Value::Null);
    assert_eq!(high["selectable"], false);
    assert_eq!(high["reason"], "obtainability_not_reported");

    // 非对象 / 空响应不得 panic。
    let mut scalar = json!("unexpected");
    enrich_privilege_capabilities(&mut scalar);
    assert_eq!(scalar, json!("unexpected"));
    let mut empty = json!({});
    enrich_privilege_capabilities(&mut empty);
    assert_eq!(empty["quality_capabilities"]["source"], "unavailable");
    assert_eq!(empty["quality_capabilities"]["songs"], json!([]));
}

#[test]
fn quality_vip_as_json_string_is_supported() {
    let quality_vip = json!([{"hash": "h", "qualities": [{"quality": "flac", "exists": 1, "obtainable": 1}]}]);
    let mut resp = json!({"status": 1, "quality_vip": quality_vip.to_string()});
    enrich_privilege_capabilities(&mut resp);
    assert_eq!(resp["quality_capabilities"]["songs"][0]["best_downloadable"], "flac");
}
