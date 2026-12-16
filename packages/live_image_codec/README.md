# live_image_codec

Decode-only image pipeline in Rust, for Flutter. Any format to RGBA8 or a
`ui.Image`, nothing encoded. Format list, per-format library and numbers are in
[BENCHMARK.md](BENCHMARK.md).

## Building the native library

The library is a Native Assets code asset: `hook/build.dart` compiles `rust/`
when Flutter asks for the asset, so a debug run, a test and a release build all
get a fresh library without a manual step.

The hook resolves the compiler per target (`hook/toolchain.dart`):

| Target | Compiler |
| --- | --- |
| host (Linux, macOS, Windows) | the host `cc` |
| Android | NDK clang for the ABI, at the app's `minSdk` API, with 16 KiB page segments |
| iOS device / simulator | Xcode clang via `xcrun`, `aarch64-apple-ios-sim` for the simulator |

It still needs the Rust target installed:

```bash
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
# or: bash tools/toolchain/rust.sh android
```

`native/<os>-<arch>/` (Flutter's names: `android-arm64`, `ios-arm64`,
`linux-x64`, `macOS-arm64`, `windows-x64`, …) is a git-ignored build cache: the
hook uses its file when Cargo cannot run, and the packaging scripts fall back to
it. Fill it with:

```bash
bash packages/live_image_codec/tools/build_native.sh            # this machine
bash packages/live_image_codec/tools/build_native.sh android    # arm64, arm, x64
bash packages/live_image_codec/tools/build_native.sh ios-device ios-sim-arm64
```

## Packaging

A package without the library still runs — it decodes through Skia — but it
loses animated WebP, AVIF and JPEG XL and falls back to slower covers. There is
no console in a shipped app, so the packaging scripts check the artifact:

```bash
python3 tools/release/verify_native_libs.py <bundle-dir|.tar.gz|.zip|.app|.ipa|.apk>
```

It is wired into `tools/release/package_linux.sh`, `package_windows.ps1` and the
Apple workflow, and it fails the package rather than shipping a decoder-less
build. The hook prints the same diagnosis during `flutter build` as
`live_image_codec: NO LIBRARY for <os>-<arch>`.
