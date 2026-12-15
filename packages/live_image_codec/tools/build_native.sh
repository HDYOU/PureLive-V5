#!/usr/bin/env bash
# Builds the Rust decoder and copies it where `RustImageDecoder` looks first.
#
#   bash packages/live_image_codec/tools/build_native.sh            # host, release
#   bash packages/live_image_codec/tools/build_native.sh aarch64-linux-android
#
# A cross build needs the target's NDK toolchain in PATH; the app's own build
# is expected to run this (or `cargo ndk`) before packaging.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
crate="$here/../rust"
target="${1:-}"

export PATH="${HOME}/.cargo/bin:${PATH}"
if ! command -v cargo >/dev/null; then
  echo "cargo not found: install Rust (https://rustup.rs)" >&2
  exit 1
fi

if [[ -n "$target" ]]; then
  cargo build --manifest-path "$crate/Cargo.toml" --release --target "$target"
  case "$target" in
    *android*) ext=so; os=android ;;
    *apple-ios*) ext=dylib; os=ios ;;
    *darwin*) ext=dylib; os=macos ;;
    *windows*) ext=dll; os=windows ;;
    *) ext=so; os=linux ;;
  esac
  case "$target" in
    aarch64*) arch=arm64 ;;
    *) arch=x64 ;;
  esac
  out="$crate/target/$target/release"
else
  cargo build --manifest-path "$crate/Cargo.toml" --release
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  case "$os" in
    darwin) os=macos; ext=dylib ;;
    mingw*|msys*|cygwin*) os=windows; ext=dll ;;
    *) os=linux; ext=so ;;
  esac
  arch="$(uname -m)"
  case "$arch" in
    arm64|aarch64) arch=arm64 ;;
    *) arch=x64 ;;
  esac
  out="$crate/target/release"
fi

name="liblive_image_codec.$ext"
[[ "$ext" == "dll" ]] && name="live_image_codec.dll"
mkdir -p "$here/../native/$os-$arch"
cp "$out/$name" "$here/../native/$os-$arch/$name"
echo "built $os-$arch -> native/$os-$arch/$name"
