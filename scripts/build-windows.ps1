$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
function Check-Exit { if ($LASTEXITCODE -ne 0) { throw "Build failed with exit code $LASTEXITCODE" } }
rustup target add x86_64-pc-windows-msvc
Check-Exit
# Keep the Rust DLL independent of a separately installed VC++ redistributable.
$previousFlags = $env:RUSTFLAGS
try {
    $env:RUSTFLAGS = "$previousFlags -C target-feature=+crt-static".Trim()
    cargo build --locked --release -p pocketssh-core --target x86_64-pc-windows-msvc
    Check-Exit
} finally { $env:RUSTFLAGS = $previousFlags }
$out = Join-Path (Get-Location) 'build/windows/PocketSSH'
dotnet publish windows/PocketSSH/PocketSSH.csproj -c Release -r win-x64 --self-contained true -o $out
Check-Exit
Copy-Item target/x86_64-pc-windows-msvc/release/pocketssh_core.dll $out
Compress-Archive -Path "$out/*" -DestinationPath build/PocketSSH-windows-x64.zip -Force
