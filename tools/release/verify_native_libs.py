#!/usr/bin/env python3
"""Refuses a package that ships without the Rust image decoder (R03).

`live_image_codec` is a Native Assets code asset: `hook/build.dart` compiles
`rust/` and Flutter copies the result into the bundle. When that hook cannot
compile (no Rust toolchain, no NDK for an Android ABI, a Rust target that was
never `rustup target add`ed) it registers nothing, the app falls back to Skia,
and the only symptom is that covers decode slower and animated WebP, AVIF and
JXL quietly stop working. A packaged build has no console, so this checks the
artifact itself.

usage: python3 tools/release/verify_native_libs.py ARTIFACT [ARTIFACT ...]
  ARTIFACT  a bundle directory (Linux/Windows release dir), a .tar.gz/.zip,
            a .app, an .ipa or an .apk

Exit 1 (with the same advice the hook prints) when the library is missing.
"""
import argparse
import subprocess
import sys
import tarfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

# Platform -> file names a decoder library can have in a bundle.
LIBRARY_NAMES = ('liblive_image_codec.so', 'liblive_image_codec.dylib', 'live_image_codec.dll')

ADVICE = """\
the Rust image decoder is not in this package: it will decode through Skia
(no animated WebP, no AVIF/JXL, slower covers). Build it with
  bash packages/live_image_codec/tools/build_native.sh android     # or host, ios-*
and make sure the hook can compile: Rust installed (`rustup target add
<triple>`), and for Android an NDK under $ANDROID_HOME/ndk or ANDROID_NDK_HOME.
The hook's warning was printed during `flutter build` as
"live_image_codec: NO LIBRARY for ..."."""


def is_library(name: str) -> bool:
    return Path(name).name in LIBRARY_NAMES


def inside_directory(root: Path) -> list[str]:
    return [str(p.relative_to(root)) for p in root.rglob('*') if p.is_file() and is_library(p.name)]


def inside_archive(path: Path) -> list[str]:
    if path.suffix == '.apk' or path.suffix == '.zip' or path.suffix == '.ipa':
        with zipfile.ZipFile(path) as archive:
            return [n for n in archive.namelist() if is_library(n)]
    if path.name.endswith(('.tar.gz', '.tgz', '.tar.xz')):
        with tarfile.open(path) as archive:
            return [m.name for m in archive.getmembers() if m.isfile() and is_library(m.name)]
    raise SystemExit(f'{path}: not a directory, .tar.gz, .zip, .ipa or .apk')


def abi_entries(found: list[str]) -> dict[str, str]:
    """`lib/<abi>/liblive_image_codec.so` → {abi: entry}."""
    abis = {}
    for entry in found:
        parts = entry.replace('\\', '/').split('/')
        if len(parts) >= 3 and parts[-3] == 'lib':
            abis[parts[-2]] = entry
    return abis


def check_android(path: Path, found: list[str]) -> list[str]:
    """An APK/IPA must carry the library for every ABI it carries Flutter for."""
    abis = abi_entries(found)
    if not abis:
        return [f'{path.name}: no lib/<abi>/liblive_image_codec.so']
    problems = []
    if path.suffix == '.apk':
        with zipfile.ZipFile(path) as archive:
            names = archive.namelist()
        flutter_abis = {
            n.split('/')[1] for n in names if n.startswith('lib/') and n.count('/') >= 2
        }
        missing = sorted(flutter_abis - set(abis))
        if missing:
            problems.append(f'{path.name}: no decoder for {", ".join(missing)}')
    return problems


def check_one(path: Path) -> list[str]:
    if path.is_dir():
        found = inside_directory(path)
    else:
        found = inside_archive(path)
    if path.suffix == '.apk':
        problems = check_android(path, found)
        if problems:
            return problems
    if path.suffix == '.ipa':
        abis = abi_entries(found)
        # An .ipa is a zip of Runner.app: `Frameworks/` or the app root holds
        # the dylib, so accept a bare name too.
        if not abis and not found:
            return [f'{path.name}: no liblive_image_codec.dylib inside Payload']
    if not found:
        return [f'{path.name}: no {"/".join(LIBRARY_NAMES)} anywhere']
    for entry in sorted(found):
        print(f'  {path.name}: {entry}')
    return []


def macos_universal(path: Path) -> list[str]:
    """The dylib must be fat when the app binary is: a thin slice breaks the
    other architecture at launch, which `lipo -info` on the app would not show."""
    dylibs = [p for p in path.rglob(LIBRARY_NAMES[1])]
    if not dylibs:
        return []
    problems = []
    for dylib in dylibs:
        info = subprocess.run(['lipo', '-info', str(dylib)], capture_output=True, text=True)
        if info.returncode != 0:
            problems.append(f'{dylib}: lipo cannot read it')
            continue
        if 'arm64' not in info.stdout or 'x86_64' not in info.stdout:
            problems.append(f'{dylib}: not universal ({info.stdout.strip()})')
    return problems


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('artifacts', nargs='+', help='bundle dir, tar.gz, zip, .app, .ipa or .apk')
    parser.add_argument(
        '--universal-macos',
        action='store_true',
        help='also require the macOS dylib to carry both arm64 and x86_64',
    )
    args = parser.parse_args()

    problems = []
    for name in args.artifacts:
        artifact = Path(name)
        if not artifact.exists():
            problems.append(f'{artifact}: does not exist')
            continue
        print(f'checking {artifact}')
        problems.extend(check_one(artifact))
        if args.universal_macos and artifact.suffix == '.app':
            problems.extend(macos_universal(artifact))

    if problems:
        for problem in problems:
            print(f'FAIL {problem}', file=sys.stderr)
        print(f'\n{ADVICE}', file=sys.stderr)
        return 1
    print('ok: the Rust image decoder is bundled')
    return 0


if __name__ == '__main__':
    sys.exit(main())
