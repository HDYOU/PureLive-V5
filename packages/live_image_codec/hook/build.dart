// Native Assets build hook for `live_image_codec`.
//
// The Rust crate at `rust/` is compiled here, so nothing has to remember to
// run `tools/build_native.sh` before a test, a debug run or a release build:
// the build system asks for the code asset and Cargo produces it.
//
// Two sources, in order:
//
// 1. `native/<os>-<arch>/` — a checked-in or CI-produced library. Used as-is,
//    so a machine without a Rust toolchain can still build the app.
// 2. `cargo build --release` in `rust/`. Used when the prebuilt file is
//    missing (the normal case while developing) or when `cargo` is available
//    and the source is newer than the binary.
//
// Cross-compiling is passed through to Cargo as `--target`, which needs the
// matching linker configured in `rust/.cargo/config.toml` (Android NDK, iOS
// SDK). When Cargo cannot build for the requested target and a prebuilt
// library exists, the prebuilt one is used instead of failing the build.

import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

const String _crateName = 'live_image_codec';

void main(List<String> arguments) async {
  await build(arguments, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final code = input.config.code;
    final cratePath = Directory.fromUri(
      input.packageRoot.resolve('rust/'),
    ).path.replaceFirst(RegExp(r'/+$'), '');

    final triple = _triple(code.targetOS, code.targetArchitecture);
    final libraryName = code.targetOS.libraryFileName(
      _crateName,
      DynamicLoadingBundled(),
    );
    final prebuilt = File.fromUri(
      input.packageRoot.resolve(
        'native/${code.targetOS.name}-${code.targetArchitecture.name}/$libraryName',
      ),
    );

    final built = await _cargoBuild(
      cratePath: cratePath,
      triple: triple,
      output: output,
      libraryName: libraryName,
    );
    final library = built ?? (prebuilt.existsSync() ? prebuilt : null);
    if (library == null) {
      // No Rust toolchain and no prebuilt binary: register nothing and let the
      // Dart side fall back to Flutter's own decoder, instead of failing a
      // whole app build over an optional decoder.
      stderr.writeln(
        'live_image_codec: skipped (no `cargo` build for $triple and no '
        '${prebuilt.path}). Install Rust (https://rustup.rs) for the fast '
        'decoder.',
      );
      return;
    }

    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: _crateName,
        linkMode: DynamicLoadingBundled(),
        file: library.uri,
      ),
    );
  });
}

/// Compiles the crate, or returns `null` when Cargo is missing or refuses the
/// requested target.
Future<File?> _cargoBuild({
  required String cratePath,
  required String? triple,
  required BuildOutputBuilder output,
  required String libraryName,
}) async {
  if (!File('${cratePath}/Cargo.toml').existsSync()) return null;

  // Re-run the hook when the crate's own files change.
  final manifest = File('${cratePath}/Cargo.toml');
  output.dependencies.add(manifest.uri);
  final lock = File('${cratePath}/Cargo.lock');
  if (lock.existsSync()) output.dependencies.add(lock.uri);
  await for (final entity in Directory('${cratePath}/src').list(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is File) output.dependencies.add(entity.uri);
  }

  final host = await _hostTriple();
  final arguments = [
    'build',
    '--release',
    '--manifest-path',
    manifest.path,
    if (triple != null && triple != host) ...['--target', triple],
  ];
  ProcessResult? result;
  for (final cargo in _cargoCandidates()) {
    try {
      result = await Process.run(cargo, arguments);
      break;
    } on ProcessException {
      continue;
    }
  }
  if (result == null) {
    stderr.writeln('live_image_codec: no `cargo` on PATH or in ~/.cargo/bin');
    return null;
  }
  if (result.exitCode != 0) {
    // Cross toolchains are the common cause; the caller falls back to a
    // prebuilt library rather than failing the whole build here.
    await File('${Directory.systemTemp.path}/live_image_codec_cargo.log')
        .writeAsString('${result.stdout}\n${result.stderr}');
    return null;
  }
  final profile = triple != null && triple != host
      ? '${cratePath}/target/$triple/release/$libraryName'
      : '${cratePath}/target/release/$libraryName';
  final library = File(profile);
  return library.existsSync() ? library : null;
}

/// `cargo` from `PATH`, then the rustup default: Flutter's test runner does
/// not always inherit a shell's `PATH`, and `~/.cargo/bin` is where rustup
/// puts it.
List<String> _cargoCandidates() {
  final home = Platform.environment['HOME'];
  return [
    'cargo',
    if (home != null) '$home/.cargo/bin/cargo',
  ];
}

/// The machine's own triple, so a native build skips `--target` (and therefore
/// needs no cross configuration).
Future<String?> _hostTriple() async {
  try {
    final result = await Process.run('rustc', ['-vV']);
    if (result.exitCode != 0) return null;
    for (final line in (result.stdout as String).split('\n')) {
      if (line.startsWith('host:')) return line.substring(5).trim();
    }
    return null;
  } on ProcessException {
    return null;
  }
}

/// Rust target triple for a code-asset target, or `null` to build for the host.
String? _triple(OS os, Architecture architecture) {
  final arch = switch (architecture) {
    Architecture.arm64 => 'aarch64',
    Architecture.x64 => 'x86_64',
    Architecture.arm => 'armv7',
    Architecture.ia32 => 'i686',
    Architecture.riscv64 => 'riscv64gc',
    _ => null,
  };
  if (arch == null) return null;
  return switch (os) {
    OS.linux => '$arch-unknown-linux-gnu',
    OS.macOS => '$arch-apple-darwin',
    OS.windows => _windowsTriple(architecture),
    OS.android => switch (architecture) {
      Architecture.arm => 'armv7-linux-androideabi',
      _ => '$arch-linux-android',
    },
    OS.iOS => '$arch-apple-ios',
    _ => null,
  };
}

String? _windowsTriple(Architecture architecture) => switch (architecture) {
  Architecture.x64 => 'x86_64-pc-windows-msvc',
  Architecture.arm64 => 'aarch64-pc-windows-msvc',
  Architecture.ia32 => 'i686-pc-windows-msvc',
  _ => null,
};
