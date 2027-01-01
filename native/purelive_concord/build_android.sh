#!/usr/bin/env bash
# Builds libpurelive_concord.so for Android and drops it into the app's jniLibs.
#
# ABI list: the first argument, or $PURELIVE_CONCORD_ABIS, or all three. `my-test-build` passes the
# ABI of the job it runs in, so one CI job does not cross-compile the other two.
#
# Requires: rustup/cargo on PATH (installed here if missing), the NDK named by toolchain.env, and a
# CMake on PATH - concord links aws-lc-sys, whose build script runs the NDK's CMake toolchain.
#
# The NDK environment mirrors FlClash's `:core` module (android/core/build.gradle.kts). Its names
# follow whichever tool reads them, and they disagree:
#   * cc-rs / cmake-rs look up `<NAME>_<target>` with dashes turned into underscores and everything
#     **lower-case** (`CC_aarch64_linux_android`, `CMAKE_TOOLCHAIN_FILE_aarch64_linux_android`);
#   * cargo looks up `CARGO_TARGET_<TRIPLE>_<KEY>` with everything **upper-case**.
# Getting this wrong is invisible: cc-rs silently falls back to a bare `aarch64-linux-android-clang`
# that the NDK never ships (it only has suffixed wrappers like `aarch64-linux-android26-clang`), and
# aws-lc-sys' build script then dies with ToolNotFound.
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
# apps/pure_live's minSdk (apps/pure_live/android/app/build.gradle.kts); the NDK names its clang
# wrappers after it.
API=26

export ANDROID_NDK_HOME="$NDK"
export ANDROID_NDK_ROOT="$NDK"

build_abi() {
  local abi="$1"
  local triple="$2"
  local clang_prefix="$3"
  local extra_flags="${4:-}"
  local lower="${triple//-/_}"
  local upper="${lower^^}"

  # The runner ships cargo, but its default toolchain can be older than this crate's
  # `rust-version`; `--profile minimal` keeps the download to a few MB.
  if command -v rustup >/dev/null 2>&1; then
    rustup toolchain install stable --profile minimal --no-self-update >/dev/null 2>&1 || true
    rustup default stable >/dev/null 2>&1 || true
    rustup target add "$triple" >/dev/null
  fi

  local clang="$TOOLCHAIN/bin/${clang_prefix}${API}-clang"
  if [[ ! -x "$clang" ]]; then
    echo "[purelive_concord] missing $clang - check ANDROID_NDK_VERSION in toolchain.env" >&2
    exit 1
  fi

  # aws-lc-sys assembles its own CMake arguments, which recent CMake rejects at link time, so it
  # honours a toolchain file instead (same workaround as FlClash's :core module).
  local toolchain_file="$CRATE_DIR/target/$abi.toolchain.cmake"
  mkdir -p "$CRATE_DIR/target"
  cat > "$toolchain_file" <<CMAKE
set(ANDROID_ABI "$abi")
set(ANDROID_PLATFORM "android-$API")
include("$NDK/build/cmake/android.toolchain.cmake")
CMAKE

  export "CC_$lower=$clang"
  export "CXX_$lower=$clang++"
  export "AR_$lower=$TOOLCHAIN/bin/llvm-ar"
  export "RANLIB_$lower=$TOOLCHAIN/bin/llvm-ranlib"
  export "CMAKE_TOOLCHAIN_FILE_$lower=$toolchain_file"
  # bindgen runs the host's libclang, which does not know the NDK sysroot; `-resource-dir`
  # points it at the NDK's own builtin headers (`stddef.h` et al) so aws-lc's `base.h` binds.
  local clang_res="$TOOLCHAIN/lib/clang/$(ls "$TOOLCHAIN/lib/clang" | sort -V | tail -1)"
  export "BINDGEN_EXTRA_CLANG_ARGS_$lower=--sysroot=$TOOLCHAIN/sysroot --target=${clang_prefix}${API} -resource-dir=$clang_res"
  # aws-lc (boring) is C++ and needs the C++ runtime. Linking it statically used to leave
  # `__gxx_personality_v0` undefined, so dlopen failed on device with
  # `cannot locate symbol "__gxx_personality_v0"`; pull libc++abi in explicitly.
  export BORING_BSSL_RUST_CPPLIB=c++_static
  export "CARGO_TARGET_${upper}_LINKER=$clang"
  export "CARGO_TARGET_${upper}_RUSTFLAGS=$extra_flags -C link-arg=-Wl,--gc-sections -C link-arg=-Wl,-z,max-page-size=16384 -C link-arg=-lc++_static -C link-arg=-lc++abi"

  echo "[purelive_concord] Building Android $abi ($triple) with $clang"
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
  # dlopen on device fails on any unresolved C++ runtime symbol, which is how the missing
  # libc++abi link shipped once already.
  if "$NM" -D --undefined-only "$out_so" | grep -qE ' (__gxx_personality_v0|_Unwind_Resume|__cxa_throw)$'; then
    echo "[purelive_concord] $out_so leaves C++ runtime symbols undefined:" >&2
    "$NM" -D --undefined-only "$out_so" | grep -E ' (__gxx_personality_v0|_Unwind_Resume|__cxa_throw)$' >&2
    exit 1
  fi
}


abis="${*:-${PURELIVE_CONCORD_ABIS:-arm64-v8a armeabi-v7a x86_64}}"
for abi in $abis; do
  case "$abi" in
    arm64-v8a) build_abi "arm64-v8a" "aarch64-linux-android" "aarch64-linux-android" "" ;;
    # Rust and NDK disagree on the v7 spelling: rustc wants armv7-, the clang wrappers armv7a-.
    armeabi-v7a) build_abi "armeabi-v7a" "armv7-linux-androideabi" "armv7a-linux-androideabi" "-C target-feature=+neon" ;;
    x86_64) build_abi "x86_64" "x86_64-linux-android" "x86_64-linux-android" "" ;;
    *) echo "[purelive_concord] unknown ABI: $abi" >&2; exit 1 ;;
  esac
done
echo "[purelive_concord] Android build complete: $JNI_ROOT"
