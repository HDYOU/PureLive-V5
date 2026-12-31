#!/usr/bin/env bash
# 构建 Android 用的 libconcord.so（concord 内核 c-shared 版，含 concord-ffi 会话 ABI）。
#
# 需要：Rust 工具链 + Android targets + Android NDK（版本取自 toolchain.env 的 ANDROID_NDK_VERSION）
#       + cargo-ndk（cargo install cargo-ndk）。
#
# concord 目前**没有**官方预编译的 Android 产物（release 只发桌面可执行文件），
# 所以这一层必须在开发机/CI 上自己编译；产物放进 jniLibs，与 sing-box 的
# libpurelive_singbox.so 并存，运行时由 EmbeddedProxyCore 的选择择一生效。
set -euo pipefail
cd "$(dirname "$0")"

aconc=${CONCORD_SRC:-}
if [[ -z "$aconc" ]]; then
  echo "请先设置 CONCORD_SRC=/path/to/concord 源码目录（git clone https://github.com/concord-net/concord）" >&2
  exit 1
fi

ndk=${ANDROID_NDK_HOME:-}
if [[ -z "$ndk" ]]; then
  ndk_ver=$(sed -n 's/^ANDROID_NDK_VERSION=//p' ../../toolchain.env)
  ndk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}/ndk/${ndk_ver:?Missing ANDROID_NDK_VERSION in toolchain.env}"
fi
export ANDROID_NDK_HOME="$ndk"

if ! command -v cargo-ndk >/dev/null; then
  echo "缺少 cargo-ndk：cargo install cargo-ndk" >&2
  exit 1
fi

out_rel=../../apps/pure_live/android/app/src/main/jniLibs

build_one() {
  local abi="$1" target="$2"
  ( cd "$aconc" && cargo ndk -t "$abi" --platform 26 build --release -p concord-android )
  mkdir -p "$out_rel/$abi"
  cp "$aconc/target/$target/release/libconcord.so" "$out_rel/$abi/libconcord.so"
  echo "已产出 $out_rel/$abi/libconcord.so"
}

build_one arm64-v8a aarch64-linux-android
build_one armeabi-v7a armv7-linux-androideabi
build_one x86_64 x86_64-linux-android

echo "完成：libconcord.so 已放进三套 ABI 的 jniLibs。"
