param(
  [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path,
  [string]$WorkDir = $(if ($env:PURELIVE_CONCORD_WIN_WORK_DIR) { $env:PURELIVE_CONCORD_WIN_WORK_DIR } else { Join-Path ([System.IO.Path]::GetTempPath()) "purelive_concord_win_build" })
)
$ErrorActionPreference = "Stop"

$cargo = Get-Command cargo.exe -ErrorAction SilentlyContinue
if (-not $cargo -and (Test-Path "F:\Caches\cargo\bin\cargo.exe")) {
  $env:PATH = "F:\Caches\cargo\bin;$env:PATH"
  $cargo = Get-Command cargo.exe -ErrorAction Stop
}
if (-not $cargo) {
  throw "cargo.exe not found on Windows host."
}

$srcDir = Join-Path $RepoRoot "native\purelive_concord"
$stageDir = Join-Path $WorkDir "crate"
$targetDir = Join-Path $WorkDir "target"
New-Item -ItemType Directory -Force -Path $stageDir, $targetDir | Out-Null

# Stage pure-Rust crate to local NTFS for fast MSVC compilation (avoid UNC locks)
robocopy $srcDir $stageDir /MIR /XD target build .git /NFL /NDL /NJH /NJS /NC /NS | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Robocopy failed with exit code $LASTEXITCODE" }

$env:CARGO_TARGET_DIR = $targetDir
Write-Output "[purelive_concord-win] Running cargo test on x86_64-pc-windows-msvc..."
& cargo test --manifest-path (Join-Path $stageDir "Cargo.toml") --features purelive-ffi
if ($LASTEXITCODE -ne 0) { throw "cargo test failed with exit code $LASTEXITCODE" }

Write-Output "[purelive_concord-win] Building purelive_concord.dll (Release)..."
& cargo build --manifest-path (Join-Path $stageDir "Cargo.toml") --release --features purelive-ffi --target x86_64-pc-windows-msvc
if ($LASTEXITCODE -ne 0) { throw "cargo build failed with exit code $LASTEXITCODE" }

$dll = Join-Path $targetDir "x86_64-pc-windows-msvc\release\purelive_concord.dll"
if (-not (Test-Path -LiteralPath $dll)) {
  $dll = Join-Path $targetDir "release\purelive_concord.dll"
}
if (-not (Test-Path -LiteralPath $dll)) {
  throw "purelive_concord.dll not found under $targetDir"
}

$outDir = Join-Path $RepoRoot "native\purelive_concord\build"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
Copy-Item -LiteralPath $dll -Destination (Join-Path $outDir "purelive_concord.dll") -Force
Get-Item -LiteralPath (Join-Path $outDir "purelive_concord.dll") | Format-List FullName, Length, LastWriteTime
Write-Output "[purelive_concord-win] SUCCESS"
