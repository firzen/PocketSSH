"""Run the release cleaner inside a disposable repository."""
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
clean = runpy.run_path(str(root / "scripts/publish-release.py"))["clean"]
with tempfile.TemporaryDirectory() as directory:
    os.chdir(directory)
    subprocess.run(["git", "init", "-q"], check=True)
    Path(".gitignore").write_text((root / ".gitignore").read_text())
    caches = ["target/release/test", "macos/.build/out/foo", "build/app/intermediates/x",
              "android/.gradle/test", "windows/PocketSSH/obj/test", "windows/VaultTests/bin/foo"]
    keep = ["build/release-0.9.3/out", "build/app/outputs/app.apk", "build/site.abc/.git/config",
            "windows/PocketSSH/bin/Data/keep", "windows/PocketSSH/a.csproj", "windows/VaultTests/a.csproj",
            "android/local.properties", "macos/.build/checkouts/test"]
    for name in caches + keep:
        file = Path(name)
        file.parent.mkdir(parents=True, exist_ok=True)
        file.touch()
    clean()
    for name in keep:
        assert Path(name).exists(), name
    for name in caches:
        assert not Path(name).exists(), name
    os.chdir(root)
