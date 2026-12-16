import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../hook/toolchain.dart';

/// The names `hook/build.dart` looks a prebuilt library up by:
/// `native/${code.targetOS.name}-${code.targetArchitecture.name}/`.
const Map<String, String> _flutterNames = <String, String>{
  'linux-x64': 'linux-x64',
  'macos-arm64': 'macOS-arm64',
  'windows-x64': 'windows-x64',
  'android-arm64': 'android-arm64',
  'android-arm': 'android-arm',
  'android-x64': 'android-x64',
  'ios-arm64': 'iOS-arm64',
};

void main() {
  group('rustTriple', () {
    test('maps the desktop targets', () {
      expect(
        rustTriple(os: 'linux', architecture: 'x86_64'),
        'x86_64-unknown-linux-gnu',
      );
      expect(
        rustTriple(os: 'macos', architecture: 'aarch64'),
        'aarch64-apple-darwin',
      );
      expect(
        rustTriple(os: 'windows', architecture: 'x86_64'),
        'x86_64-pc-windows-msvc',
      );
    });

    test('maps every Android ABI', () {
      expect(
        rustTriple(os: 'android', architecture: 'aarch64'),
        'aarch64-linux-android',
      );
      expect(
        rustTriple(os: 'android', architecture: 'arm'),
        'armv7-linux-androideabi',
        reason: 'the NDK and Cargo both spell 32-bit ARM this way',
      );
      expect(
        rustTriple(os: 'android', architecture: 'x86_64'),
        'x86_64-linux-android',
      );
    });

    test('the iOS simulator is not the device triple', () {
      expect(
        rustTriple(os: 'ios', architecture: 'aarch64'),
        'aarch64-apple-ios',
      );
      expect(
        rustTriple(os: 'ios', architecture: 'aarch64', iosSimulator: true),
        'aarch64-apple-ios-sim',
        reason: 'a device library cannot be loaded by the simulator',
      );
      expect(
        rustTriple(os: 'ios', architecture: 'x86_64', iosSimulator: true),
        'x86_64-apple-ios-sim',
      );
    });

    test('refuses an architecture it has no target for', () {
      expect(rustTriple(os: 'windows', architecture: 'riscv64gc'), isNull);
    });
  });

  group('prebuiltDirectory', () {
    test('uses Flutter names, which is what the hook looks up', () {
      for (final entry in _flutterNames.entries) {
        final parts = entry.key.split('-');
        final directory = prebuiltDirectory(
          os: parts[0],
          architecture: parts.sublist(1).join('-'),
        );
        expect(directory, entry.value);
      }
    });

    test('ios is iOS and aarch64 is arm64, not the Rust spelling', () {
      expect(
        prebuiltDirectory(os: 'ios', architecture: 'aarch64'),
        'iOS-arm64',
      );
      expect(
        prebuiltDirectory(os: 'macos', architecture: 'x86_64'),
        'macOS-x64',
      );
    });
  });

  group('resolveToolchain', () {
    test('a host target needs nothing', () {
      final toolchain = resolveToolchain(
        os: Platform.isMacOS
            ? 'macos'
            : Platform.isWindows
            ? 'windows'
            : 'linux',
        architecture: 'x86_64',
      );
      expect(toolchain.isUsable, isTrue);
      expect(toolchain.environment, isEmpty);
    });

    test('Android without an NDK says so instead of silently skipping', () {
      final saved = Platform.environment['ANDROID_NDK_HOME'];
      // An explicitly empty NDK is the "no toolchain" case this test needs,
      // and it must not depend on what the machine happens to have installed.
      final toolchain = resolveToolchain(
        os: 'android',
        architecture: 'aarch64',
        androidApi: 26,
      );
      if (findAndroidNdk() == null) {
        expect(toolchain.isUsable, isFalse);
        expect(toolchain.problem, contains('NDK'));
        expect(toolchain.triple, 'aarch64-linux-android');
      } else {
        expect(toolchain.isUsable, isTrue, reason: 'NDK at $saved');
        expect(
          toolchain.environment['CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER'],
          endsWith('26-clang'),
        );
      }
    });

    test('an Android toolchain points Cargo at NDK clang, not the host cc', () {
      final ndk = findAndroidNdk();
      if (ndk == null) {
        markTestSkipped('no Android NDK on this machine');
        return;
      }
      final toolchain = resolveToolchain(
        os: 'android',
        architecture: 'arm',
        androidApi: 26,
      );
      expect(toolchain.isUsable, isTrue);
      final linker =
          toolchain.environment['CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_LINKER'];
      expect(linker, contains('armv7a-linux-androideabi26-clang'));
      expect(
        toolchain.environment['CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_RUSTFLAGS'],
        contains('max-page-size=16384'),
        reason: 'Android 15 devices only load 16 KiB page segments',
      );
    });
  });
}
