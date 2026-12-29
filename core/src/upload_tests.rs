use super::*;
use russh::{
    server::{self, Auth, ChannelOpenHandle, Server as _},
    Channel, ChannelId,
};

#[derive(Default)]
struct Server {
    channels: HashMap<ChannelId, Channel<server::Msg>>,
}
impl server::Server for Server {
    type Handler = Self;
    fn new_client(&mut self, _: Option<std::net::SocketAddr>) -> Self {
        Self::default()
    }
}
impl server::Handler for Server {
    type Error = russh::Error;
    async fn auth_publickey(
        &mut self,
        _: &str,
        _: server::VerifiedPublicKey<'_>,
    ) -> Result<Auth, Self::Error> {
        Ok(Auth::Accept)
    }
    async fn channel_open_session(
        &mut self,
        channel: Channel<server::Msg>,
        reply: ChannelOpenHandle,
        _: &mut server::Session,
    ) -> Result<(), Self::Error> {
        self.channels.insert(channel.id(), channel);
        reply.accept().await;
        Ok(())
    }
    async fn pty_request(
        &mut self,
        id: ChannelId,
        _: &str,
        _: u32,
        _: u32,
        _: u32,
        _: u32,
        _: &[(russh::Pty, u32)],
        session: &mut server::Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(id)?;
        Ok(())
    }
    async fn shell_request(
        &mut self,
        id: ChannelId,
        session: &mut server::Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(id)?;
        Ok(())
    }
    async fn subsystem_request(
        &mut self,
        id: ChannelId,
        name: &str,
        session: &mut server::Session,
    ) -> Result<(), Self::Error> {
        assert_eq!(name, "sftp");
        session.channel_success(id)?;
        let channel = self.channels.remove(&id).unwrap();
        tokio::spawn(async move {
            let mut child = tokio::process::Command::new("/usr/libexec/sftp-server")
                .stdin(std::process::Stdio::piped())
                .stdout(std::process::Stdio::piped())
                .kill_on_drop(true)
                .spawn()
                .unwrap();
            let mut input = child.stdin.take().unwrap();
            let mut output = child.stdout.take().unwrap();
            let (mut reader, mut writer) = tokio::io::split(channel.into_stream());
            tokio::select! {
                _=tokio::io::copy(&mut reader,&mut input)=>{},
                _=tokio::io::copy(&mut output,&mut writer)=>{},
            }
        });
        Ok(())
    }
}
#[test]
fn actual_sftp_upload_overwrite_cancel_and_disconnect() {
    use russh::keys::{Algorithm, PrivateKey};
    let hostkey = PrivateKey::random(&mut rand10::rng(), Algorithm::Ed25519).unwrap();
    let clientkey = PrivateKey::random(&mut rand10::rng(), Algorithm::Ed25519).unwrap();
    let fingerprint = hostkey
        .public_key()
        .fingerprint(HashAlg::Sha256)
        .to_string();
    let listener = runtime()
        .block_on(tokio::net::TcpListener::bind("127.0.0.1:0"))
        .unwrap();
    let port = listener.local_addr().unwrap().port();
    let task = runtime().spawn(async move {
        Server::default()
            .run_on_socket(
                Arc::new(server::Config {
                    keys: vec![hostkey],
                    ..Default::default()
                }),
                &listener,
            )
            .await
            .unwrap();
    });
    let id = start(Connect {
        address: "127.0.0.1".into(),
        user: "test".into(),
        port,
        password: String::new(),
        pem: clientkey
            .to_openssh(russh::keys::ssh_key::LineEnding::LF)
            .unwrap()
            .to_string(),
        passphrase: String::new(),
        trusted: fingerprint,
        rows: 24,
        cols: 80,
    })
    .unwrap()["id"]
        .as_u64()
        .unwrap();
    let deadline = std::time::Instant::now() + Duration::from_secs(10);
    while frame(id, 0).unwrap()["status"] != "已连接" {
        assert!(std::time::Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(10));
    }
    let root = std::env::temp_dir().join(format!("pocketssh-upload-{:x}", rand::random::<u64>()));
    let local = root.join("local");
    let remote = root.join("remote");
    std::fs::create_dir_all(&local).unwrap();
    std::fs::create_dir_all(&remote).unwrap();
    let dir = remote.to_str().unwrap();
    let file = local.join("中文 空格 ' $ 文件.bin");
    let bytes: Vec<u8> = (0..2 * 1024 * 1024).map(|i| (i % 251) as u8).collect();
    std::fs::write(&file, &bytes).unwrap();
    assert_eq!(
        upload_check(id, dir, file.file_name().unwrap().to_str().unwrap()).unwrap()["exists"],
        false
    );
    upload_file(id, file.to_str().unwrap(), dir, false).unwrap();
    assert_eq!(
        std::fs::read(remote.join(file.file_name().unwrap())).unwrap(),
        bytes
    );
    assert_eq!(
        upload_check(id, dir, file.file_name().unwrap().to_str().unwrap()).unwrap()["exists"],
        true
    );
    let list = sftp_list(id, dir).unwrap();
    assert_eq!(
        list["entries"][0]["name"],
        file.file_name().unwrap().to_str().unwrap()
    );
    let saved = local.join("saved.bin");
    let source = remote.join(file.file_name().unwrap());
    let get = |replace| {
        download_file(
            id,
            source.to_str().unwrap(),
            saved.to_str().unwrap(),
            replace,
        )
    };
    get(false).unwrap();
    assert_eq!(std::fs::read(&saved).unwrap(), bytes);
    std::fs::write(&saved, b"keep").unwrap();
    assert!(get(false).is_err());
    assert_eq!(std::fs::read(&saved).unwrap(), b"keep");
    get(true).unwrap();
    assert_eq!(std::fs::read(&saved).unwrap(), bytes);
    std::fs::write(&file, b"replacement").unwrap();
    assert!(upload_file(id, file.to_str().unwrap(), dir, false).is_err());
    assert_eq!(
        std::fs::read(remote.join(file.file_name().unwrap())).unwrap(),
        bytes
    );
    upload_file(id, file.to_str().unwrap(), dir, true).unwrap();
    assert_eq!(
        std::fs::read(remote.join(file.file_name().unwrap())).unwrap(),
        b"replacement"
    );
    let empty = local.join("empty");
    std::fs::write(&empty, []).unwrap();
    upload_file(id, empty.to_str().unwrap(), dir, false).unwrap();
    assert_eq!(std::fs::metadata(remote.join("empty")).unwrap().len(), 0);
    assert!(upload_check(id, "/nonexistent-pocketssh-directory", "").is_err());
    assert!(upload_file(id, local.to_str().unwrap(), dir, false).is_err());
    assert!(upload_file(id, empty.to_str().unwrap(), "/System", false).is_err());
    let big = local.join("large.bin");
    std::fs::File::create(&big)
        .unwrap()
        .set_len(64 * 1024 * 1024)
        .unwrap();
    let large_remote = remote.join("remote-large.bin");
    std::fs::File::create(&large_remote)
        .unwrap()
        .set_len(64 * 1024 * 1024)
        .unwrap();
    let destination = saved.clone();
    let download = std::thread::spawn(move || {
        download_file(
            id,
            large_remote.to_str().unwrap(),
            destination.to_str().unwrap(),
            true,
        )
    });
    let deadline = std::time::Instant::now() + Duration::from_secs(10);
    loop {
        let state = transfer_status(id, false).unwrap();
        if state["busy"] == true && state["sent"].as_u64().unwrap() > 0 {
            break;
        }
        assert!(std::time::Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(5));
    }
    transfer_status(id, true).unwrap();
    assert!(download.join().unwrap().unwrap_err().contains("取消"));
    assert_eq!(std::fs::read(&saved).unwrap(), bytes);
    assert!(!std::fs::read_dir(&local).unwrap().any(|e| e
        .unwrap()
        .file_name()
        .to_string_lossy()
        .ends_with(".part")));
    // Reset progress before polling the next transfer.
    download_file(
        id,
        remote.join("empty").to_str().unwrap(),
        local.join("saved-empty").to_str().unwrap(),
        false,
    )
    .unwrap();
    let bigpath = big.to_str().unwrap().to_string();
    let destination = dir.to_string();
    let upload = std::thread::spawn(move || upload_file(id, &bigpath, &destination, false));
    let deadline = std::time::Instant::now() + Duration::from_secs(10);
    while transfer_status(id, false).unwrap()["sent"]
        .as_u64()
        .unwrap()
        == 0
    {
        assert!(std::time::Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(5));
    }
    transfer_status(id, true).unwrap();
    assert!(upload.join().unwrap().unwrap_err().contains("取消"));
    assert!(!remote.join("large.bin").exists());
    assert!(std::fs::read_dir(&remote).unwrap().all(|e| !e
        .unwrap()
        .file_name()
        .to_string_lossy()
        .ends_with(".part")));
    // The terminal remains connected after success and cancellation.
    assert_eq!(frame(id, 0).unwrap()["status"], "已连接");
    let bigpath = big.to_str().unwrap().to_string();
    let destination = dir.to_string();
    let interrupted = std::thread::spawn(move || upload_file(id, &bigpath, &destination, false));
    let deadline = std::time::Instant::now() + Duration::from_secs(10);
    while transfer_status(id, false).unwrap()["sent"]
        .as_u64()
        .unwrap()
        == 0
        || !transfer_status(id, false).unwrap()["busy"]
            .as_bool()
            .unwrap()
    {
        assert!(std::time::Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(5));
    }
    close(id);
    assert!(interrupted.join().unwrap().is_err());
    assert!(!remote.join("large.bin").exists());
    assert!(upload_file(id, file.to_str().unwrap(), dir, false).is_err());
    task.abort();
    std::fs::remove_dir_all(root).unwrap();
}
