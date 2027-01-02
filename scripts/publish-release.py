#!/usr/bin/env python3
"""Publish prepared, tagged builds. Example: scripts/publish-release.py v0.9.3"""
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


def prepare(tag, update_existing=False):
    match = re.fullmatch(r"v(\d+\.\d+\.\d+)", tag)
    if not match:
        raise SystemExit(f"Invalid stable tag: {tag}")
    version = match[1]
    title = f"PocketSSH {version}"
    folder = Path(f"build/release-{version}")
    files = [folder / f"PocketSSH-{version}-{suffix}" for suffix in
             ("android-arm64-debug.apk", "macos-arm64.zip", "macos-x86_64.zip", "windows-x64-portable.zip")]
    notes = Path(f"docs/releases/{tag}.md")
    if not notes.read_text().strip():
        raise SystemExit(f"Missing release notes for {tag}")
    head = run("git", "rev-parse", "HEAD")
    refs = run("git", "ls-remote", "origin", f"refs/tags/{tag}", f"refs/tags/{tag}^{{}}")
    remote_commit = refs.splitlines()[-1].split()[0] if refs else None
    if update_existing:
        if not remote_commit or subprocess.call(["git", "merge-base", "--is-ancestor", remote_commit, head]):
            raise SystemExit(f"Published tag {tag} must be an ancestor of HEAD")
    elif remote_commit != head:
        raise SystemExit(f"Push {tag} at HEAD first")
    sums = folder / "SHA256SUMS.txt"
    digests = {file.name: hashlib.sha256(file.read_bytes()).hexdigest() for file in files}
    sums.write_text("".join(f"{digest}  {name}\n" for name, digest in digests.items()))
    digests[sums.name] = hashlib.sha256(sums.read_bytes()).hexdigest()
    return tag, title, notes, [*files, sums], digests


def verify(release, digests):
    remote = {asset["name"]: asset["digest"] for asset in release["assets"] if asset["state"] == "uploaded"}
    if remote != {name: "sha256:" + digest for name, digest in digests.items()}:
        raise SystemExit(f"Asset mismatch for {release['tag_name']}. Build caches retained.")


def publish(builds, update_existing=False):
    existing = json.loads(run("gh", "api", "repos/{owner}/{repo}/releases?per_page=100"))
    for tag, title, notes, files, digests in builds:
        release = next((item for item in existing if item["tag_name"] == tag), None)
        if update_existing:
            if release is None or release["draft"] or release["prerelease"]:
                raise SystemExit(f"Expected a public stable release: {tag}")
            remote = {asset["name"]: asset["digest"] for asset in release["assets"] if asset["state"] == "uploaded"}
            for file in files[:-1]:
                if file.name in remote and remote[file.name] != "sha256:" + digests[file.name]:
                    raise SystemExit(f"Refusing to replace published binary: {file.name}")
            missing = [file for file in files[:-1] if file.name not in remote]
            if missing:
                run("gh", "release", "upload", tag, *missing)
            if remote.get(files[-1].name) != "sha256:" + digests[files[-1].name]:
                run("gh", "release", "upload", tag, files[-1], "--clobber")
            run("gh", "release", "edit", tag, "--notes-file", notes, "--latest")
            release = json.loads(run("gh", "api", f"repos/{{owner}}/{{repo}}/releases/tags/{tag}"))
        elif release is None:
            run("gh", "release", "create", tag, "--draft", "--verify-tag", "--title", title,
                "--notes-file", notes, *files)
            existing = json.loads(run("gh", "api", "repos/{owner}/{repo}/releases?per_page=100"))
            release = next(item for item in existing if item["tag_name"] == tag)
        verify(release, digests)
        if release["draft"]:
            run("gh", "release", "edit", tag, "--draft=false", "--latest")
        public = json.loads(run("gh", "api", f"repos/{{owner}}/{{repo}}/releases/tags/{tag}"))
        if public["draft"] or public["prerelease"] or not public["published_at"]:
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
    args = sys.argv[1:]
    update_existing = args[0] == "--update-existing"
    tags = args[1:] if update_existing else args
    if not tags:
        raise SystemExit(__doc__)
    publish([prepare(tag, update_existing) for tag in tags], update_existing)
    clean()
