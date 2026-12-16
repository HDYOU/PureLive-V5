// Native Assets build hook for `live_image_codec`.
//
// The Rust crate at `rust/` is compiled here, so nothing has to remember to
// run `tools/build_native.sh` before a test, a debug run or a release build:
// the build system asks for the code asset and Cargo produces it.
//
// Two sources, in order:
//
// 1. `native/<os>-<arch>/` — what `tools/build_native.sh` produced last time
//    (git-ignored: it is a build cache, not a source file). Used as-is, so the
//    second build of the day does not link again.
// 2. `cargo build --release` in `rust/`. Used when the prebuilt file is
//    missing (the normal case while developing) or when `cargo` is available
//    and the source is newer than the binary.
//
// Cross-compiling passes `--target` to Cargo, with the linker wired up in
// `toolchain.dart` (Android NDK clang, iOS SDK). That used to be missing: an
// Android build could not link, the hook fell back to "no library at all", and
// the packaged APK shipped without `liblive_image_codec.so` — the app then
// decoded through Skia and nobody noticed until a benchmark ran.
//
// When no library can be produced the hook says so loudly and registers
// nothing: the Dart side falls back to Flutter's own decoder, and
// `tools/release/verify_native_libs.py` fails the packaging step so a build
// without the Rust decoder cannot be shipped by accident.

import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

import 'toolchain.dart';

const String _crateName = 'live_image_codec';

void main(List<String> arguments) async {
  await build(arguments, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final code = input.config.code;
    final cratePath = Directory.fromUri(input.packageRoot.resolve('rust/')).path
        .replaceFirst(RegExp(r'/+$'), '');

    final toolchain = resolveToolchain(
      os: code.targetOS.name,
      architecture: _architecture(code.targetArchitecture),
      iosSimulator: code.targetOS == OS.iOS
          ? code.iOS.targetSdk == IOSSdk.iPhoneSimulator
          : false,
      androidApi: code.targetOS == OS.android ? code.android.targetNdkApi : 26,
    );
    final libraryName = code.targetOS.libraryFileName(
      _crateName,
      DynamicLoadingBundled(),
    );
    final prebuilt = File.fromUri(
      input.packageRoot.resolve(
        'native/${code.targetOS.name}-${code.targetArchitecture.name}/'
        '$libraryName',
      ),
    );

    final built = await _cargoBuild(
      cratePath: cratePath,
      triple: toolchain.triple,
      output: output,
      libraryName: libraryName,
      environment: toolchain.environment,
    );
    final library = built ?? (prebuilt.existsSync() ? prebuilt : null);
    if (library == null) {
      stderr.writeln(
        'live_image_codec: NO LIBRARY for ${code.targetOS.name}-'
        '${code.targetArchitecture.name} (${toolchain.triple}).\n'
        '  toolchain: ${toolchain.problem ?? 'resolved'}\n'
        '  prebuilt: ${prebuilt.path} '
        '(${prebuilt.existsSync() ? 'present' : 'absent'})\n'
        '  The app still builds, but it decodes through Skia: no Rust '
        'decoder, no animated WebP, no AVIF/JXL.\n'
        '  Fix: install Rust and the target (`rustup target add '
        '${toolchain.triple}`), or put a prebuilt library in '
        '${prebuilt.parent.path}/.',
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

/// Rust's spelling of a Flutter architecture.
String _architecture(Architecture architecture) => switch (architecture) {
  Architecture.arm64 => 'aarch64',
  Architecture.x64 => 'x86_64',
  Architecture.arm => 'arm',
  Architecture.ia32 => 'i686',
  Architecture.riscv64 => 'riscv64gc',
  _ => '${architecture.name}',
};

/// Compiles the crate, or returns `null` when Cargo is missing or refuses the
/// requested target.
Future<File?> _cargoBuild({
  required String cratePath,
  required String triple,
  required BuildOutputBuilder output,
  required String libraryName,
  required Map<String, String> environment,
}) async {
  if (!File('$cratePath/Cargo.toml').existsSync()) return null;

  // Re-run the hook when the crate's own files change.
  final manifest = File('$cratePath/Cargo.toml');
  output.dependencies.add(manifest.uri);
  final lock = File('$cratePath/Cargo.lock');
  if (lock.existsSync()) output.dependencies.add(lock.uri);
  await for (final entity in Directory(
    '$cratePath/src',
  ).list(recursive: true, followLinks: false)) {
    if (entity is File) output.dependencies.add(entity.uri);
  }

  final host = hostTriple();
  final cross = host != null && triple != host;
  final arguments = <String>[
    'build',
    '--release',
    '--manifest-path',
    manifest.path,
    if (cross) ...<String>['--target', triple],
  ];
  ProcessResult? result;
  for (final cargo in cargoCandidates()) {
    try {
      result = await Process.run(
        cargo,
        arguments,
        environment: <String, String>{
          ...Platform.environment,
          ...environment,
          // A cross build must not inherit a target from the parent build.
          if (cross) 'CARGO_BUILD_TARGET': triple,
        },
      );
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
    final log = '${result.stdout}\n${result.stderr}';
    final logFile = File(
      '${Directory.systemTemp.path}/live_image_codec_cargo.log',
    );
    await logFile.writeAsString(log);
    stderr.writeln(
      'live_image_codec: cargo failed for $triple: ${_firstError(log)}\n'
      '  full log: ${logFile.path}',
    );
    return null;
  }
  final library = File(
    cross
        ? '$cratePath/target/$triple/release/$libraryName'
        : '$cratePath/target/release/$libraryName',
  );
  return library.existsSync() ? library : null;
}

/// The one line of a Cargo log worth printing.
String _firstError(String log) {
  for (final line in log.split('\n')) {
    if (line.startsWith('error')) return line.trim();
  }
  return 'see the log';
}
