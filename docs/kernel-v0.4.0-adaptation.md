# 上游 Rust 内核 v0.4.0 适配说明

> 对应上游：`JunRutey/kugou-api-core` [v0.4.0](https://github.com/JunRutey/kugou-api-core/releases/tag/v0.4.0)（2026-12-26）。
> 本仓库原基线为 v0.3.0（lite 概念版 / standard 标准版双身份）。v0.4.0 保持路由集合与 `membership_summary` 六字段契约不变，但对会员等级来源、音质标签与档位元数据构成破坏性更新。

## 1. 会员摘要与账号状态

- 上游 `/user/vip/detail` 为 Lite/Standard 都注入 `data.membership_summary`。标准版主查询已切到官方 V3 `/vipos/v1/vip_info/detail/query` → V2 `/vip/user/vipinfoV2`，`vip_type=6` 只是类型码，不是等级；`busi_vip`/`is_vip` 是概念版遗留字段，不能用来判断标准版主站会员状态。
- `lib/services/kugou_api/kugou_models.dart`：`KugouUserVipDetail` 保留 `isMember`、`memberType`、`growthScore`、`membershipIdentity`、`levelSource`；`vipLevel` 只接受 `membership_summary` 中会员且正整数的 `level`。存在摘要时 `isVip` 以 `is_member` 为准；Standard 的 `expireTime` 从顶层（及嵌套 `vipinfo`）的 `su_vip_end_time`/`svip_end_time`/`vip_end_time` 取最晚可解析值。
- `lib/saver/saver_account_stats.dart` + `saver_account_stats_view.dart`：会员等级文案按 `member_type` 区分——`suvip → SVIP N`、`vip → VIP N`、`none`/缺失 →「暂无数据」。Lite 继续展示「畅听会员 / 概念会员」两条 `busi_vip` 业务线；Standard 只展示一条基于 `membership_summary` 的状态行（超级会员 / 音乐会员 / 会员状态），不再把概念业务线缺失误报成「未开通」。
- `lib/services/kugou_api/kugou_api_client.dart` 的 `getUserVipDetail`：校验业务成功码且 `data.membership_summary.is_member` 为布尔值；上游 V3/V2 都失败但保留 `data` 的响应按「会员信息暂未同步」失败处理，不当作确认未开通。
- `test/saver/saver_account_stats_test.dart`：覆盖普通会员 `VIP N`、Standard `membership_summary` 正/反向解析、到期时间、Standard 面板控件以及摘要缺失时显示「暂无数据」。

## 2. 音质档位、能力诊断与展示

- `KugouQuality` 集中维护 `labels` / `typeIds` / `priorities` / `normalizeCode` / `requiresClientDsp`，对齐上游 `quality.rs` 的 11 档 `SPECS`：`320` 为「高品音质」、`super` 为「Hi-Res(super)」、新增 `viper_hifi`（`type_id=53`）与 `viper_atmos3`（`type_id=99`）；别名含 `viper_clear2 → viper_clear`。`labelOf`/`typeIdOf` 先归一，未识别档展示「未知音质」。`/v6/priv_url` 的 9 档 `QUALITIES` 下标契约不变。
- `KugouQualityCapabilities` 继续优先消费 Rust 注入的 `quality_capabilities.options`，解析 `type_id`、`default_listen_gate`、`requires_client_dsp`；`reason` 分支顺序与上游一致（`reported`/`exists` 先于档位可下载性）。旧内核无规范块时，原始 `quality_vip`（含 JSON 字符串）与 `relate_goods` 回退也识别全部 11 档并补全官方标签/DSP 元数据。下载目录仍只开放上游 `downloadable=true` 的五档。
- **DSP 边界**：上游 `requires_client_dsp=true` 档位为母带、全景声、全景声3.0、蝰蛇HiFi、蝰蛇超清。其中 `viper_tape`（蝰蛇母带）仍可下载，但官方原生母带处理链不可移植；下载对话框、批量下载选择器与设置页「蝰蛇母带音源」均明确提示「需官方客户端原生音效引擎支持（本应用按原始码流解码）」。`viper_hifi`/`viper_atmos3` 仍为 `downloadable=false`，只做能力诊断，不开放下载或播放入口。
- **歌曲菜单徽章** `lib/widgets/song_menu_info_badges.dart`：优先使用 `KugouQualityCapabilities.parse` 的规范化结果，`relate_goods` 也先归一；展示顺序对齐 SPECS 优先级（新增全景声3.0 / HiFi / Hi-Res(super)），支持 `viper_clear2` 别名与字符串形态 `quality_vip`。保留既有的「可获取/可试听优先于仅存在」展示口径。
- **取流与诊断**：`KugouApiClient.downgradeChain/qualityRank/isLosslessOrBetter` 支持新档与别名；`viper_hifi`/`viper_atmos3` 不再先走固定 9 档的 `/song/url/new`，而是走 `/song/url`（v5）单档取流，由内核按证据回写实际档位；降级比较使用规范化代号并保留更优的已解析结果。`KugouPlayUrl` 新增 `KugouPlayQualityInfo`，保留 `quality_info` 的 `code/label/type_id/requires_client_dsp/requested/source/confidence/reason` 与位深、采样率、码率等证据；`unknown` 展示为「未知音质」，省流变体原始请求串保留在 `requested`。
- 上游 `/song/url` 的 `usable_quality`、`usable_quality_auto`、`quality_demotion` 均为 opt-in，默认不发送，本版保持关闭，待真实标准版账号灰度验证后再评估。

## 3. 预编译内核与 CI

- `android/app/src/main/jniLibs/arm64-v8a/libkugou_server.so` 已替换为上游 v0.4.0 预编译产物（SHA-256 `c85bb6eddafeb3866b1b2a2f6a0819ac032e12474844c5a75ffa6ba981fc8603`）。
- `.github/actions/prebuilt-kernel/action.yml` 仍自动拉取最新 Release 并校验 SHA-256，同时增加 `/user/info`、`membership_summary`、`viper_hifi` 标记检查，避免意外拉到 v0.3.x 旧库；`kernel-version` 只能指定包含这些标记的兼容 tag，回滚到 v0.3.x 需同时回退标记校验与对应 Dart 适配。
- README 的本地源码编译基线更新为 `v0.4.0`。

## 4. 验证范围与限制

- 静态回归由 `Stability Checks` 工作流远端执行（本地不构建）。`test/services/kugou_download_quality_test.dart`、`kugou_quality_chain_test.dart`、`kugou_play_url_quality_info_test.dart`、`test/widgets/song_menu_info_badges_test.dart` 覆盖 11 档元数据、别名、DSP/gate、reason、降级链、`quality_info` 与新档位徽章。
- 标准版 `quality_rights` 与 `viper_hifi` / `viper_atmos3` 实网返回结构仍属上游静态逆向结论，需有效 SVIP token 做实网确认；本应用不含官方原生 DSP 效果链，不会绕过任何权益校验。`data.quality_rights` 暂未建模/展示，属于后续可选诊断能力，当前五档下载仍以 `/privilege/lite` 能力与实际取址校验为准。
