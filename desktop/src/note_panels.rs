use std::{
    collections::BTreeSet,
    fs, io,
    io::{Read, Write},
    path::Path,
    sync::Mutex,
};

use base64::{engine::general_purpose::STANDARD, Engine};
use ring::{
    aead, digest,
    rand::{SecureRandom, SystemRandom},
};
use zeroize::Zeroizing;

use crate::vault::Workspace;

use tauri::WebviewWindow;
use tauri_plugin_dialog::DialogExt;

#[derive(serde::Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub(crate) enum NotePanel {
    Export {
        title: String,
        text: String,
    },
    Image {
        #[serde(default)]
        persist: bool,
    },
}

#[tauri::command]
pub(crate) async fn preview_note_panel(
    window: WebviewWindow,
    request: NotePanel,
    workspace: tauri::State<'_, Mutex<Workspace>>,
) -> Result<Option<String>, String> {
    if window.label() != "main" {
        return Err("文件面板仅在工作区可用。".into());
    }

    let panel = window.dialog().file().set_can_create_directories(false);
    // The SwiftUI reference opens an application-modal panel on macOS.
    #[cfg(not(target_os = "macos"))]
    let panel = panel.set_parent(&window);
    #[cfg(debug_assertions)]
    let panel = if std::env::args_os()
        .any(|arg| arg == "--note-export-preview" || arg == "--note-attachment-preview")
    {
        if let Some(directory) = std::env::var_os("POCKETSSH_NOTE_FIXTURES") {
            panel.set_directory(directory)
        } else {
            panel
        }
    } else {
        panel
    };

    let selected = match request {
        NotePanel::Export { title, text } => {
            let title: String = title
                .chars()
                .take(64)
                .map(|ch| {
                    if ch.is_control() || "/\\:*?\"<>|".contains(ch) {
                        '-'
                    } else {
                        ch
                    }
                })
                .collect();
            let title = if title.trim().is_empty() {
                "Untitled"
            } else {
                title.trim()
            };
            let destination = panel
                .set_title("导出的 Markdown 和图片均未加密。")
                .set_file_name(format!("{title}.md"))
                .blocking_save_file()
                .map(|path| path.into_path().map_err(|_| "无法访问所选文件。"))
                .transpose()?;
            let workspace = if destination.is_some() && attachment_ids(&text).next().is_some() {
                Some(workspace.lock().map_err(|_| "工作区状态不可用")?)
            } else {
                None
            };
            export_markdown(destination.as_deref(), &text, |id| {
                let (directory, key) = workspace
                    .as_ref()
                    .ok_or("工作区状态不可用")?
                    .attachment_material(id)?;
                read_attachment(&directory, id, &key)
            })?;
            return Ok(None);
        }
        NotePanel::Image { persist } => {
            let selected = panel
                .add_filter("图片", &["png", "jpg", "jpeg", "gif", "webp"])
                .blocking_pick_file();
            if persist {
                let Some(path) = selected else {
                    return Ok(None);
                };
                let path = path.into_path().map_err(|_| "无法读取所选图片。")?;
                let mut options = fs::OpenOptions::new();
                options.read(true);
                #[cfg(unix)]
                {
                    use std::os::unix::fs::OpenOptionsExt;
                    options.custom_flags(libc::O_NONBLOCK);
                }
                let file = options.open(path).map_err(|_| "无法读取所选图片。")?;
                if !file.metadata().map_err(|_| "无法读取所选图片。")?.is_file() {
                    return Err("请选择普通图片文件。".into());
                }
                let mut bytes = Zeroizing::new(Vec::new());
                file.take(MAX_IMAGE + 1)
                    .read_to_end(&mut bytes)
                    .map_err(|_| "无法读取所选图片。")?;
                return Ok(Some(insert_attachment(
                    &mut *lock_workspace(&workspace)?,
                    &bytes,
                )?));
            }
            selected
        }
    };
    Ok(selected
        .and_then(|path| path.into_path().ok())
        .and_then(|path| {
            path.file_name()
                .map(|name| name.to_string_lossy().into_owned())
        }))
}

fn lock_workspace(
    workspace: &Mutex<Workspace>,
) -> Result<std::sync::MutexGuard<'_, Workspace>, &'static str> {
    workspace.lock().map_err(|_| "工作区状态不可用")
}

#[tauri::command]
pub(crate) async fn read_note_image(
    window: WebviewWindow,
    workspace: tauri::State<'_, Mutex<Workspace>>,
    id: String,
) -> Result<String, &'static str> {
    if window.label() != "main" || !valid_attachment_id(&id) {
        return Err("附件编号无效。");
    }
    let (directory, key) = lock_workspace(&workspace)?.attachment_material(&id)?;
    let bytes = read_attachment(&directory, &id, &key)?;
    let extension = image_extension(&bytes)?;
    Ok(format!(
        "data:image/{extension};base64,{}",
        STANDARD.encode(&*bytes)
    ))
}

#[tauri::command]
pub(crate) async fn paste_note_image(
    window: WebviewWindow,
    workspace: tauri::State<'_, Mutex<Workspace>>,
    image: String,
) -> Result<String, String> {
    if window.label() != "main" || image.len() as u64 > MAX_IMAGE.div_ceil(3) * 4 {
        return Err("图片超过大小限制或来源无效。".into());
    }
    let bytes = Zeroizing::new(STANDARD.decode(image).map_err(|_| "图片编码无效。")?);
    insert_attachment(&mut *lock_workspace(&workspace)?, &bytes)
}

fn sha256_hex(bytes: &[u8]) -> String {
    digest::digest(&digest::SHA256, bytes)
        .as_ref()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

pub(crate) fn insert_attachment(workspace: &mut Workspace, bytes: &[u8]) -> Result<String, String> {
    const WRITE_ERROR: &str = "无法保存图片附件。";
    if bytes.len() as u64 > MAX_IMAGE {
        return Err("图片超过 16 MiB。".into());
    }
    image_extension(bytes)?;
    let directory = workspace.attachment_directory()?;
    let digest = sha256_hex(bytes);
    if let Some(id) = workspace
        .indexed_attachment(&digest)
        .filter(|id| valid_attachment_id(id))
    {
        if let Ok((directory, key)) = workspace.attachment_material(&id) {
            if read_attachment(&directory, &id, &key).is_ok_and(|image| image.as_slice() == bytes) {
                return Ok(id);
            }
        }
    }
    let random = SystemRandom::new();
    let mut key = Zeroizing::new([0u8; 32]);
    let mut nonce = [0u8; 12];
    random.fill(&mut *key).map_err(|_| WRITE_ERROR)?;
    random.fill(&mut nonce).map_err(|_| WRITE_ERROR)?;
    let cipher = aead::UnboundKey::new(&aead::AES_256_GCM, &*key).map_err(|_| WRITE_ERROR)?;
    let mut encrypted = Zeroizing::new(bytes.to_vec());
    aead::LessSafeKey::new(cipher)
        .seal_in_place_append_tag(
            aead::Nonce::assume_unique_for_key(nonce),
            aead::Aad::empty(),
            &mut *encrypted,
        )
        .map_err(|_| WRITE_ERROR)?;
    let sealed = [nonce.as_slice(), &encrypted].concat();
    let id = sha256_hex(&sealed);
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    match builder.create(&directory) {
        Ok(()) => (),
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => (),
        Err(_) => return Err(WRITE_ERROR.into()),
    }
    if !fs::symlink_metadata(&directory)
        .map_err(|_| WRITE_ERROR)?
        .is_dir()
    {
        return Err(WRITE_ERROR.into());
    }
    let path = directory.join(format!("{id}.enc"));
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(&path).map_err(|_| WRITE_ERROR)?;
    let written = file.write_all(&sealed).and_then(|()| file.sync_all());
    drop(file);
    let result = written
        .map_err(|_| WRITE_ERROR.into())
        .and_then(|()| workspace.store_attachment_key(&id, &digest, &*key));
    if result.is_err() {
        let _ = fs::remove_file(path);
    }
    result.map(|()| id)
}

fn valid_attachment_id(id: &str) -> bool {
    id.len() == 64
        && id
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

const ATTACHMENT_SCHEME: &str = "attachment://";
const MAX_IMAGE: u64 = 16 * 1024 * 1024;
const MAX_SEALED_IMAGE: u64 = MAX_IMAGE + 28;

pub(crate) fn attachment_ids(text: &str) -> impl Iterator<Item = &str> {
    text.match_indices(ATTACHMENT_SCHEME)
        .filter_map(|(start, scheme)| {
            let suffix = &text[start + scheme.len()..];
            suffix.get(..64).filter(|id| valid_attachment_id(id))
        })
}

pub(crate) fn read_sealed_attachment(
    directory: &Path,
    id: &str,
) -> Result<Zeroizing<Vec<u8>>, &'static str> {
    const INVALID: &str = "附件缺失或损坏。仅可导出已缓存到当前工作区的附件。";
    if !valid_attachment_id(id) || !fs::symlink_metadata(directory)
        .map_err(|_| INVALID)?
        .is_dir()
    {
        return Err(INVALID);
    }
    let path = directory.join(format!("{id}.enc"));
    if !fs::symlink_metadata(&path).map_err(|_| INVALID)?.is_file() {
        return Err(INVALID);
    }
    let mut options = fs::OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    }
    let file = options.open(path).map_err(|_| INVALID)?;
    if !file.metadata().map_err(|_| INVALID)?.is_file() {
        return Err(INVALID);
    }
    let mut sealed = Zeroizing::new(Vec::new());
    file.take(MAX_SEALED_IMAGE + 1)
        .read_to_end(&mut sealed)
        .map_err(|_| INVALID)?;
    if sealed.len() < 28 || sealed.len() as u64 > MAX_SEALED_IMAGE {
        return Err(INVALID);
    }
    if sha256_hex(&sealed) != id {
        return Err(INVALID);
    }
    Ok(sealed)
}

pub(crate) fn read_attachment(
    directory: &Path,
    id: &str,
    secret: &[u8],
) -> Result<Zeroizing<Vec<u8>>, &'static str> {
    let sealed = read_sealed_attachment(directory, id)?;
    open_sealed_attachment(sealed, id, secret)
}

pub(crate) fn open_sealed_attachment(
    mut sealed: Zeroizing<Vec<u8>>,
    id: &str,
    secret: &[u8],
) -> Result<Zeroizing<Vec<u8>>, &'static str> {
    const INVALID: &str = "附件缺失或损坏。";
    if !valid_attachment_id(id) || sealed.len() < 28 || sealed.len() as u64 > MAX_SEALED_IMAGE
        || sha256_hex(&sealed) != id
    {
        return Err(INVALID);
    }
    // CryptoKit's combined representation is nonce, ciphertext, then tag.
    let key = aead::UnboundKey::new(&aead::AES_256_GCM, secret).map_err(|_| INVALID)?;
    let (nonce, encrypted) = sealed.split_at_mut(12);
    let nonce = aead::Nonce::try_assume_unique_for_key(nonce).map_err(|_| INVALID)?;
    let clear = aead::LessSafeKey::new(key)
        .open_in_place(nonce, aead::Aad::empty(), encrypted)
        .map_err(|_| INVALID)?;
    Ok(Zeroizing::new(clear.to_vec()))
}

fn image_extension(bytes: &[u8]) -> Result<&'static str, &'static str> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Ok("png")
    } else if bytes.starts_with(b"\xff\xd8\xff") {
        Ok("jpeg")
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Ok("gif")
    } else if bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WEBP") {
        Ok("webp")
    } else {
        Err("附件图片格式无效。")
    }
}

fn export_markdown(
    destination: Option<&Path>,
    text: &str,
    mut read: impl FnMut(&str) -> Result<Zeroizing<Vec<u8>>, &'static str>,
) -> Result<(), &'static str> {
    const WRITE_ERROR: &str = "无法写入所选 Markdown 文件或附件。";
    let Some(destination) = destination else {
        return Ok(());
    };
    let ids: BTreeSet<_> = attachment_ids(text).collect();
    if ids.is_empty() {
        return save_markdown(Some(destination), text).map_err(|_| WRITE_ERROR);
    }
    let directory = destination.parent().ok_or(WRITE_ERROR)?;
    let suffix = uuid::Uuid::new_v4().to_string();
    let folder_name = format!("assets-{}", &suffix[..8]);
    let folder = directory.join(&folder_name);
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder.create(&folder).map_err(|_| WRITE_ERROR)?;
    let result = (|| {
        let mut output = text.to_owned();
        for id in ids {
            let bytes = read(id)?;
            let filename = format!("{id}.{}", image_extension(&bytes)?);
            let mut file = fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(folder.join(&filename))
                .map_err(|_| WRITE_ERROR)?;
            file.write_all(&bytes)
                .and_then(|()| file.sync_all())
                .map_err(|_| WRITE_ERROR)?;
            output = output.replace(
                &format!("{ATTACHMENT_SCHEME}{id}"),
                &format!("{folder_name}/{filename}"),
            );
        }
        save_markdown(Some(destination), &output).map_err(|_| WRITE_ERROR)
    })();
    if result.is_err() && fs::remove_dir_all(folder).is_err() {
        return Err("导出失败，无法清理本次创建的附件目录。");
    }
    result
}

fn save_markdown(destination: Option<&Path>, text: &str) -> io::Result<()> {
    let Some(destination) = destination else {
        return Ok(());
    };
    let directory = destination.parent().ok_or(io::ErrorKind::InvalidInput)?;
    let temporary = directory.join(format!(".pocketssh-note-{}.tmp", uuid::Uuid::new_v4()));
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(&temporary)?;
    let written = file
        .write_all(text.as_bytes())
        .and_then(|()| file.sync_all());
    drop(file);
    let result = written.and_then(|()| fs::rename(&temporary, destination));
    if result.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_current_markdown_and_only_replaces_the_selected_file() {
        let directory = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        fs::create_dir(&directory).unwrap();
        let destination = directory.join("便签.md");

        save_markdown(None, "# 取消").unwrap();
        assert_eq!(fs::read_dir(&directory).unwrap().count(), 0);
        export_markdown(
            Some(&destination),
            "# 草稿\nattachment:// 说明\n",
            |_| panic!("plain text is not an attachment"),
        )
        .unwrap();
        assert_eq!(
            fs::read_to_string(&destination).unwrap(),
            "# 草稿\nattachment:// 说明\n"
        );
        save_markdown(None, "# 取消覆盖").unwrap();
        assert_eq!(
            fs::read_to_string(&destination).unwrap(),
            "# 草稿\nattachment:// 说明\n"
        );
        save_markdown(Some(&destination), "# 更新\r\n").unwrap();
        assert_eq!(fs::read(&destination).unwrap(), "# 更新\r\n".as_bytes());
        assert_eq!(fs::read_dir(&directory).unwrap().count(), 1);
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn exports_swift_combined_image_and_preserves_existing_output_on_failure() {
        use ring::rand::{SecureRandom, SystemRandom};
        let directory = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        let cache = directory.join("attachments");
        fs::create_dir_all(&cache).unwrap();
        let destination = directory.join("便签.md");
        use base64::{engine::general_purpose::STANDARD, Engine};
        let png = STANDARD.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jXioAAAAASUVORK5CYII=").unwrap();
        let random = SystemRandom::new();
        let mut secret = Zeroizing::new([0u8; 32]);
        let mut nonce = [0u8; 12];
        random.fill(&mut *secret).unwrap();
        random.fill(&mut nonce).unwrap();
        let key =
            aead::LessSafeKey::new(aead::UnboundKey::new(&aead::AES_256_GCM, &*secret).unwrap());
        let mut ciphertext = png.clone();
        key.seal_in_place_append_tag(
            aead::Nonce::assume_unique_for_key(nonce),
            aead::Aad::empty(),
            &mut ciphertext,
        )
        .unwrap();
        let sealed = [nonce.as_slice(), &ciphertext].concat();
        let id: String = digest::digest(&digest::SHA256, &sealed)
            .as_ref()
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect();
        fs::write(cache.join(format!("{id}.enc")), sealed).unwrap();
        let text = format!("![图](attachment://{id})\n![重复](attachment://{id})");
        fs::write(&destination, "existing").unwrap();
        export_markdown(None, &text, |_| {
            panic!("cancelled export read an attachment")
        })
        .unwrap();
        assert_eq!(fs::read_to_string(&destination).unwrap(), "existing");

        let missing = "f".repeat(64);
        let invalid = format!("{text}\n![missing](attachment://{missing})");
        let read = |id: &str| read_attachment(&cache, id, &*secret);
        assert!(export_markdown(Some(&destination), &invalid, read).is_err());
        assert_eq!(fs::read_to_string(&destination).unwrap(), "existing");
        assert_eq!(fs::read_dir(&directory).unwrap().count(), 2);

        export_markdown(Some(&destination), &text, read).unwrap();
        let markdown = fs::read_to_string(&destination).unwrap();
        let relative = markdown
            .lines()
            .next()
            .unwrap()
            .split_once('(')
            .unwrap()
            .1
            .trim_end_matches(')');
        assert!(relative.starts_with("assets-"));
        assert_eq!(markdown.matches(relative).count(), 2);
        assert_eq!(fs::read(directory.join(relative)).unwrap(), png);
        let output_dir = directory.join(relative).parent().unwrap().to_owned();
        assert_eq!(fs::read_dir(output_dir).unwrap().count(), 1);

        let blocked = directory.join("blocked.md");
        fs::create_dir(&blocked).unwrap();
        fs::write(blocked.join("existing"), "preserved").unwrap();
        let count = fs::read_dir(&directory).unwrap().count();
        assert!(export_markdown(Some(&blocked), &text, read).is_err());
        assert_eq!(fs::read_dir(&directory).unwrap().count(), count);
        assert_eq!(
            fs::read_to_string(blocked.join("existing")).unwrap(),
            "preserved"
        );
        assert_eq!(fs::read_to_string(&destination).unwrap(), markdown);
        fs::remove_dir_all(directory).unwrap();
    }
}
