# MD3 音频保存器 v6.6.12

> Android（arm64-v8a） · Windows x64 · 音频保存器分支（`rust-local-force`）

这一版把酷狗协议内核升级到上游 `kugou-api-core` **v0.4.0**，补齐 Standard 会员状态与音质体验的适配，同时包含播放页与收藏页的近期更新。

## 新增与改进

### 1. 协议内核升级到 v0.4.0

- 仓库内 Android arm64-v8a 预编译 `libkugou_server.so` 同步为上游 v0.4.0 产物；Windows 构建继续由 CI 自动拉取同版本 DLL 并校验 SHA-256。
- 预编译内核校验新增 `/user/info`、`membership_summary`、`viper_hifi` 标记检查，避免误拉旧版内核。
- Standard（标准版）`/user/vip/detail` 随上游改走官方 V3 → V2 会员查询，并注入规范化 `membership_summary`；其它链路保持不变。

### 2. 会员等级与账号状态更准确

- 会员等级只读取 `membership_summary.level`（会员且正整数），不再把 `vip_type=6` 误当等级；文案按 `member_type` 区分 `SVIP N` / `VIP N`，无等级时显示「暂无数据」。
- 标准版账号面板改为基于 `membership_summary` 显示单条主站会员状态（超级会员 / 音乐会员 / 会员状态）及官方到期时间，不再出现「SVIP 3」与两个概念业务线「未开通」同时显示。
- 修复反向误报：标准版非会员即使存在概念版业务线记录，也不会再被当作已开通主站会员。
- 会员接口校验业务成功码与摘要完整性；上游查询失败但保留 `data` 时显示「会员信息暂未同步」，不再伪装成确认未开通。
- 概念版（Lite）继续展示「畅听会员 / 概念会员」两条业务线及各自到期时间。

### 3. 音质标识、下载提示与诊断

- 对齐上游 v0.4.0 的 11 档音质元数据：`320` 展示为「高品音质」，`super` 展示为「Hi-Res(super)」，新增「蝰蛇HiFi」（`type_id=53`）与「蝰蛇全景声3.0」（`type_id=99`）用于能力诊断；`viper_clear2` 归一到蝰蛇超清家族。
- 下载仍只开放已验证的五档：蝰蛇母带、Hi-Res、无损音质、高品音质、标准音质；新增两档与 `super`、多轨、全景声、超清继续只报告能力，不开放下载。
- **原生音效边界提示**：蝰蛇母带、全景声、全景声3.0、蝰蛇HiFi、蝰蛇超清在官方客户端依赖原生 DSP/超分/多流处理。下载对话框、批量下载选择器及设置页「蝰蛇母带音源」现明确提示「需官方客户端原生音效引擎支持（本应用按原始码流解码）」。
- 歌曲更多菜单的音质徽章改用规范化的 `quality_capabilities`，按上游优先级识别新档位并正确取对应文件大小；支持 `viper_clear2` 别名及字符串形式的 `quality_vip`。
- 播放取流新增 `quality_info` 判定明细解析，保留请求原值、`type_id`、置信度、位深/采样率/码率等证据；无法从证据确认的链接不再显示英文 `unknown`，而是「未知音质」。
- 降级链与排序支持新档位及全部别名；`viper_hifi` / `viper_atmos3` 不再先走固定九档的旧取流入口；修复「前档由证据推断出更高音质、却被后续较低档覆盖」的问题。

### 4. 播放页与收藏页

- 播放页采用更接近 Salt Player 的布局：模糊封面背景、左上标题/歌手、大封面、封面下两行左对齐迷你歌词、细进度线与扁平播放控制图标。
- 点击迷你歌词在页内展开全屏同步歌词，返回时先收起歌词再退出；复用同一歌词控制器，保留逐字/翻译/拖动定位与重试。
- 修复迷你歌词区域因 `IntrinsicHeight` 与 `LayoutBuilder` 组合引起的布局问题，间距改为按实测视口分配。
- 收藏页固定为扁平的云端顺序列表，保留即时搜索、批量全选与保存；移除歌手分组、分组查询接口与切换控件，避免收藏列表被重排。

### 5. 构建与工程

- 清理未使用的 apple-music 兼容包构建配置，简化 Android 调试构建、发布脚本与 Windows 构建流程。
- 更新 README 与 v0.4.0 内核适配说明，记录会员口径、音质字段、DSP 边界及回滚注意事项。

## 测试与验证

- 新增与扩展回归：Standard 会员摘要解析/反向样例/账号面板控件、会员等级文案、完整 11 档音质元数据与别名、DSP/gate 字段、`reason` 分支、旧内核原始 `quality_vip` 回退、歌曲菜单新档位徽章、`quality_info` 解析、降级链/排序/无损判定、播放页迷你/全屏歌词与重试、扁平收藏列表。
- 按仓库约定，构建、静态分析与测试全部在 GitHub Actions 远端 runner 执行，不在本机运行 Flutter/Dart/Gradle 构建。
- 远端验证（提交 [`5a88790`](https://github.com/JunRutey/md3Music/commit/5a88790a144ea4304d6cd7576406d0afe8d48591)）：
  - [Stability Checks `51897329676`](https://github.com/JunRutey/md3Music/actions/runs/51897329676)：Flutter core regressions、Android JVM regressions、PowerShell scripts on Linux 全部 success；
  - [Debug Build & Test `51897333748`](https://github.com/JunRutey/md3Music/actions/runs/51897333748)：Android Debug APK 构建 success；
  - [Build Windows (MSI) `51897338385`](https://github.com/JunRutey/md3Music/actions/runs/51897338385)：Windows x64 MSI 构建 success。
- 正式发布：[Android Release 运行 `51898973082`](https://github.com/JunRutey/md3Music/actions/runs/51898973082)（提交 [`3208bff`](https://github.com/JunRutey/md3Music/commit/3208bffa8a780dd9206beed8a0ae1edc224b4b62)）的 Android 签名构建、Windows MSI 构建与发布三项任务全部 success，已发布 [GitHub Release v6.6.12](https://github.com/JunRutey/md3Music/releases/tag/v6.6.12)；SHA-256 校验值随 Release 正文附上。

## 已知边界

- 上游 v0.4.0 的 `quality_rights` 账号侧权益诊断与 `viper_hifi` / `viper_atmos3` 实网返回仍属静态逆向结论，需要有效 SVIP 凭证实网确认；本版暂未在界面展示 `quality_rights`。
- 本应用不包含官方原生 VNS/DRL/SRNet/Panoramic 等 DSP 效果链；蝰蛇母带及更高特殊档位仅按原始码流解码或诊断，不绕过任何会员权益校验。
- 标准版的会员状态与到期以 `membership_summary` 及官方顶层到期字段为准；不同账号返回字段若与上游契约样例不同，需以实网脱敏样本继续校准。
- 应用内音质切换入口仍为原有已验证档位；新增两档只进入能力诊断与徽章识别，不提供下载或直接播放开关。

## 下载资产

- `MD3Music-6.6.12-arm64-v8a-release.apk`：Android 正式签名发行包（arm64-v8a）。
- `md3music-windows-6.6.12.msi`：Windows 10/11 x64 安装包。

以上两个资产由发布工作流同时构建成功后才会发布；任一平台失败不会生成 Release。
