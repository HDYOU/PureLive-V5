#!/usr/bin/env bash
# Builds libpurelive_concord.so for Android and drops it into the app's jniLibs.
#
# ABI list: the first argument, or $PURELIVE_CONCORD_ABIS, or all three. The Gradle task
# `buildPureliveConcordLibrary` passes the ABI of the variant it is building, so one CI job does not
# cross-compile the other two.
#
# Requires: rustup/cargo on PATH (installed here if missing) and the NDK named by toolchain.env.
set -euo pipefail

export PATH="$HOME/.cargo/bin:$PATH"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CRATE_DIR="$ROOT/native/purelive_concord"

if [[ -n "${ANDROID_NDK_HOME:-}" ]]; then
  NDK="$ANDROID_NDK_HOME"
else
  ndk_ver="$(awk -F= '$1 == "ANDROID_NDK_VERSION" { sub(/\r$/, "", $2); print $2; exit }' "$ROOT/toolchain.env")"
  : "${ndk_ver:?Missing ANDROID_NDK_VERSION in toolchain.env}"
  NDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}/ndk/$ndk_ver"
fi
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
STRIP="$TOOLCHAIN/bin/llvm-strip"
NM="$TOOLCHAIN/bin/llvm-nm"
JNI_ROOT="${OUT_JNI_ROOT:-$ROOT/apps/pure_live/android/app/src/main/jniLibs}"

build_abi() {
  local abi="$1"
  local triple="$2"
  local cc="$3"
  local env_triple="$4"
  local extra_flags="${5:-}"

  if command -v rustup >/dev/null 2>&1; then
    rustup target add "$triple" >/dev/null
  fi

  echo "[purelive_concord] Building Android $abi ($triple)..."
  export "CARGO_TARGET_${env_triple}_LINKER=$cc"
  export "CARGO_TARGET_${env_triple}_RUSTFLAGS=$extra_flags -C link-arg=-Wl,--gc-sections -C link-arg=-Wl,-z,max-page-size=16384"

  cargo build --manifest-path "$CRATE_DIR/Cargo.toml" \
    --release --features purelive-ffi --target "$triple"

  local built="$CRATE_DIR/target/$triple/release/libpurelive_concord.so"
  local out_dir="$JNI_ROOT/$abi"
  local out_so="$out_dir/libpurelive_concord.so"
  mkdir -p "$out_dir"
  cp -f "$built" "$out_so"
  "$STRIP" --strip-unneeded "$out_so"
  ls -lh "$out_so"
  "$NM" -D --defined-only "$out_so" | grep -E ' pl_concord_' || {
    echo "[purelive_concord] $out_so exports no pl_concord_ symbol" >&2
    exit 1
  }
}

abis="${*:-${PURELIVE_CONCORD_ABIS:-arm64-v8a armeabi-v7a x86_64}}"
for abi in $abis; do
  case "$abi" in
    arm64-v8a) build_abi "arm64-v8a" "aarch64-linux-android" "$TOOLCHAIN/bin/aarch64-linux-android26-clang" "AARCH64_LINUX_ANDROID" "" ;;
    armeabi-v7a) build_abi "armeabi-v7a" "armv7-linux-androideabi" "$TOOLCHAIN/bin/armv7a-linux-androideabi26-clang" "ARMV7_LINUX_ANDROIDEABI" "-C target-feature=+neon" ;;
    x86_64) build_abi "x86_64" "x86_64-linux-android" "$TOOLCHAIN/bin/x86_64-linux-android26-clang" "X86_64_LINUX_ANDROID" "" ;;
    *) echo "[purelive_concord] unknown ABI: $abi" >&2; exit 1 ;;
  esac
done
echo "[purelive_concord] Android build complete: $JNI_ROOT"
