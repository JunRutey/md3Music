# MD3 音频保存器 v6.6.7

> Android · arm64-v8a · 音频保存器精简分支（`rust-local-force`）

这一版是下载音质选择面板的修复版：解决选择下载音质时，即使登录的是超级 VIP（如 SVIP2），五个档位仍可能全部显示锁定、提示“上游未返回可获取状态，无法确认”的问题。修复不绕过会员校验，也不改变“必须手动选择档位”的规则。

## ✨ 本版重点

### 1. 修复下载音质全部被误锁

- **问题现象**：打开「选择下载音质」后，蝰蛇母带、Hi-Res、无损音质、高音质、标准音质全部带锁，说明均为“上游未返回可获取状态，无法确认”，「开始下载」不可用。
- **根因**：v6.6.6 的音质面板只接受 `/privilege/lite` 响应中 `quality_vip[].obtainable=true` 的档位。但上游原始响应实际只返回 `relate_goods`，没有 `quality_vip`；其中 `privilege=10 / status=0 / pay_type=3` 表示歌曲的付费/会员门槛，并不表示当前已登录的 VIP 账号被拒绝。旧代码一直等待一个上游没有下发的字段，因此把所有档位都判成“无法确认”。
- **修复方式**：保留 `/privilege/lite` 的歌曲档位元数据，同时不再把缺失的 `obtainable` 当成最终结论。对“歌曲确实提供、但上游没有给出当前账号可获取状态”的已验证档位，使用当前已登录凭证调用与正式下载相同的地址解析接口逐档核验：
  - 只有解析到与所选档位严格一致、非试听、非空的完整音频地址，才把该档位标为“账号可获取”并允许点选；
  - 未通过核验的档位保持锁定，显示“当前账号未取得此档位的完整音频”，不再误报“上游未返回可获取状态”；
  - 每档核验有 15 秒超时，单档失败不影响其他档位继续核验。
- **权益边界不变**：
  - 上游明确标记为不可获取、仅可试听、歌曲未提供的档位，不会因为核验而被提升为可选；
  - 核验只解析音频地址，不请求音频字节、不下载文件；不自动勾选任何档位，不自动选择最高档，不自动降级；
  - 点击「开始下载」后仍按所选档位重新解析并严格校验，随后才下载并保存；若正式取址失败，可重新选择其他音质。
- **界面文案同步**：下载面板的加载提示与说明文字更新为“用当前账号核验实际可下载的音质；核验只解析地址、不下载音频，确认后才会保存文件”。

### 2. 涉及文件

- `lib/core/services/vip_audio_save_service.dart`：核验流程与错误提示；
- `lib/services/kugou_api/kugou_download_quality.dart`：区分待核验档位与上游明确拒绝的档位，写回核验结果；
- `lib/modules/player/vip_audio_save_dialog.dart`、`lib/saver/saver_save_dialog.dart`：同步说明文案；
- `test/services/kugou_download_quality_test.dart`：新增 4 个回归用例，覆盖真实 `relate_goods` 响应形状、部分档位核验成功、全部核验失败、以及核验结果不能提升上游明确拒绝/仅试听/未提供的档位。

### 3. 测试与回归

- 推送修复提交 `30cc37e109410794a969f9dfb2e9fb223f5126b4` 后，GitHub Actions `Stability Checks` 运行编号 `50562590255` 四个 job 全部成功：
  - PowerShell scripts on Linux；
  - Flutter core regressions（含本次新增的下载音质核验回归）；
  - Rust local server regressions；
  - Android JVM regressions。
- 所有验证与发行构建均在 GitHub Actions 托管 runner 上执行，不在用户本机运行构建。

## 📦 安装包信息

| 项目 | 值 |
| --- | --- |
| 应用名称 | 音频保存器（MD3Music） |
| 版本 | **6.6.7** |
| Android versionCode | 2067（arm64 分包） |
| 支持 ABI | arm64-v8a |
| 包名 | `com.md3music.md3music` |
| 编译 SDK / 目标 SDK | 36 / 35 |
| 签名 | 正式发布密钥，APK Signature Scheme v2 |
| 签名证书 SHA-256 | `03:3C:57:9F:09:22:DC:C9:96:3F:76:DF:6F:1B:F1:86:DB:B7:33:23:5F:FA:D7:B6:2B:1A:00:8E:AF:F3:DD:99` |
| APK SHA-256 | 见页面末尾「本次构建校验」自动生成值及 `SHA256SUMS.txt` |

### 下载资产

- `MD3Music-6.6.7-arm64-v8a-release.apk`：正式签名发行包。由 `Android Release APK` 工作流在 GitHub 托管 runner 上从本仓库源码重新交叉编译 arm64-v8a `libkugou_server.so`、执行 Flutter 构建与签名校验后产出，可直接覆盖安装到使用同一发布签名的旧版本。
- `SHA256SUMS.txt`：本次构建 APK 的 SHA-256 校验文件。Linux/macOS 可执行 `sha256sum -c SHA256SUMS.txt`；Windows PowerShell 可执行 `Get-FileHash .\MD3Music-6.6.7-arm64-v8a-release.apk -Algorithm SHA256` 对照。
- `audio-quality-assessment.md`：更高音质（Hi-Fi/Hi-Res、蝰蛇母带、全无损 WAV）的可行性评估报告。

> 请只从本仓库 Releases 下载 APK；若签名或 SHA-256 不一致请勿安装。

## ✅ 验证

- **自动化回归**：修复提交的 `Stability Checks` 全部通过，Flutter 测试、静态分析、Rust 测试与 Android JVM 回归均成功。
- **正式构建**：由 `Android Release APK` 工作流派生；工作流重新编译 arm64 Rust 库、运行 Flutter analyze 与回归测试、以 `apksigner` 验证 v2 签名及发布证书 SHA-256，并自动上传 APK 与校验文件、创建 Latest Release。构建提交、运行编号、APK 大小与 SHA-256 由工作流自动写入本页末尾。
- **未使用本机实测**：本版未在本机执行构建，也没有 SVIP2 账号的真机取址日志；实际可选取的档位以当前账号下上游返回的完整音频地址为准，可以确认的是旧版“因上游未返回 `obtainable` 而必然全部锁死”的代码缺陷已被移除。

## 📌 已知说明

- 超级 VIP 身份不代表每首歌都提供全部档位：版权、出版方是否提供母带/Hi-Res 音源以及账号凭证是否有效仍由上游判定。若某档不可取，面板会如实保持锁定，不会降级或伪造可下载状态。
- 若所有档位都未通过核验，面板会提示未能取得与档位一致、非试听的完整音频，并保留「重试查询」；可检查 VIP 凭证是否过期或稍后重试。
- 本版仅提供 Android arm64-v8a 正式包；Windows 构建不在本次发行范围。
- 本项目仅供学习与个人合法使用，请遵守 [DISCLAIMER.md](https://github.com/JunRutey/md3Music/blob/rust-local-force/DISCLAIMER.md)。
