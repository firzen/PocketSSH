#![windows_subsystem = "windows"]

use std::io;
use std::path::Path;
use std::process::Command;

#[link(name = "user32")]
unsafe extern "system" {
    fn MessageBoxW(window: isize, text: *const u16, title: *const u16, flags: u32) -> i32;
}

fn launch() -> io::Result<i32> {
    let executable = std::env::current_exe()?;
    let root = executable.parent().unwrap_or_else(|| Path::new("."));
    let app = root.join("App");
    let status = Command::new(app.join("PocketSSH.exe"))
        .current_dir(&app)
        .args(std::env::args_os().skip(1))
        .status()?;
    Ok(status.code().unwrap_or(1))
}

fn main() {
    match launch() {
        Ok(code) => std::process::exit(code),
        Err(error) => {
            let text: Vec<u16> = format!(
                "无法启动 PocketSSH。请完整解压 ZIP 并保留 App 文件夹。\n\nCould not start PocketSSH. Extract the entire ZIP and keep the App folder.\n\n{error}"
            )
            .encode_utf16()
            .chain(std::iter::once(0))
            .collect();
            let title: Vec<u16> = "PocketSSH\0".encode_utf16().collect();
            unsafe { MessageBoxW(0, text.as_ptr(), title.as_ptr(), 0x10) };
            std::process::exit(1);
        }
    }
}
