#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
out=${1:-"$root/build/tauri-screenshots/about-live"}
mkdir -p "$out"
out=$(cd "$out" && pwd)
work=$(mktemp -d)
pid=
cleanup() {
  if [[ -n "$pid" ]]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export CARGO_TARGET_DIR="$work/target"
export CARGO_PROFILE_DEV_DEBUG=0
# Instrument only an isolated source copy. Both windows use the normal frontend and IPC.
rsync -a --exclude target --exclude .git desktop core "$work/"
mkdir -p "$work/macos/Sources/PocketSSH"
cp -R macos/Sources/PocketSSH/Resources "$work/macos/Sources/PocketSSH/"
python3 - "$work/desktop" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])

def patch(file, old, new):
    path = root / file
    source = path.read_text()
    if source.count(old) != 1:
        raise SystemExit(f"Expected one instrumentation point in {file}: {old}")
    path.write_text(source.replace(old, new, 1))

patch("src/about.rs", "reqwest::blocking::Client::builder()", "reqwest::blocking::Client::builder().no_proxy()")
patch("src/settings_window.rs", '    crate::vault::startup_surface(&app)', '    let _ = app;\n    "create-preview"')
patch("src/window_state.rs", '    app.path()\n        .app_data_dir()\n        .ok()\n        .map(|directory| directory.join("workspace-window-size.json"))', "    let _ = app;\n    None")
patch("src/settings_window.rs", '        let path = app\n            .path()\n            .app_data_dir()\n            .ok()\n            .map(|dir| dir.join("ui-preferences.json"));', "        let _ = app;\n        let path: Option<PathBuf> = None;")
patch("src/about.rs", 'cfg!(debug_assertions)\n        && std::env::args_os()\n            .any(|arg| arg == "--about-preview" || arg == "--settings-about-preview")', 'false')
patch("src/about.rs", '    let current = app.package_info().version.to_string();', '''    use std::sync::atomic::{AtomicBool, Ordering};
    static FIRST: AtomicBool = AtomicBool::new(true);
    if FIRST.swap(false, Ordering::SeqCst) {
        return Ok(UpdateResult::Failed);
    }
    let current = app.package_info().version.to_string();''')
patch("src/about.rs", '        Ok(result) => result,', '''        Ok(result) => {
            eprintln!("ABOUT_GITHUB {:?}", result);
            result
        },''')
patch("src/about.rs", 'std::process::Command::new("/usr/bin/open")', 'std::process::Command::new(std::env::var_os("ABOUT_VERIFY_OPENER").unwrap())')
patch("src/settings_window.rs", 'if matches!(title.as_str(), "关于 PocketSSH" | "About PocketSSH") {', 'if title.starts_with("About Verify ") || matches!(title.as_str(), "关于 PocketSSH" | "About PocketSSH") {')
patch("src/settings_window.rs", '        .title("设置")', '''        .title("设置")
        .on_document_title_changed(|window, title| {
            if title.starts_with("About Verify ") { let _ = window.set_title(&title); }
        })''')
patch("ui/about.js", '      check.disabled = false;', '''      check.disabled = false;
      document.title = 'About Verify ' + outcome.status;''')
patch("ui/about.js", '    checkForUpdates();\n  }', '''    checkForUpdates();
    // Use the same click handlers as ordinary interaction.
    const step = setInterval(() => {
      if (document.title === 'About Verify failed') {
        if (document.documentElement.dataset.retried) {
          document.title = 'About Verify retry_failed';
          clearInterval(step);
        } else if (check.textContent === '重试' || check.textContent === 'Retry') {
          document.documentElement.dataset.retried = 'yes';
          check.click();
        }
      } else if (['About Verify current', 'About Verify available'].includes(document.title)) {
        clearInterval(step);
        release.click();
      }
    }, 4000);
  }''')
PY
# The opener recorder validates native argv without loading a signed-in browser profile.
cat > "$work/open-recorder" <<'RECORDER'
#!/bin/sh
[ "$#" -eq 1 ] || exit 1
printf '%s\n' "$1" > "$ABOUT_VERIFY_OPENED"
RECORDER
chmod +x "$work/open-recorder"
export ABOUT_VERIFY_OPENER="$work/open-recorder"
unset POCKETSSH_BUILD_NUMBER
cargo build --locked --manifest-path "$work/desktop/Cargo.toml"
swiftc desktop/tests/capture-window.swift -o "$work/capture-window"

capture() {
  local title=$1 path=$2 window
  window=$("$work/capture-window" "$pid" "$title") || return 1
  screencapture -x -o -l "$window" "$path" && test -s "$path"
}
for surface in settings-about about; do
  export ABOUT_VERIFY_OPENED="$work/$surface.url"
  log="$out/$surface.log"
  "$CARGO_TARGET_DIR/debug/pocketssh-desktop" "--$surface-preview" >"$log" 2>&1 &
  pid=$!
  for ((i=0; i<120; i++)); do
    if capture "About Verify failed" "$out/$surface-failure.png"; then break; fi
    sleep .1
  done
  test "$i" -lt 120
  status=
  for ((i=0; i<250; i++)); do
    for expected in current available; do
      if capture "About Verify $expected" "$out/$surface-github.png"; then status=$expected; break; fi
    done
    if [[ -n "$status" && -s "$ABOUT_VERIFY_OPENED" ]]; then break; fi
    sleep .1
  done
  test "$i" -lt 250
  grep -Eq '^ABOUT_GITHUB (Current|Available)' "$log"
  [[ $(cat "$ABOUT_VERIFY_OPENED") == 'https://github.com/firzen/PocketSSH/releases/latest' ]]
  printf 'Verified %s (%s) and fixed opener URL\n' "$surface" "$status" | tee -a "$log"
  kill "$pid"
  wait "$pid" 2>/dev/null || true
  pid=
done
