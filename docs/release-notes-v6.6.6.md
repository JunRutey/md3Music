# MD3 音频保存器 v6.6.6

> Android · arm64-v8a · 音频保存器精简分支（`rust-local-force`）

这一版聚焦两件事：**让 Rust 音质服务内核如实识别档位**，以及**下载前必须由用户手动选择音质**。打开保存窗口不再自动取最高档或直接下载；音质是否可用以有效凭证下上游返回的权益与真实音频为准，客户端不绕过任何会员校验。

## ✨ 本版重点

### 1. Rust 音质服务内核精细化

- 新增统一音质内核 `kugou_api_server/rust/src/modules/quality.rs`，`/song/url/new`、`/song/url`、`/privilege/lite` 共用同一套档位元数据与判定口径。
- 完整覆盖九档请求：`128`、`320`、`flac`、`high`、`multitrack`、`viper_atmos`、`viper_tape`、`viper_clear`、`super`，统一别名归一化。
- **多链接数组按 `QUALITIES` 下标对齐时，档位以下标槽位为准**，不再被码率兜底覆盖。命中请求档或沿安全阶梯回退时都如实写回槽位档名，并记录命中下标。
- **安全回退**：常规播放请求母带不可用时按 `high → flac → 320 → 128` 向下退，不会误落到全景声、多轨等未验证特殊档；显式请求特殊档位时先尝试自身，再只回常规阶梯。
- **单链接证据化推断**：综合上游声明、容器、码率、位深、采样率判断；证据不足返回 `unknown`，不再把高于 1500kbps 的链接一律标成 Hi-Res，更不会冒充蝰蛇母带。`/song/url`（v5）不信任可能只是请求回显的 `quality` 字段，仅用容器与码率证据推断。
- 响应新增 `quality_info` 审计字段：判定来源（`index` / `declared` / `inferred` / `unknown`）、置信度、数组是否对齐、命中下标、容器、估算码率、位深、采样率、判定原因；同时保留请求档位，便于诊断。
- **`/privilege/lite` 权益能力规范化**：保留原始响应全部字段，附加 `quality_capabilities`。逐档给出 `reported`、`exists`、`obtainable`、`free_listen`、`need_vip`、`require_vip_type`、`filesize`、`size_text`、`bitrate`、`container`、`downloadable`、`selectable`、`reason`。
- 严格区分「歌曲有该档资源（`exists`）」与「当前账号可获取（`obtainable`）」；缺少 `obtainable` 不猜可下载，仅 `free_listen` 试听不当作完整下载权益；只有档位已验证可下载、`exists` 且 `obtainable` 为真才标记 `selectable=true`。
- 九档全部纳入诊断，但**只开放五档已验证下载**：蝰蛇母带、Hi-Res、无损音质、高音质（320）、标准音质（128）。多轨、全景声、超清、`super` 仅报告能力，不进入下载面板，待真实样本验证容器/声道/解码兼容性后再评估。
- 兼容旧版预编译 Rust 库：没有 `quality_capabilities` 时，Dart 仍可按同一口径解析原始 `quality_vip`。

### 2. 下载前手动选择音质（不再自动取最高档）

- 搜索/保存器单曲保存、播放中心「保存高品质音频」、收藏批量保存均改为**先查询权益与可选档位，再由用户手动选择并确认**。
- 打开对话框只读取 `/privilege/lite`，**不自动勾选、不自动取最高、不取流、不下载**；只有用户选中档位后「开始下载」按钮才可用。
- 每个档位如实展示状态：账号可获取、当前账号不可获取（可显示所需 VIP 等级）、仅可试听不能保存完整音频、本歌曲未提供、上游未返回可获取状态无法确认、暂不开放下载等；不可选档位显示锁定。
- 服务层 `VipAudioSaveService.saveSong` 强制要求传入用户所选音质；缺失、未知或未验证档位直接拒绝，不退回自动取最高。
- 新增 `KugouApiClient.getSongUrlForSelectedQuality`：只发一次对应档位请求（`downgrade: false`），且服务端判定的实际档位必须与所选档位完全一致、非试听、非空；上游静默降级或档位不一致时明确失败，**不自动降级、不静默替换**，由用户重新选择。
- 批量保存先统一选择一个档位，再逐首严格按所选档位解析与保存；某首没有该档或账号不可获取时该首记失败，不会擅自换成其他档位。
- 下载与失败提示均说明当前所选档位；解析/下载阶段可取消，失败后可重新选择音质。

### 3. 测试与回归

- 新增 Rust 无网络回归 `tests/quality_kernel.rs`（13 项）与内核单测，覆盖下标判定、安全回退、特殊档位显式请求、全空/非法链接、无证据返回 `unknown`、有损容器约束、位深/采样率推断、v5 不信任回显、权益能力中 `exists/obtainable/free_listen/未返回` 区分、`relate_goods` 仅作目录线索、JSON 字符串形式 `quality_vip`、未知档位透传等。
- 新增 Flutter 测试 `test/services/kugou_download_quality_test.dart`、`test/services/vip_audio_save_service_test.dart` 中手动选择音质用例，并更新 `test/saver/saver_batch_save_test.dart`；`Stability Checks` 工作流已纳入新增音质回归。
- 提交 `de96c91` 的 `Stability Checks`（运行 `50525690331`）四个 job 全部成功：PowerShell、Flutter analyze 与回归、Rust `cargo test --locked`、Android JVM。

## 📦 安装包信息

| 项目 | 值 |
| --- | --- |
| 应用名称 | 音频保存器（MD3Music） |
| 版本 | **6.6.6** |
| Android versionCode | 2066（arm64 分包） |
| 支持 ABI | arm64-v8a |
| 包名 | `com.md3music.md3music` |
| 编译 SDK / 目标 SDK | 36 / 35 |
| 签名 | 正式发布密钥，APK Signature Scheme v2 |
| 签名证书 SHA-256 | `03:3C:57:9F:09:22:DC:C9:96:3F:76:DF:6F:1B:F1:86:DB:B7:33:23:5F:FA:D7:B6:2B:1A:00:8E:AF:F3:DD:99` |
| APK SHA-256 | 见页面末尾「本次构建校验」自动生成值及 `SHA256SUMS.txt` |

### 下载资产

- `MD3Music-6.6.6-arm64-v8a-release.apk`：正式签名发行包，由本工作流从仓库内 Rust 源码重新交叉编译 arm64 `libkugou_server.so` 后打包，可直接覆盖安装到使用同一发布签名的旧版本。
- `SHA256SUMS.txt`：本次构建 APK 的 SHA-256 校验文件。Linux/macOS 可执行 `sha256sum -c SHA256SUMS.txt`；Windows PowerShell 可执行 `Get-FileHash .\MD3Music-6.6.6-arm64-v8a-release.apk -Algorithm SHA256` 对照。
- `audio-quality-assessment.md`：更高音质（Hi-Fi/Hi-Res、蝰蛇母带、全无损 WAV）的可行性评估报告。

> 请只从本仓库 Releases 下载 APK；若签名或 SHA-256 不一致请勿安装。

## ✅ 验证

- **自动化回归**：上述 `Stability Checks` 通过；Rust 服务库、评论、冒烟、用户 ID 溢出/解析等既有测试同时通过（冒烟中 7 项既有忽略用例除外）。
- **正式构建**：由 `Android Release APK` 工作流重新编译 arm64 Rust 动态库、执行 Flutter analyze、构建并校验签名（`apksigner` 验证 v2 签名及发布证书 SHA-256）。构建提交、运行编号、APK 大小与 SHA-256 由工作流自动写入本页末尾「本次构建校验」。
- **发行页自动化**：本版起 `Android Release APK` 工作流在签名校验通过后自动创建/更新 GitHub Release（非草稿、非预发布、设为 Latest），并上传 APK、校验文件与评估报告；正式发行前必须存在 `docs/release-notes-v<版本>.md`，缺失时在构建前直接失败。

## 📌 已知说明

- 本版没有用个人账号做真机听感 A/B 测试；某首歌/某账号最终能否获取某一档，仍以有效凭证下 `/privilege/lite` 的 `exists/obtainable` 与真实返回 URL 的文件头为准。不能仅凭静态代码或本次改动推断账号权益等级。
- 高码率或高规格容器元数据只能作为推断证据，不等于上游承诺的档位；证据不足时内核返回 `unknown`，下载严格校验会拒绝把它当成所选档位保存。
- 本次不开放多轨、全景声、超清、`super` 下载；也不包含 FLAC→WAV 转码或任何 DRM/加密绕过。WAV 只是无损 PCM 容器，不等同于更高音质源。
- 本版为 Android arm64-v8a 正式包；Windows 构建不在本次发行范围。
- 本项目仅供学习与个人合法使用，请遵守 [DISCLAIMER.md](https://github.com/JunRutey/md3Music/blob/rust-local-force/DISCLAIMER.md)。
