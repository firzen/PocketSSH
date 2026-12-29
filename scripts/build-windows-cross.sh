#!/bin/sh
# Build the unsigned Windows x64 preview on macOS with MinGW-w64.
set -eu
cd "$(dirname "$0")/.."
command -v x86_64-w64-mingw32-gcc >/dev/null
rustup target add x86_64-pc-windows-gnu
python3 scripts/windows-sqlx.py
export CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=x86_64-w64-mingw32-gcc
cargo --config target/windows-sqlx/config.toml build --locked --release --features database -p pocketssh-core --target x86_64-pc-windows-gnu
mkdir -p build
stage="$(mktemp -d "$PWD/build/windows-cross.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
dotnet publish windows/PocketSSH/PocketSSH.csproj -c Release -r win-x64 --self-contained true -o "$stage"
cp target/x86_64-pc-windows-gnu/release/pocketssh_core.dll "$stage/"
x86_64-w64-mingw32-strip --strip-debug "$stage/pocketssh_core.dll"
python3 - "$stage" <<'PY'
from pathlib import Path
import hashlib, subprocess, sys, zipfile
base=Path(sys.argv[1])
for name in ['PocketSSH.exe','PocketSSH.dll','pocketssh_core.dll','Editor/index.html','Editor/editor.js','Editor/editor.css','WebView2Loader.dll','zxing.dll','ICSharpCode.AvalonEdit.dll','coreclr.dll','PresentationFramework.dll','Fonts/SourceCodePro-Regular.ttf']:
    assert (base/name).stat().st_size>0,name
for name in ['PocketSSH.exe','pocketssh_core.dll']:
    info=subprocess.check_output(['x86_64-w64-mingw32-objdump','-p',base/name],text=True)
    assert 'pei-x86-64' in info
    if name.endswith('.dll'):
        assert all(symbol in info for symbol in ['pocketssh_call','pocketssh_free','pocketssh_core_version'])
        assert not any(lib in info.lower() for lib in ['libgcc_s','libwinpthread','libstdc++'])
archive=base.parent/'PocketSSH-windows-x64-preview.zip'
with zipfile.ZipFile(archive,'w',zipfile.ZIP_DEFLATED) as out:
    for file in sorted(base.rglob('*')):
        if file.is_file() and file.suffix!='.pdb':
            out.write(file,file.relative_to(base))
with zipfile.ZipFile(archive) as check:
    assert check.testzip() is None
    assert not any(n.lower().startswith(('data/', 'smoke-')) for n in check.namelist())
digest=hashlib.sha256(archive.read_bytes()).hexdigest()
archive.with_suffix('.zip.sha256').write_text(f'{digest}  {archive.name}\n')
print(archive, digest)
PY
