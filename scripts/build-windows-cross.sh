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
dotnet publish windows/PocketSSH/PocketSSH.csproj -c Release -r win-x64 --self-contained true -o "$stage/App"
cp target/x86_64-pc-windows-gnu/release/pocketssh_core.dll "$stage/App/"
x86_64-w64-mingw32-strip --strip-debug "$stage/App/pocketssh_core.dll"
x86_64-w64-mingw32-windres -I "$PWD" windows/Launcher/icon.rc -O coff -o "$stage/launcher-icon.o"
rustc --edition 2024 --target x86_64-pc-windows-gnu -C linker=x86_64-w64-mingw32-gcc -C opt-level=s -C strip=symbols -C "link-arg=$stage/launcher-icon.o" windows/Launcher/main.rs -o "$stage/PocketSSH.exe"
rm "$stage/launcher-icon.o"
mv "$stage/App/Portable.txt" "$stage/Portable.txt"
touch "$stage/App/.pocketssh-portable"
python3 - "$stage" <<'PY'
from pathlib import Path
import hashlib, subprocess, sys, zipfile
base=Path(sys.argv[1])
for name in ['PocketSSH.exe','PocketSSH.dll','pocketssh_core.dll','Editor/index.html','Editor/editor.js','Editor/editor.css','WebView2Loader.dll','zxing.dll','ICSharpCode.AvalonEdit.dll','coreclr.dll','PresentationFramework.dll','Fonts/SourceCodePro-Regular.ttf']:
    assert (base/'App'/name).stat().st_size>0,name
for name in ['PocketSSH.exe','App/PocketSSH.exe','App/pocketssh_core.dll']:
    info=subprocess.check_output(['x86_64-w64-mingw32-objdump','-p',base/name],text=True)
    assert 'pei-x86-64' in info
    if name.endswith('.exe'):
        assert 'Entry: ID: 0x000003' in info and 'Entry: ID: 0x00000e' in info, name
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
    names = check.namelist()
    assert {n for n in names if '/' not in n} == {'PocketSSH.exe', 'Portable.txt'}
    assert 'App/.pocketssh-portable' in names
    assert not any(part.lower() == 'data' or part.lower().startswith('smoke-')
                   for name in names for part in Path(name).parts[:-1])
digest=hashlib.sha256(archive.read_bytes()).hexdigest()
archive.with_suffix('.zip.sha256').write_text(f'{digest}  {archive.name}\n')
print(archive, digest)
PY
