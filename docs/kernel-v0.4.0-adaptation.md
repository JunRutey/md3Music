# 上游 Rust 内核 v0.4.0 适配说明

> 对应上游：`JunRutey/kugou-api-core` [v0.4.0](https://github.com/JunRutey/kugou-api-core/releases/tag/v0.4.0)（2026-12-26）。
> 本仓库原基线为 v0.3.0（lite 概念版 / standard 标准版双身份）。v0.4.0 保持路由集合与 `membership_summary` 六字段契约不变，但对会员等级来源、音质标签与档位元数据构成破坏性更新。

## 1. 会员等级口径（P0）

- 上游标准版 `/user/vip/detail` 主查询已切到官方 V3 `/vipos/v1/vip_info/detail/query` → V2 `/vip/user/vipinfoV2`，`data.membership_summary.level` 仅在 `is_member=true` 且存在正整数 `svip_level` 时有值；`vip_type=6` 只是超级 VIP 类型码，不是等级。
- `lib/services/kugou_api/kugou_models.dart`：`KugouUserVipDetail.fromJson` 移除 `vip_level ?? vip_type` 旧回退，仅接受 `data.membership_summary.level`（会员且正整数）。
- `lib/saver/saver_account_stats.dart`：`saverMembershipLevelText` 输出 `SVIP N`，空值或 `<= 0` 输出「暂无数据」。
- `test/saver/saver_account_stats_test.dart`：更新 `VIP N` 断言为 `SVIP N`，并补充 `membership_summary` 正向/反向解析回归。

## 2. 音质档位与标签

- `KugouQuality.labels` / `KugouQuality.typeIds` 对齐上游 `quality.rs` 的 11 档 `SPECS`：`320` 展示名改为「高品音质」，`super` 改为「Hi-Res(super)」，新增 `viper_hifi`（`type_id=53`、「蝰蛇HiFi」）与 `viper_atmos3`（`type_id=99`、「蝰蛇全景声3.0」）；上游 `/v6/priv_url` 的 9 档 `QUALITIES` 下标契约不变，新两档只走 `/v5/url` 与能力诊断。
- `KugouDownloadQuality.normalizeCode` 补齐 `viper_clear2` → `viper_clear` 家族归一及 `viper_hifi` / `viper_atmos3` 别名；机器判断以 `code` / `type_id` 为准，不依赖展示文案。
- `KugouQualityOption` 解析 `quality_capabilities.options` 的 `type_id`、`default_listen_gate`、`requires_client_dsp`，并提供 `dspNotice` 如实说明「需官方客户端原生音效引擎支持（本应用按原始码流解码）」；能力诊断排序改用上游 `SPECS` 优先级。
- 播放器与歌曲菜单的 320 展示文案同步为「高品音质」；下载面板仍只开放已验证的五档，不把新两档或 `requires_client_dsp=true` 档位纳入下载承诺。
- 上游 `/song/url` 的 `usable_quality`、`usable_quality_auto`、`quality_demotion` 均为 opt-in，默认不发送，本版保持关闭，待真实标准版账号灰度验证后再评估。

## 3. 预编译内核与 CI

- `android/app/src/main/jniLibs/arm64-v8a/libkugou_server.so` 已替换为上游 v0.4.0 预编译产物（SHA-256 `c85bb6eddafeb3866b1b2a2f6a0819ac032e12474844c5a75ffa6ba981fc8603`）。
- `.github/actions/prebuilt-kernel/action.yml` 仍自动拉取最新 Release 并校验 SHA-256，同时增加 `/user/info`、`membership_summary`、`viper_hifi` 标记检查，避免意外拉到 v0.3.x 旧库；需要回滚时可用 `kernel_version` 输入指定 tag。
- README 的本地源码编译基线更新为 `v0.4.0`。

## 4. 验证范围与限制

- 静态回归由 `Stability Checks` 工作流远端执行（本地不构建）。
- 标准版 `quality_rights` 与 `viper_hifi` / `viper_atmos3` 实网返回结构仍属上游静态逆向结论，需有效 SVIP token 做实网确认；本应用不含官方原生 DSP 效果链，不会绕过任何权益校验。
