"""Generate disposable Windows-only SQLx transport override from the locked source."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--output", type=Path, default=root / "target/windows-sqlx")
args = parser.parse_args()
metadata = json.loads(subprocess.check_output([
    "cargo", "metadata", "--locked", "--format-version=1", "--features", "database"
], cwd=root))
package, = (p for p in metadata["packages"] if p["name"] == "sqlx-core" and p["version"] == "0.8.6")
dest = args.output.resolve() / "sqlx-core"
if dest.exists():
    shutil.rmtree(dest)
shutil.copytree(Path(package["manifest_path"]).parent, dest)
# Route only connections in the scoped future, including the control connection.
# Keep the original host in SQLx's TLS and authentication code.
with (dest / "src/rt/mod.rs").open("a", encoding="utf-8") as file:
    file.write("""
#[cfg(feature = "_rt-tokio")]
tokio::task_local! {
    pub static POCKETSSH_SOCKET: std::sync::Mutex<Option<tokio::net::TcpStream>>;
}
""")
socket = dest / "src/net/socket/mod.rs"
source = socket.read_text(encoding="utf-8")
needle = "let stream = TcpStream::connect((host, port)).await?;"
if source.count(needle) != 1:
    raise RuntimeError("SQLx transport changed")
socket.write_text(source.replace(needle, """
        let stream = match crate::rt::POCKETSSH_SOCKET.try_with(|cell| cell.lock().unwrap().take()) {
            Ok(Some(stream)) => stream,
            Ok(None) => return Err(io::Error::other("SSH socket already consumed").into()),
            Err(_) => TcpStream::connect((host, port)).await?,
        };
"""), encoding="utf-8")
(dest.parent / "config.toml").write_text('paths = ["sqlx-core"]\n'.replace('"sqlx-core"', json.dumps(dest.as_posix())), encoding="utf-8")
