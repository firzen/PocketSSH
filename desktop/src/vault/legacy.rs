//! Read-only import from the native macOS workspace.
use super::{create_archive_with_entries, open, read_image, Archive};
use std::{
    ffi::CString,
    fs::{self, DirBuilder, File, OpenOptions},
    io::{self, Read, Write},
    os::unix::{
        ffi::OsStrExt,
        fs::{DirBuilderExt, MetadataExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
};
use zeroize::Zeroizing;

pub(super) const DIRECTORY: &str = "vault";
pub(super) const FILE: &str = "workspace.enc";

pub(super) fn source(app: &tauri::AppHandle) -> Result<PathBuf, String> {
    #[cfg(debug_assertions)]
    if let Some(path) = std::env::var_os("POCKETSSH_STARTUP_TEST_SOURCE") {
        return Ok(path.into());
    }
    use tauri::Manager;
    Ok(app
        .path()
        .data_dir()
        .map_err(|_| "无法定位旧版工作区")?
        .join("PocketSSH")
        .join(DIRECTORY))
}

const REMEMBERED: &str = "auto-unlock.secret";

pub(super) fn has_remembered(directory: &Path) -> bool {
    fs::symlink_metadata(directory.join(REMEMBERED)).is_ok()
}

pub(super) fn remembered(directory: &Path) -> Result<Zeroizing<String>, String> {
    const ERROR: &str = "自动解锁失败，请输入统一加密密码重试。";
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(directory.join(REMEMBERED))
        .map_err(|_| ERROR)?;
    let metadata = file.metadata().map_err(|_| ERROR)?;
    if !metadata.is_file()
        || metadata.uid() != unsafe { libc::geteuid() }
        || metadata.mode() & 0o077 != 0
    {
        return Err(ERROR.into());
    }
    let mut password = Zeroizing::new(String::new());
    file.take(65_537)
        .read_to_string(&mut password)
        .map_err(|_| ERROR)?;
    if password.is_empty() || password.len() > 65_536 {
        return Err(ERROR.into());
    }
    Ok(password)
}

pub(super) fn update_remembered(
    directory: &Path,
    password: &str,
    remember: bool,
) -> Result<(), String> {
    let destination = directory.join(REMEMBERED);
    if !remember {
        return match fs::remove_file(destination) {
            Ok(()) => Ok(()),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(_) => Err("无法清除本机自动解锁凭据".into()),
        };
    }
    let temporary = directory.join(format!(".unlock-{}", uuid::Uuid::new_v4()));
    let mut file = private_file(&temporary).map_err(|_| "无法保存本机自动解锁凭据")?;
    let result = file
        .write_all(password.as_bytes())
        .and_then(|()| file.sync_all());
    drop(file);
    let result = result.and_then(|()| fs::rename(&temporary, destination));
    if result.is_err() {
        let _ = fs::remove_file(temporary);
    }
    result.map_err(|_| "无法保存本机自动解锁凭据".into())
}

fn present(path: &Path) -> io::Result<bool> {
    match fs::symlink_metadata(path) {
        Ok(_) => Ok(true),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(error) => Err(error),
    }
}

fn private_directory(path: &Path) -> io::Result<()> {
    DirBuilder::new().mode(0o700).create(path)
}

fn private_file(path: &Path) -> io::Result<File> {
    OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)
}

fn copy_objects(source: &Path, destination: &Path) -> io::Result<()> {
    if !present(source)? {
        return Ok(());
    }
    if !fs::symlink_metadata(source)?.is_dir() {
        return Err(io::ErrorKind::InvalidData.into());
    }
    private_directory(destination)?;
    for entry in fs::read_dir(source)? {
        let entry = entry?;
        if entry
            .path()
            .extension()
            .is_none_or(|extension| extension != "enc")
        {
            continue;
        }
        if !entry.file_type()?.is_file() {
            return Err(io::ErrorKind::InvalidData.into());
        }
        let mut input = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW)
            .open(entry.path())?;
        let mut output = private_file(&destination.join(entry.file_name()))?;
        io::copy(&mut input, &mut output)?;
        output.sync_all()?;
    }
    File::open(destination)?.sync_all()
}

fn publish(staging: &Path, destination: &Path) -> io::Result<()> {
    let staging = CString::new(staging.as_os_str().as_bytes())?;
    let destination = CString::new(destination.as_os_str().as_bytes())?;
    // Both paths are NUL-terminated and remain live throughout the call.
    if unsafe { libc::renamex_np(staging.as_ptr(), destination.as_ptr(), libc::RENAME_EXCL) } == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

struct Staging(PathBuf);

impl Drop for Staging {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

struct FreshRoot<'a>(Option<&'a Path>);

impl Drop for FreshRoot<'_> {
    fn drop(&mut self) {
        if let Some(root) = self.0 {
            let _ = fs::remove_dir(root);
        }
    }
}

pub(super) fn initialize(
    root: &Path,
    source: Option<&Path>,
    password: &str,
    remember: bool,
    migrate: bool,
) -> Result<(), String> {
    let destination = root.join(DIRECTORY);
    for path in [&destination, &root.join("workspace.tauri.enc")] {
        if present(path).map_err(|_| "无法检查本机工作区")? {
            return Err("本机资料已存在，请重新打开应用解锁".into());
        }
    }

    let verified = source
        .map(|source| {
            let metadata = fs::symlink_metadata(source).map_err(|_| "无法打开旧版工作区")?;
            if !metadata.is_dir() {
                return Err("旧版工作区目录无效".into());
            }
            let (workspace, _) = open(&source.join(FILE), password)?;
            let store = workspace.store.ok_or("无法打开旧版工作区")?;
            store.group_names()?;
            Ok::<_, String>((store.image, workspace.notes))
        })
        .transpose()?;

    fs::create_dir_all(root.parent().ok_or("工作区目录无效")?).map_err(|_| "无法创建工作区目录")?;
    let _fresh_root = match private_directory(root) {
        Ok(()) => FreshRoot(Some(root)),
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists && root.is_dir() => {
            FreshRoot(None)
        }
        Err(_) => return Err("无法创建工作区目录".into()),
    };
    let staging = root.join(format!(".workspace-{}", uuid::Uuid::new_v4()));
    private_directory(&staging).map_err(|_| "无法创建临时工作区")?;
    let staging = Staging(staging);
    let path = staging.0.join(FILE);
    if let (Some(source), Some((image, notes))) = (source, verified) {
        for name in ["notes-v4", "attachments"] {
            copy_objects(&source.join(name), &staging.0.join(name))
                .map_err(|_| "无法复制旧版加密文件")?;
        }
        notes
            .validate_staged_bodies(&staging.0)
            .map_err(|error| format!("旧版便签正文验证失败：{error}"))?;
        if read_image(&source.join(FILE))? != image {
            return Err("旧版工作区在导入期间已修改，请重试".into());
        }
        let mut output = private_file(&path).map_err(|_| "无法创建加密工作区副本")?;
        output
            .write_all(&image)
            .and_then(|()| output.sync_all())
            .map_err(|_| "无法保存加密工作区副本")?;
    } else {
        let archive = if migrate {
            super::keychain::archive()?
        } else {
            Archive {
                version: 1,
                entries: Default::default(),
            }
        };
        create_archive_with_entries(&path, password, &archive)?;
    }
    if remember {
        update_remembered(&staging.0, password, true)?;
    }
    File::open(&staging.0)
        .and_then(|directory| directory.sync_all())
        .map_err(|_| "无法保存工作区目录")?;
    publish(&staging.0, &destination).map_err(|error| {
        if error.kind() == io::ErrorKind::AlreadyExists {
            "本机资料已存在，请重新打开应用解锁".into()
        } else {
            "无法启用新工作区".into()
        }
    })
}
