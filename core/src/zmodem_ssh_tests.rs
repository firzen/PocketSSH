use super::*;
use russh::{
    keys::{Algorithm, PrivateKey},
    server::{self, Auth, ChannelOpenHandle, Server as _},
    Channel, ChannelId,
};

#[derive(Clone)]
struct Server {
    directory: std::path::PathBuf,
    channels: Arc<Mutex<HashMap<ChannelId, Channel<server::Msg>>>>,
}
impl server::Server for Server {
    type Handler = Self;
    fn new_client(&mut self, _: Option<std::net::SocketAddr>) -> Self {
        Self {
            directory: self.directory.clone(),
            channels: Default::default(),
        }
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
        self.channels.lock().unwrap().insert(channel.id(), channel);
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
        let channel = self.channels.lock().unwrap().remove(&id).unwrap();
        let directory = self.directory.clone();
        tokio::spawn(async move {
            // A real PTY preserves lrzsz's terminal-mode and closing-handshake behavior.
            let script = r#"
import os, pty, select, signal
pid, master = pty.fork()
if pid == 0:
    os.environ['PS1'] = 'ready$ '
    os.environ['PATH'] = '/usr/local/bin:/opt/homebrew/bin:' + os.environ.get('PATH', '')
    os.execvp('bash', ['bash', '--noprofile', '--norc', '-i'])
try:
    while True:
        ready, _, _ = select.select([0, master], [], [])
        for fd in ready:
            data = os.read(fd, 65536)
            if not data: raise EOFError()
            destination = master if fd == 0 else 1
            while data:
                count = os.write(destination, data)
                data = data[count:]
except (EOFError, OSError):
    pass
finally:
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
"#;
            let mut child = tokio::process::Command::new("python3")
                .args(["-u", "-c", script])
                .current_dir(directory)
                .stdin(std::process::Stdio::piped())
                .stdout(std::process::Stdio::piped())
                .stderr(std::process::Stdio::null())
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
fn until(id: u64, condition: impl Fn(&Value) -> bool) -> Value {
    let deadline = std::time::Instant::now() + Duration::from_secs(20);
    loop {
        let result = frame(id, 0).unwrap();
        if condition(&result) {
            return result;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "timed out: status={}, zmodem={}, terminal={}",
            result["status"],
            result["zmodem"],
            result["text"]
        );
        std::thread::sleep(Duration::from_millis(10));
    }
}
#[test]
#[ignore = "requires lrzsz on PATH"]
fn zmodem_over_ssh_then_terminal_input() {
    let root =
        std::env::temp_dir().join(format!("pocketssh-zmodem-ssh-{:x}", rand::random::<u64>()));
    let local = root.join("local");
    let remote = root.join("remote");
    let downloads = root.join("downloads");
    for dir in [&local, &remote, &downloads] {
        std::fs::create_dir_all(dir).unwrap();
    }
    let data: Vec<u8> = (0..1_000_000).map(|i| (i % 256) as u8).collect();
    let source = local.join("中文 @.bin");
    std::fs::write(&source, &data).unwrap();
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
    let server = Server {
        directory: remote.clone(),
        channels: Default::default(),
    };
    let task = runtime().spawn(async move {
        let mut server = server;
        server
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
        port,
        user: "test".into(),
        password: String::new(),
        pem: clientkey
            .to_openssh(russh::keys::ssh_key::LineEnding::LF)
            .unwrap()
            .to_string(),
        passphrase: String::new(),
        trusted: fingerprint,
        report_directory: false,
        rows: 24,
        cols: 80,
    })
    .unwrap()["id"]
        .as_u64()
        .unwrap();
    until(id, |f| f["text"].as_str().unwrap_or("").contains("ready$"));
    for (iteration, command) in ["rz\r", "sz '中文 @.bin'\r"].into_iter().enumerate() {
        send(id, command, false, false).unwrap();
        let f = until(id, |f| f["zmodem"]["phase"] == "choose");
        zmodem(id,&json!({"action":"start","serial":f["zmodem"]["serial"],"files":[source],"directory":downloads})).unwrap();
        until(id, |f| {
            f["zmodem"]["phase"] == "done" || f["zmodem"]["phase"] == "error"
        });
        let f = frame(id, 0).unwrap();
        assert_eq!(f["zmodem"]["phase"], "done", "{f}");
        let marker = format!("terminal-{iteration}-works");
        send(
            id,
            &format!("printf 'terminal-%s-works\\n' {iteration}\r"),
            false,
            false,
        )
        .unwrap();
        let f = until(id, |f| f["text"].as_str().unwrap_or("").contains(&marker));
        assert!(
            !f["text"].as_str().unwrap_or("").contains("OO"),
            "protocol trailer leaked: {}",
            f["text"]
        );
    }
    assert_eq!(std::fs::read(remote.join("中文 @.bin")).unwrap(), data);
    assert_eq!(std::fs::read(downloads.join("中文 @.bin")).unwrap(), data);
    // Cancel with data in flight, then execute a command in the same PTY.
    let mut large = std::fs::File::create(remote.join("中文 @.bin")).unwrap();
    use std::io::Write;
    for _ in 0..24 {
        large.write_all(&data).unwrap();
    }
    drop(large);
    send(id, "sz '中文 @.bin'\r", false, false).unwrap();
    let f = until(id, |f| f["zmodem"]["phase"] == "choose");
    let serial = f["zmodem"]["serial"].clone();
    zmodem(
        id,
        &json!({"action":"start","serial":serial,"directory":downloads}),
    )
    .unwrap();
    until(id, |f| {
        f["zmodem"]["phase"] == "active" && f["zmodem"]["bytes"].as_u64().unwrap_or(0) > 0
    });
    zmodem(id, &json!({"action":"cancel","serial":serial})).unwrap();
    until(id, |f| f["zmodem"]["phase"] == "error");
    until(id, |f| {
        f["text"].as_str().unwrap_or("").ends_with("ready$ ")
    });
    send(id, "printf 'cancel-%s-works\\n' terminal\r", false, false).unwrap();
    let cancelled = until(id, |f| {
        f["text"]
            .as_str()
            .unwrap_or("")
            .contains("cancel-terminal-works")
    });
    assert!(
        !cancelled["text"]
            .as_str()
            .unwrap_or("")
            .contains("ABCDEFGHIJKLMNOPQRSTUVWXYZ"),
        "binary data leaked after cancellation: {}",
        cancelled["text"]
    );
    assert_eq!(std::fs::read_dir(&downloads).unwrap().count(), 1);
    close(id);
    task.abort();
    std::fs::remove_dir_all(root).unwrap();
}
