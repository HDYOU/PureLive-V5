#!/usr/bin/env bash
# Builds the Rust decoder and copies it to `native/<os>-<arch>/`, where the
# Native Assets hook and `RustImageDecoder` look first.
#
#   bash packages/live_image_codec/tools/build_native.sh              # host
#   bash packages/live_image_codec/tools/build_native.sh android      # arm64, arm, x64
#   bash packages/live_image_codec/tools/build_native.sh android-arm64
#   bash packages/live_image_codec/tools/build_native.sh ios-device ios-sim-arm64
#
# Android and iOS cross builds find their compiler themselves (the NDK under
# $ANDROID_HOME/ndk, `xcrun --sdk iphoneos`); see `hook/toolchain.dart`. The
# Rust target still has to be installed: `rustup target add aarch64-linux-android`.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PATH="${HOME}/.cargo/bin:${PATH}"

if ! command -v cargo >/dev/null; then
  echo "cargo not found: install Rust (https://rustup.rs)" >&2
  exit 1
fi

exec dart run "$here/build_native.dart" "$@"
