// Builds the Rust decoder and drops it where the hook and
// `RustImageDecoder` look for it: `native/<os>-<arch>/`.
//
//   dart run packages/live_image_codec/tools/build_native.dart            # host
//   dart run packages/live_image_codec/tools/build_native.dart android    # all ABIs
//   dart run packages/live_image_codec/tools/build_native.dart android-arm64
//   dart run packages/live_image_codec/tools/build_native.dart ios device sim
//
// Same toolchain resolution as `hook/build.dart` (see `hook/toolchain.dart`),
// so a library produced here and one produced by a Flutter build are compiled
// with the same compiler and the same link arguments.
//
// `bash tools/build_native.sh` wraps this.

import 'dart:io';

import '../hook/toolchain.dart';

/// One thing this script can build.
final class _Preset {
  const _Preset({
    required this.name,
    required this.os,
    required this.architecture,
    this.iosSimulator = false,
  });

  final String name;
  final String os;
  final String architecture;
  final bool iosSimulator;
}

const List<_Preset> _presets = <_Preset>[
  _Preset(name: 'android-arm64', os: 'android', architecture: 'aarch64'),
  _Preset(name: 'android-arm', os: 'android', architecture: 'arm'),
  _Preset(name: 'android-x64', os: 'android', architecture: 'x86_64'),
  _Preset(name: 'ios-device', os: 'ios', architecture: 'aarch64'),
  _Preset(
    name: 'ios-sim-arm64',
    os: 'ios',
    architecture: 'aarch64',
    iosSimulator: true,
  ),
  _Preset(
    name: 'ios-sim-x64',
    os: 'ios',
    architecture: 'x86_64',
    iosSimulator: true,
  ),
  _Preset(name: 'macos-arm64', os: 'macos', architecture: 'aarch64'),
  _Preset(name: 'macos-x64', os: 'macos', architecture: 'x86_64'),
  _Preset(name: 'windows-x64', os: 'windows', architecture: 'x86_64'),
  _Preset(name: 'linux-arm64', os: 'linux', architecture: 'aarch64'),
  _Preset(name: 'linux-x64', os: 'linux', architecture: 'x86_64'),
];

Future<void> main(List<String> arguments) async {
  // `<pkg>/tools/build_native.dart` → `<pkg>`: the script's own directory, then
  // its parent.
  final packageRoot = File.fromUri(Platform.script).parent.parent.path;
  final crate = '$packageRoot/rust';
  if (!File('$crate/Cargo.toml').existsSync()) {
    stderr.writeln('no crate at $crate');
    exit(1);
  }

  final host = _hostPreset();
  final requested = arguments.isEmpty ? <String>['host'] : arguments;
  final presets = <_Preset>[];
  for (final name in requested) {
    if (name == 'host') {
      if (host == null) {
        stderr.writeln('cannot tell what this machine is');
        exit(1);
      }
      presets.add(host);
      continue;
    }
    final matches = _presets.where(
      (preset) =>
          preset.name == name ||
          // `android` builds every ABI, `ios` both device and simulator.
          name == preset.os ||
          (name == 'android' && preset.os == 'android'),
    );
    if (matches.isEmpty) {
      stderr.writeln('unknown target "$name"; try: host, '
          '${_presets.map((preset) => preset.name).join(', ')}');
      exit(1);
    }
    presets.addAll(matches);
  }

  final hostTripleValue = hostTriple();
  var failed = false;
  for (final preset in presets) {
    final toolchain = resolveToolchain(
      os: preset.os,
      architecture: preset.architecture,
      iosSimulator: preset.iosSimulator,
    );
    if (!toolchain.isUsable) {
      stderr.writeln('${preset.name}: ${toolchain.problem}');
      failed = true;
      continue;
    }
    final cross = hostTripleValue != null && toolchain.triple != hostTripleValue;
    stdout.writeln('${preset.name}: cargo ${toolchain.triple}');
    final result = await _cargo(
      crate: crate,
      triple: toolchain.triple,
      cross: cross,
      environment: toolchain.environment,
    );
    if (result != 0) {
      stderr.writeln(
        '${preset.name}: cargo failed (see above). Cross builds need the '
        'target installed: rustup target add ${toolchain.triple}',
      );
      failed = true;
      continue;
    }
    final name = switch (preset.os) {
      'windows' => 'live_image_codec.dll',
      'ios' || 'macos' => 'liblive_image_codec.dylib',
      _ => 'liblive_image_codec.so',
    };
    final built = File(
      cross
          ? '$crate/target/${toolchain.triple}/release/$name'
          : '$crate/target/release/$name',
    );
    if (!built.existsSync()) {
      stderr.writeln('${preset.name}: cargo succeeded but $built is missing');
      failed = true;
      continue;
    }
    final out = Directory(
      '$packageRoot/native/'
      '${prebuiltDirectory(os: preset.os, architecture: preset.architecture)}',
    )..createSync(recursive: true);
    final target = File('${out.path}/$name');
    built.copySync(target.path);
    stdout.writeln(
      '${preset.name}: ${target.path} '
      '(${(target.lengthSync() / 1048576).toStringAsFixed(1)} MiB)',
    );
  }
  exit(failed ? 1 : 0);
}

Future<int> _cargo({
  required String crate,
  required String triple,
  required bool cross,
  required Map<String, String> environment,
}) async {
  for (final cargo in cargoCandidates()) {
    try {
      final result = await Process.start(
        cargo,
        <String>[
          'build',
          '--release',
          '--manifest-path',
          '$crate/Cargo.toml',
          if (cross) ...<String>['--target', triple],
        ],
        environment: <String, String>{
          ...Platform.environment,
          ...environment,
          if (cross) 'CARGO_BUILD_TARGET': triple,
        },
        mode: ProcessStartMode.inheritStdio,
      );
      return await result.exitCode;
    } on ProcessException {
      continue;
    }
  }
  stderr.writeln('no `cargo` on PATH or in ~/.cargo/bin');
  return 1;
}

/// This machine, as a preset.
_Preset? _hostPreset() {
  final os = Platform.isMacOS
      ? 'macos'
      : Platform.isWindows
      ? 'windows'
      : Platform.isLinux
      ? 'linux'
      : null;
  if (os == null) return null;
  final arch = Platform.version.contains('arm64') ? 'aarch64' : 'x86_64';
  return _Preset(name: 'host', os: os, architecture: arch);
}
