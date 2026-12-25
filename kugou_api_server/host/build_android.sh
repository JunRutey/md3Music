#!/usr/bin/env bash
#
# 交叉编译 Android arm64-v8a 的 libkugou_server.so 并覆盖 jniLibs。
#
# 前置要求：
#   1. rustup 已安装 aarch64-linux-android target（未装时本脚本会自动安装）
#   2. Android NDK（ndkVersion 见 android/app/build.gradle.kts，本项目为 28.2.13676358）
#
# NDK 查找顺序：
#   $ANDROID_NDK_HOME
#   $ANDROID_NDK
#   ~/Android/Sdk/ndk/<version>（取存在的最高版本）
#
# 产物复制目标（默认，可用 --out 覆盖）：
#   <repo>/android/app/src/main/jniLibs/arm64-v8a/libkugou_server.so
#
# 用法：
#   ./build_android.sh              # 编译 arm64-v8a 并覆盖 jniLibs
#   ./build_android.sh --no-copy    # 只编译不复制
#   ./build_android.sh --out /path/to/jniLibs
#   ./build_android.sh --host       # 额外编译主机 release（验证编译/测试用）
#
set -euo pipefail

cd "$(dirname "$0")"

REPO_ROOT="$(cd ../.. && pwd)"
DEFAULT_JNI="$REPO_ROOT/android/app/src/main/jniLibs"
OUT_DIR="$DEFAULT_JNI"
DO_COPY=1
DO_HOST=0
BUILD_TYPE="release"

while [ "$#" -gt 0 ]; do
  arg="$1"
  case "$arg" in
    --no-copy) DO_COPY=0 ;;
    --host)    DO_HOST=1 ;;
    --out)
      if [ "$#" -lt 2 ]; then
        echo "错误：--out 需要跟一个路径参数（如 --out /path/to/jniLibs）" >&2
        exit 1
      fi
      OUT_DIR="$2"
      shift
      ;;
    --out=*)   OUT_DIR="${arg#--out=}" ;;
    --debug)   BUILD_TYPE="debug" ;;
    -h|--help)
      echo "用法：./build_android.sh [--no-copy] [--host] [--debug] [--out=<jniLibs目录>]"
      exit 0 ;;
    *)
      echo "未知参数：$arg" >&2
      echo "用法：./build_android.sh [--no-copy] [--host] [--debug] [--out=<jniLibs目录>]" >&2
      exit 1 ;;
  esac
  shift
done

# ---------- 1. 定位 NDK ----------
if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "$ANDROID_NDK_HOME" ]; then
  NDK="$ANDROID_NDK_HOME"
elif [ -n "${ANDROID_NDK:-}" ] && [ -d "$ANDROID_NDK" ]; then
  NDK="$ANDROID_NDK"
elif [ -d "$HOME/Android/Sdk/ndk" ]; then
  NDK="$(ls -1d "$HOME/Android/Sdk/ndk"/* 2>/dev/null | sort -V | tail -1)"
else
  echo "错误：找不到 Android NDK。请设置 ANDROID_NDK_HOME，或安装 NDK 到 ~/Android/Sdk/ndk/" >&2
  exit 1
fi
BIN="$NDK/toolchains/llvm/prebuilt"
if [ -d "$BIN/linux-x86_64" ]; then
  BIN="$BIN/linux-x86_64/bin"
elif [ -d "$BIN/darwin-x86_64" ]; then
  BIN="$BIN/darwin-x86_64/bin"
else
  echo "错误：NDK 缺少 LLVM 预编译工具链：$NDK" >&2
  exit 1
fi

echo "使用 NDK：$NDK"

# ---------- 2. 确认 rustup / arm64 target ----------
TARGET="aarch64-linux-android"
if command -v rustup >/dev/null 2>&1; then
  if ! rustup target list --installed | grep -qx "$TARGET"; then
    echo "安装 rustup target：$TARGET"
    rustup target add "$TARGET"
  fi
else
  echo "提示：未检测到 rustup，跳过 target 自动安装（请确认 $TARGET 已安装）"
fi

# ---------- 3. 构建 arm64-v8a ----------
CLANG="aarch64-linux-android21-clang"
RELEASE_FLAG=""
[ "$BUILD_TYPE" = "release" ] && RELEASE_FLAG="--release"
echo "==> 构建 $TARGET ($BUILD_TYPE，仅 arm64-v8a)"
env "CC_aarch64_linux_android=$BIN/$CLANG" \
    "AR_aarch64_linux_android=$BIN/llvm-ar" \
    "CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER=$BIN/$CLANG" \
    cargo build --target "$TARGET" $RELEASE_FLAG

if [ "$DO_HOST" = "1" ]; then
  echo "==> 构建主机 release（编译/测试验证）"
  cargo build --release
fi

# ---------- 4. 复制到 jniLibs ----------
if [ "$DO_COPY" = "1" ]; then
  DEST="$OUT_DIR/arm64-v8a/libkugou_server.so"
  SRC="target/$TARGET/$BUILD_TYPE/libkugou_server.so"
  echo "==> 复制到 $DEST"
  mkdir -p "$(dirname "$DEST")"
  cp "$SRC" "$DEST"
  echo "    arm64-v8a: $(stat -c%s "$SRC") bytes"
  echo "完成。jniLibs 已更新，可直接 flutter build apk --release --target-platform android-arm64"
else
  echo "完成（--no-copy）。产物位于 target/$TARGET/$BUILD_TYPE/libkugou_server.so"
fi
