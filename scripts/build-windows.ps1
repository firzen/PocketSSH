$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
function Check-Exit { if ($LASTEXITCODE -ne 0) { throw "Build failed with exit code $LASTEXITCODE" } }
rustup target add x86_64-pc-windows-msvc
Check-Exit
python scripts/windows-sqlx.py
Check-Exit
# Keep the Rust DLL independent of a separately installed VC++ redistributable.
$previousFlags = $env:RUSTFLAGS
try {
    $env:RUSTFLAGS = "$previousFlags -C target-feature=+crt-static".Trim()
    cargo --config target/windows-sqlx/config.toml build --locked --release --features database -p pocketssh-core --target x86_64-pc-windows-msvc
    Check-Exit
} finally { $env:RUSTFLAGS = $previousFlags }
$out = Join-Path (Get-Location) 'build/windows/PocketSSH'
$stage = Join-Path (Get-Location) ("build/windows-stage-" + [Guid]::NewGuid().ToString("N"))
try {
    dotnet publish windows/PocketSSH/PocketSSH.csproj -c Release -r win-x64 --self-contained true -o $stage
    Check-Exit
    Copy-Item target/x86_64-pc-windows-msvc/release/pocketssh_core.dll $stage
    if ((Test-Path -LiteralPath (Join-Path $stage 'Data')) -or (Get-ChildItem -LiteralPath $stage -Force -Filter 'Smoke-*')) {
        throw 'Unexpected workspace in publish output'
    }
    Compress-Archive -Path "$stage/*" -DestinationPath build/PocketSSH-windows-x64.zip -Force
    # Keep the existing local run directory, but never package anything from it.
    New-Item -ItemType Directory -Force -Path $out | Out-Null
    Copy-Item -Path "$stage/*" -Destination $out -Recurse -Force
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
