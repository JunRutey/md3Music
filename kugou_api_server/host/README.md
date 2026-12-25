# kugou_server host 桥接层（md3Music 专用）

这里只保留**与 md3Music 宿主耦合**的部分，酷狗协议内核已独立到同仓库同级的
[`kugou-api-core`](https://github.com/JunRutey/kugou-api-core) 仓库（本地路径 `../../../kugou-api-core`）。

- `src/lib.rs`：纯 C FFI（`start_server` / `stop_server` / `is_server_running` / `get_server_port`，转发到内核）、Android JNI 入口（`KugouApiService`、`SpectrumPlugin`）。
- `src/spectrum.rs`：音频 FFT 频谱（应用侧显示能力，不属于酷狗协议）。
- `build_android.sh` / `build_desktop.ps1`：产出应用使用的 `libkugou_server.so` / `kugou_server.dll`（静态链接内核 rlib，加载路径与 ABI 保持不变）。
- `Cargo.toml`：依赖上级目录的 `kugou-api-core`（rlib）与 `realfft`；JNI/Android logger 仅在 Android 目标引入。

## 构建前提

内核仓库需与本仓库并排放置：

```
Documents/
  md3Music/
  kugou-api-core/     ← 独立内核仓库
```

然后在本目录执行：

```bash
cargo build --release          # 桌面 DLL（Windows 用 build_desktop.ps1）
./build_android.sh             # Android arm64-v8a → android/app/src/main/jniLibs/arm64-v8a
```

协议/API 的修改请到 `kugou-api-core` 仓库进行，详见其 README。
