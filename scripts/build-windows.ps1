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
$out = Join-Path (Get-Location) 'build/windows/portable/PocketSSH'
$stage = Join-Path (Get-Location) ("build/windows-stage-" + [Guid]::NewGuid().ToString("N"))
try {
    $app = Join-Path $stage "App"
    dotnet publish windows/PocketSSH/PocketSSH.csproj -c Release -r win-x64 --self-contained true -o $app
    Check-Exit
    Copy-Item target/x86_64-pc-windows-msvc/release/pocketssh_core.dll $app
    $resource = Join-Path $stage 'launcher-icon.res'
    $resourceCompiler = (Get-Command rc.exe -ErrorAction SilentlyContinue).Source
    if (-not $resourceCompiler) {
        $kits = Get-ItemPropertyValue 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots' -Name KitsRoot10
        $resourceCompiler = Get-ChildItem (Join-Path $kits 'bin') -Directory |
            Where-Object { $_.Name -match '^10(\.\d+){3}$' } |
            Sort-Object { [version]$_.Name } -Descending |
            ForEach-Object { Join-Path $_.FullName 'x64/rc.exe' } |
            Where-Object { Test-Path -LiteralPath $_ } |
            Select-Object -First 1
        if (-not $resourceCompiler) { throw 'Windows SDK resource compiler rc.exe was not found' }
    }
    & $resourceCompiler /nologo /i (Get-Location).Path /fo $resource windows/Launcher/icon.rc
    Check-Exit
    rustc --edition 2024 --target x86_64-pc-windows-msvc -C target-feature=+crt-static -C opt-level=s -C strip=symbols -C "link-arg=$resource" windows/Launcher/main.rs -o (Join-Path $stage 'PocketSSH.exe')
    Check-Exit
    Remove-Item -LiteralPath $resource
    Move-Item -LiteralPath (Join-Path $app 'Portable.txt') -Destination $stage
    Get-ChildItem -LiteralPath $stage -Recurse -Filter '*.pdb' | Remove-Item
    New-Item -ItemType File -Path (Join-Path $app '.pocketssh-portable') | Out-Null
    if (Get-ChildItem -LiteralPath $stage -Recurse -Force -Directory | Where-Object { $_.Name -eq "Data" -or $_.Name -like "Smoke-*" }) {
        throw 'Unexpected workspace in publish output'
    }
    $archive = Join-Path (Get-Location) 'build/PocketSSH-windows-x64.zip'
    $pendingArchive = "$stage.zip"
    [System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $pendingArchive, [System.IO.Compression.CompressionLevel]::Optimal, $false)
    Move-Item -LiteralPath $pendingArchive -Destination $archive -Force
    # Keep the existing local run directory, but never package anything from it.
    New-Item -ItemType Directory -Force -Path $out | Out-Null
    Copy-Item -Path "$stage/*" -Destination $out -Recurse -Force
} finally {
    if ($pendingArchive -and (Test-Path -LiteralPath $pendingArchive)) { Remove-Item -LiteralPath $pendingArchive -Force }
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
