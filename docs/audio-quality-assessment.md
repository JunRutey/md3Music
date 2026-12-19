# 更高音质可行性评估：Hi-Fi / Hi-Res、蝰蛇母带、全无损 WAV

> 评估对象：当前 `rust-local-force` 分支的 Android 音频保存器（默认入口 `lib/saver/saver_app.dart`）。
> 结论基于仓库内 Dart/Rust 源码、原完整播放器实现，以及 `.debug/KuGouMusicApi/module/privilege_lite.js`、`song_url_new.js` 参考实现。**这是代码与接口层面的可行性评估，没有升级超级 VIP、没有绕过任何加密或权益校验，也没有对超会账号的母带返回做真机 A/B 听感测试。** 某一首歌/某个账号最终能否拿到某档，必须以有效凭证下 `/privilege/lite` 的 `exists/obtainable/require_vip_type` 和真实返回 URL 的文件头为准。

## 1. 一句话结论

| 档位 | 现状 | 后续可行性 | 主要条件 |
| --- | --- | --- | --- |
| 无损 FLAC（SQ，约 16bit/44.1kHz） | 已可获取、保存（当前实际观测到的最高档） | 保持 | 有效 VIP 权益 + 歌曲有无损源 |
| Hi-Fi / Hi-Res（`high`，通常 24bit/96kHz 及以上） | 请求链已包含，Dart 已映射为「Hi-Res」，但当前账号实际只到无损 | **中高：主要是权益与诊断问题，不是从零开发** | 需要能获取 `high` 的会员权益；歌曲 `relate_goods` 中存在 level 6 的 `high`；修复真实档位识别并验证 |
| 蝰蛇母带（`viper_tape`） | 播放/保存代码已经把它列为第一优先请求档；Rust 已纳入 9 档请求 | **取决于超级 VIP**。有超会权益且返回普通可解码音频时可做；普通 VIP 不能靠改代码合法获得 | 参考实现标注需要 `suvip`（超级 VIP）；还需确认母带文件的实际容器/编码不是私有加密格式 |
| 全无损 WAV | 落盘管线已识别 RIFF/WAV 魔数并可用 `.wav` 保存；酷狗无损以上实际通常是 FLAC | **作为更高音质：不可行/无意义；作为输出容器：技术上可行但不是音质升级** | WAV 只是无压缩 PCM 容器，同源同规格与 FLAC 样本完全一致；转码只会变大、可能丢标签，且需额外解码/转码组件 |

**建议顺序**：先把 Hi-Res（`high`）的权益与真实档位识别打通并实测 → 有超级 VIP 需求再评估 `viper_tape`（先确认格式开放可播）→ WAV 只作为可选的“兼容性导出”，不宣传为更高音质。

---

## 2. 当前链路做了什么

1. **保存入口** `lib/core/services/vip_audio_save_service.dart::saveSong`
   - 必须已登录且拿到非空 `vip_token`；
   - 调 `getVipHighQualityUrl()`，内部用 `quality: viper_tape` 走 `getSongUrlWithFallback()`；
   - 只接受：非试听、服务端回写的实际音质在 `qualityRank >= lossless`（无损/Hi-Res/蝰蛇母带）；
   - 下载后按文件头魔数识别 `fLaC/OggS/RIFF/MAC /wvpk/DSD /FORM/ftyp…`，目前 `kVipAudioExtensions` 已包含 `flac/mp3/ogg/opus/m4a/aac/wav/ape/wv/dsf/aiff`。
   - 因此“最高只到无损”**不是保存层只允许无损**；只要上游真的给出可识别的更高档，保存层会按真实格式落盘。

2. **播放入口** `lib/saver/saver_player.dart`
   - 有 `vip_token` 时优先请求 `KugouQuality.viperTape`，逐级回退；没有时请求标准档。
   - 本次已补齐：凭证缺失/试听片段时刷新会话重试、登录账号拒绝试听片段、提前结束自动续播、平台错误恢复、CDN 限速看门狗与降级。

3. **API 网关** `lib/services/kugou_api/kugou_api_client.dart`
   - `KugouQuality` 只定义了 5 档：`128`、`320`、`flac`、`high`(=Hi-Res)、`viper_tape`；
   - `downgradeChain('viper_tape') = [viper_tape, high, flac, 320, 128]`，等于实际只主动请求这 5 个 code；
   - 另有 `master = 'hi-res'` 常量，但请求链/排序/标签都未使用它，容易造成理解混淆；
   - `getSongUrl()` 对有 `vip_token` 的账号先请求 `/song/url/new`（Rust → `/v6/priv_url`），失败再 `/song/url`（Rust → `/v5/url`）。
   - 客户端已有 `getPrivilegeLite()` 和 `parsePrivilegeLiteResponse()`，可读取逐档 `exists/obtainable/need_vip/require_vip_type/size/extname`，适合后续做“此歌/此账号可用音质探测”。

4. **Rust 上游请求** `kugou_api_server/rust/src/modules/song_url_new.rs`
   - `/v6/priv_url` 的请求 `qualities` 共 9 档，顺序固定：
     `128, 320, flac, high, multitrack, viper_atmos, viper_tape, viper_clear, super`
   - 参考 Node 实现 `.debug/KuGouMusicApi/module/song_url_new.js` 使用同一数组；`/v5/url` 的 `quality` 则是直接传请求值。
   - 所以从请求能力看，Rust 已经覆盖了母带、全景声、超清、多轨、super；Dart 没有暴露/命名后四档，且没有针对它们设计回退或结果校验。

## 3. 为什么“只到无损”：三个层次的约束

### 3.1 账号权益是最可能的硬约束（产品/会员层面）

参考实现 `privilege_lite.js` 头部说明：

- `relate_goods` 的 `level`：`2=128`、`4=320`、`5=flac`、`6=Hi-Res`、`7=DSD`，其它特殊音质（蝰蛇/多轨等）为 `0`；`quality` 字段有独立 code。
- `quality_vip` 自述：`privilege !== 0` 的档位需要会员；注释明确写着：
  > 蝰蛇母带(`viper_tape`) 需要超级 VIP 才能播放；蝰蛇超清、蝰蛇全景声实测概念版 VIP 账号同样拿不到 url，一并按超级VIP处理。
- `QUALITY_VIP_TYPE = { viper_tape: 'suvip', viper_clear: 'suvip', viper_atmos: 'suvip' }`。
- 也就是说：**普通/概念版 VIP 的最高常规档位是 `high`（Hi-Res）及以下；蝰蛇系属于超级 VIP 权益。** 若当前账号只有无损权益（或只是普通 VIP 而歌曲没有更高可取档），代码再改也不会让上游给出有权益的母带 URL；除非升级会员。
- 账号实际是什么等级、是否只是登录/续期后 `vip_token` 未生效，需要结合另一个会话的凭证修复结果真机验证。当前保存器已在失败时尝试刷新会话，但权益本身不在客户端伪造范围内。

### 3.2 真实档位识别被“码率兜底”压扁（代码层面，可修）

`song_url_new.rs::apply_quality / quality_from_bitrate`：

- 若响应 `url` 是数组且长度 > 1，按 `qualities` 下标取；只有 `desired == idx` 时直接回写请求值。
- 若命中下标不是请求档（高质缺货往下退），或上游只返回一个链接，则用 `fileSize*8/timeLength`（或 bitRate）反推，规则只有四档：
  - `<=200kbps → 128`
  - `<=500kbps → 320`
  - `>1500kbps → high`
  - 其它 → `flac`
- 结果：高于 1500kbps 的 `viper_tape/viper_clear/viper_atmos/super/multitrack` 等都会被标成 `high`（Hi-Res），更低码率则可能误标 `flac`；显示和“实际档位记录”不可信。
- 对当前保存的影响：误标成 `high` 的母带链接仍可能因为 `high` 被当成 ≥无损而接受，所以通常不阻止“保存成功”，但会**错标音质**，也无法判断究竟拿到了母带还是 Hi-Res；如果误标 `flac` 同样会存成「无损音质」。
- `/v5/url` 的 `stamp_quality` 也用了同一套反推。另有潜在细节：若上游返回“单条最高可用链接”，`apply_quality` 因为 `indexed=false` 一律按码率反推，哪怕实际是 DSD/母带。

### 3.3 上游是否真的给链接 / URL 是否可解码（需要实测）

- `getSongUrlWithFallback` 每档逐次请求；`/song/url/new` 会丢弃 `priv_status==0`、`fail_process` 非空、fileSize<200KB 的结果；`/song/url` 对非标准档的 `fail_process` 含 `buy` 会拒绝。于是没有超会权益时请求 `viper_tape` 通常会空手退到 `high/flac/...`，最终停在账号可获得的最高档（当前就是无损）。
- 真实母带可能使用特殊容器/编码/加密，参考实现只负责拿到 URL；本项目不评估绕过 DRM/解密。若拿到的是需专有解码器的格式，Media3/just_audio 播放和当前下载原样落盘都不应宣称支持。

## 4. 分档评估

### 4.1 “HiFi” 到底是什么

- 若指普通宣传语中的 **Hi-Fi/无损/高解析**：无损 FLAC 已经是数学上无损；所谓 Hi-Fi 播放器更多指解码/耳放链路，不等于音源多了一档。
- 若指 **Hi-Res（酷狗 code `high`）**：这是明确存在的下一档。当前 Dart/Rust 已支持请求、识别（在响应结构正常时）和保存；缺的是账号能拿到 `high` 的真实证据，以及修复 3.2 的档位标签。
- 若“HiFi”指某个独立的付费品牌档：上述 9 个上游 code 中没有名为 `hifi` 的档位，应按产品实际映射到 `high` 或只是音效，不应虚构接口参数。
- 额外提醒：原完整应用里的「蝰蛇母带处理/母带链」是本地 10 段 EQ + 限幅 + 软削波 DSP（`lib/core/services/viper_master_service.dart`），是音效处理，不会增加源文件信息量；只有 `viper_tape` 才是更高音源档。

### 4.2 Hi-Res（`high`）——最现实的下一档

- 可行性：**中高**。请求链已有、保存层接受、Dart 标签已有「Hi-Res」。
- 前置条件：
  1. 账号持有能获取 `high` 的权益，凭证有效；
  2. 歌曲 `relate_goods/quality_vip` 中有 `high` 且可获取（不是所有歌都有高解析源）；
  3. 修复 Rust 真实档位回写/校验；排查为何当前账号请求 `viper_tape` 后最终只得到 FLAC；
  4. 带宽与存储：24bit/96kHz 立体声 PCM 约 4.6Mbps，FLAC 压缩后一首 4 分钟歌通常也远大于 CD 无损，下载时间更长、移动网络消耗更大。
- 代码量估计：主要是诊断探测、标签/枚举扩充和结果校验；如权益已具备，不需要新协议。
- 听感预期：取决于母带/混音本身，不是所有曲目都能盲听出差异；Hi-Res 也不是“蝰蛇母带”。

### 4.3 蝰蛇母带（`viper_tape`）

- 现状：**请求已优先包含它**（`getVipHighQualityUrl` 与保存器播放器都优先），并非“目前不支持请求”。未拿到通常是权益或上游返回不可用。
- 硬门槛：参考实现把 `viper_tape` 归为 `suvip`（超级 VIP）。概念版 VIP 拿不到时 `priv_status`/`fail_process` 会阻止使用，客户端不应绕过。
- 即使有超会，仍需实测三件事：
  1. `/privilege/lite?qualities=all` 对具体歌曲是否 `exists && obtainable`；
  2. 真实返回 URL 的 `Content-Type`、文件头魔数、位深/采样率、是否为普通 FLAC/WAV 或私有容器；
  3. 文件大小与 CDN 稳定性：码率越高越容易遇到限速，当前保存下载超时 30 分钟、播放器已做断点恢复与自动降档。
- 可行结论：
  - **只做“如实识别/显示蝰蛇母带”**：代码量小，修复 Rust 档位回写即可；
  - **要做到“可播放并可保存母带”**：前提是账号具备超会权益且上游返回标准可解码音频；当前保存魔数识别只覆盖常见公开容器。若返回私有加密格式，应明确标为不支持，不纳入承诺；
  - 原完整应用的母带音源档默认是实验开关（播放器降级顺序为：蝰蛇母带 → Hi-Res → 无损 → 高品 320kbps），本身也说明其可用性和兼容性并非稳定全量能力。

### 4.4 全无损 WAV

- WAV（RIFF/PCM）是**容器**，不是比 FLAC 更高的“无损等级”。同一位深/采样率下，FLAC 解码出的 PCM 样本与 WAV 完全一致：FLAC 只是无损压缩，WAV 是未压缩。
- 把现有无损 FLAC 转成 WAV：**不会增加任何细节/动态/声场**，只会变大（4 分钟 16bit/44.1kHz 立体声约 42MB；24bit/96kHz 立体声约 138MB，未计容器开销），并可能丢失 FLAC 内嵌标签/封面。
- 当前酷狗 9 档 code 中没有 `wav` 档；无损及以上 CDN 通常给 FLAC。若某个源本身就是 WAV，现有下载器已经能识别 `RIFF` 并以 `.wav` 写入音乐库；但这不是一个可主动选择的“更高级别”。
- 如果产品目标改成“所有保存都输出 WAV”：技术上可行（需引入 FLAC→PCM WAV 转码/重封装以及存储、进度、取消、临时空间管理），属于**格式兼容性/发烧友导出选项**，优先级应低于 Hi-Res 权益打通，并且必须如实标注“无损转码，非更高音质”。

### 4.5 其它上游已有但未接入的档位

- `viper_atmos`（参考标签「全景声」）：涉及空间音频/多声道，和普通立体声无损不是同类；解码与输出链路要求更高，且同样标注超会，短期不建议纳入。
- `viper_clear`（参考标签「超清」）：标注超会；真实规格与容器未验证。
- `super`：在参考实现的 `QUALITY_LEVEL` 中对应 level 7（注释与 DSD 同档）；是否可用、是什么编码、设备能否解码都需实测，不宜先写宣传文案。
- `multitrack`：多轨/伴奏类资源，不是普通单曲音质提升。
- 结论：这些应作为后续调研 backlog；在没有有效超会凭证与真实样本前，不修改产品承诺。

## 5. 建议的后续路线（若决定做开发）

1. **先探测、再承诺**：有效凭证下对多首不同版权/热度歌曲调用 `/privilege/lite`，记录每档 `exists/obtainable/require_vip_type/extname/bitrate/filesize`；同步对比 `/song/url/new` 的 `priv_status/fail_process/url_list/quality/extName`。
2. **修真实档位识别**：数组下标对齐时优先使用 `QUALITIES[idx]`；单链接时用扩展名 + 码率 + 位深/采样率探针综合判定；Dart `KugouQuality` 扩充 9 档标签与降级链（仍按账号实际权益请求，不绕过）。
3. **Hi-Res 优先**：把可用档位展示给用户、按最佳可获取档下载；补充大文件下载的进度/断点/校验。
4. **蝰蛇母带单独开关/标注**：只有超会账号探测到可获取且样本被证实可解码可保存时再启用；否则 UI 只展示“需超级 VIP/不可用”，不尝试规避。
5. **WAV 仅作为可选导出**：等核心无损/Hi-Res 稳定后，再评估内置转码库对 APK 体积和耗电的影响；默认仍保存原始 FLAC 更高效。

## 6. 需要向用户如实说明的未知项

- 本报告无法从静态代码确认当前账号是否为超级 VIP、当前 `vip_token` 是否已真正生效；这由另一个会话的凭证检查/真机结果决定。
- 不能保证每首歌都有 Hi-Res/母带；版权、出版方提供的 `relate_goods` 和账号权益三者缺一不可。
- “能拿到链接”与“能正确解码/听得出提升”是两件事；母带尤其需要真实样本验证容器与播放兼容性。
