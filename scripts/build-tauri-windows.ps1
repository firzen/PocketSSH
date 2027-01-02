$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($env:OS -ne 'Windows_NT') {
    throw 'Build the PocketSSH Tauri development package on Windows with the MSVC Rust toolchain.'
}

$root = Split-Path -Parent $PSScriptRoot
$target = 'x86_64-pc-windows-msvc'
$targetDir = Join-Path $root 'target/tauri-windows'
$sqlxDir = Join-Path $targetDir 'sqlx'
$config = Join-Path $sqlxDir 'config.toml'
$manifest = Join-Path $root 'desktop/Cargo.toml'
$output = Join-Path $root 'build/PocketSSH-windows-x64-tauri-development.zip'

Push-Location $root
try {
    python scripts/windows-sqlx.py --output $sqlxDir
    if ($LASTEXITCODE -ne 0) { throw 'Preparing the Windows SQLx transport failed.' }

    $cargoArgs = @('--config', $config, '--locked', '--manifest-path', $manifest,
        '--target', $target, '--target-dir', $targetDir)
    cargo test --release @cargoArgs
    if ($LASTEXITCODE -ne 0) { throw 'Windows desktop tests failed.' }
    cargo build --release @cargoArgs
    if ($LASTEXITCODE -ne 0) { throw 'Windows desktop build failed.' }

    $binary = Join-Path $targetDir "$target/release/pocketssh-desktop.exe"
    $stage = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))
    try {
        Copy-Item $binary (Join-Path $stage.FullName 'PocketSSH.exe')
        @'
PocketSSH Tauri development build for Windows x64

Extract the ZIP and open PocketSSH.exe. Microsoft Edge WebView2 Runtime
is required. This unsigned development build creates a separate workspace
under %APPDATA%\com.pocketssh.desktop.development.
'@ | Set-Content -Encoding utf8 (Join-Path $stage.FullName 'Development.txt')

        New-Item -ItemType Directory -Force (Split-Path -Parent $output) | Out-Null
        Compress-Archive -Path (Join-Path $stage.FullName '*') -DestinationPath $output -Force
    } finally {
        Remove-Item -LiteralPath $stage.FullName -Recurse -Force
    }

    $hash = (Get-FileHash -LiteralPath $output -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $(Split-Path -Leaf $output)" | Set-Content -Encoding ascii "$output.sha256"
    Write-Output $output
} finally {
    Pop-Location
}
