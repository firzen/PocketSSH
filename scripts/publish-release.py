#!/usr/bin/env python3
"""Publish prepared, tagged builds. Example: scripts/publish-release.py v0.9.3-windows-preview.1 v0.9.3"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def prepare(tag):
    match = re.fullmatch(r"v(\d+\.\d+\.\d+)(?:-windows-preview\.(\d+))?", tag)
    if not match:
        raise SystemExit(f"Invalid tag: {tag}")
    version, preview = match.groups()
    title = f"PocketSSH {version}"
    if preview:
        title += f" · Windows x64 Portable Preview {preview}"
        folder = Path(f"build/release-windows-{version}-preview.{preview}")
        files = [folder / f"PocketSSH-{version}-windows-x64-portable-preview.{preview}.zip"]
    else:
        folder = Path(f"build/release-{version}")
        files = [folder / f"PocketSSH-{version}-{suffix}" for suffix in
                 ("android-arm64-debug.apk", "macos-arm64.zip", "macos-x86_64.zip")]
    notes = Path(f"docs/releases/{tag}.md")
    if not notes.read_text().strip():
        raise SystemExit(f"Missing release notes for {tag}")
    head = run("git", "rev-parse", "HEAD")
    refs = run("git", "ls-remote", "origin", f"refs/tags/{tag}", f"refs/tags/{tag}^{{}}")
    if not refs or refs.splitlines()[-1].split()[0] != head:
        raise SystemExit(f"Push {tag} at HEAD first")
    sums = folder / "SHA256SUMS.txt"
    digests = {file.name: hashlib.sha256(file.read_bytes()).hexdigest() for file in files}
    sums.write_text("".join(f"{digest}  {name}\n" for name, digest in digests.items()))
    digests[sums.name] = hashlib.sha256(sums.read_bytes()).hexdigest()
    return tag, title, preview, notes, [*files, sums], digests


def verify(release, digests):
    remote = {asset["name"]: asset["digest"] for asset in release["assets"] if asset["state"] == "uploaded"}
    if remote != {name: "sha256:" + digest for name, digest in digests.items()}:
        raise SystemExit(f"Asset mismatch for {release['tag_name']}. Build caches retained.")


def publish(builds):
    existing = json.loads(run("gh", "api", "repos/{owner}/{repo}/releases?per_page=100"))
    for tag, title, preview, notes, files, digests in builds:
        release = next((item for item in existing if item["tag_name"] == tag), None)
        if release is None:
            run("gh", "release", "create", tag, "--draft", "--verify-tag", "--title", title,
                "--notes-file", notes, *(["--prerelease"] if preview else []), *files)
            existing = json.loads(run("gh", "api", "repos/{owner}/{repo}/releases?per_page=100"))
            release = next(item for item in existing if item["tag_name"] == tag)
        verify(release, digests)
        if release["draft"]:
            run("gh", "release", "edit", tag, "--draft=false",
                "--prerelease" if preview else "--latest")
        public = json.loads(run("gh", "api", f"repos/{{owner}}/{{repo}}/releases/tags/{tag}"))
        if public["draft"] or public["prerelease"] != bool(preview) or not public["published_at"]:
            raise SystemExit(f"Unexpected release status: {tag}")
        verify(public, digests)
        print(public["html_url"], flush=True)


def clean():
    # Remove only exact cache paths. Git clean can expand an ignored parent.
    paths = ["target", "macos/.build/out", "macos/.build/release", "android/.gradle",
             "build/app/generated", "build/app/intermediates", "build/app/kotlin", "build/app/tmp"]
    for project in Path("windows").glob("*/*.csproj"):
        paths.append(project.parent / "obj")
        binaries = project.parent / "bin"
        if not any(binaries.rglob("Data")):
            paths.append(binaries)
    for path in map(Path, paths):
        if any(parent.is_symlink() for parent in path.parents):
            continue
        if not path.exists() and not path.is_symlink():
            continue
        if run("git", "ls-files", "--", path) or subprocess.call(["git", "check-ignore", "-q", "--", path]):
            continue
        if path.is_symlink():
            path.unlink()
        elif path.is_dir() and not any(path.rglob(".git")):
            shutil.rmtree(path)
        else:
            continue
        print(f"Removed {path}")


if __name__ == "__main__":
    os.chdir(ROOT)
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    publish([prepare(tag) for tag in sys.argv[1:]])
    clean()
