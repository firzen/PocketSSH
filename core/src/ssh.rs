use russh::{
    client,
    keys::{decode_secret_key, HashAlg, PrivateKeyWithHashAlg, PublicKeyOrCertificate},
    ChannelMsg,
};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex, OnceLock,
    },
    time::Duration,
};
use tokio::{
    sync::{mpsc, oneshot},
    task::JoinHandle,
};
use zeroize::Zeroizing;

fn runtime() -> &'static tokio::runtime::Runtime {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .expect("SSH runtime")
    })
}
fn sessions() -> &'static Mutex<HashMap<u64, Session>> {
    static ALL: OnceLock<Mutex<HashMap<u64, Session>>> = OnceLock::new();
    ALL.get_or_init(Default::default)
}
struct Session {
    state: Arc<Mutex<State>>,
    input: mpsc::Sender<Command>,
    task: JoinHandle<()>,
}
struct State {
    parser: vt100::Parser<Replies>,
    status: String,
    fingerprint: Option<String>,
    trust: Option<oneshot::Sender<bool>>,
    revision: u64,
}
#[derive(Default)]
struct Replies(Vec<u8>);
impl vt100::Callbacks for Replies {
    fn unhandled_csi(
        &mut self,
        screen: &mut vt100::Screen,
        i1: Option<u8>,
        _: Option<u8>,
        params: &[&[u16]],
        c: char,
    ) {
        let first = params.first().and_then(|p| p.first()).copied().unwrap_or(0);
        let response = match (c, first) {
            ('n', 5) => "\x1b[0n".to_string(),
            ('n', 6) => {
                let (r, col) = screen.cursor_position();
                format!(
                    "\x1b[{}{};{}R",
                    if i1 == Some(b'?') { "?" } else { "" },
                    r + 1,
                    col + 1
                )
            }
            ('c', 0) => {
                if i1 == Some(b'>') {
                    "\x1b[>0;1;0c".into()
                } else {
                    "\x1b[?1;2c".into()
                }
            }
            ('t', 18) => {
                let (rows, cols) = screen.size();
                format!("\x1b[8;{rows};{cols}t")
            }
            _ => String::new(),
        };
        if self.0.len() + response.len() < 16384 {
            self.0.extend_from_slice(response.as_bytes());
        }
    }
}
enum Command {
    Input(Vec<u8>),
    Resize(u16, u16),
}
#[derive(Deserialize)]
pub struct Connect {
    pub address: String,
    pub user: String,
    pub port: u16,
    #[serde(default)]
    pub password: String,
    #[serde(default)]
    pub pem: String,
    #[serde(default)]
    pub passphrase: String,
    #[serde(default)]
    pub trusted: String,
    #[serde(default = "rows")]
    pub rows: u16,
    #[serde(default = "cols")]
    pub cols: u16,
}
fn rows() -> u16 {
    24
}
fn cols() -> u16 {
    80
}
struct Handler {
    state: Arc<Mutex<State>>,
    expected: String,
}
impl client::Handler for Handler {
    type Error = russh::Error;
    async fn check_server_key(
        &mut self,
        key: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        // Certificate authorities are not silently trusted; trust is the actual key hash.
        let fingerprint = key.public_key().fingerprint(HashAlg::Sha256).to_string();
        if !self.expected.is_empty() {
            let mut state = self.state.lock().unwrap();
            state.fingerprint = Some(fingerprint.clone());
            if self.expected != fingerprint {
                state.status = "主机指纹已变化，连接已阻止".into();
                state.revision += 1;
                return Ok(false);
            }
            return Ok(true);
        }
        let (tx, rx) = oneshot::channel();
        {
            let mut s = self.state.lock().unwrap();
            s.fingerprint = Some(fingerprint);
            s.status = "等待验证主机指纹".into();
            s.trust = Some(tx);
            s.revision += 1;
        }
        Ok(tokio::time::timeout(Duration::from_secs(120), rx)
            .await
            .ok()
            .and_then(Result::ok)
            .unwrap_or(false))
    }
}
fn status(state: &Arc<Mutex<State>>, text: &str) {
    let mut s = state.lock().unwrap();
    s.status = text.into();
    s.revision += 1;
}
async fn request_reply(
    channel: &mut russh::Channel<client::Msg>,
    state: &Arc<Mutex<State>>,
) -> Result<(), &'static str> {
    tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            match channel.wait().await {
                Some(ChannelMsg::Success) => return Ok(()),
                Some(ChannelMsg::Failure)
                | Some(ChannelMsg::Close)
                | Some(ChannelMsg::Eof)
                | None => return Err("服务器拒绝终端请求"),
                Some(ChannelMsg::Data { data }) | Some(ChannelMsg::ExtendedData { data, .. }) => {
                    let mut s = state.lock().unwrap();
                    s.parser.process(&data);
                    s.revision += 1;
                }
                _ => {}
            }
        }
    })
    .await
    .map_err(|_| "终端请求超时")?
}
pub fn start(mut config: Connect) -> Result<Value, String> {
    if config.address.trim().is_empty() || config.user.trim().is_empty() || config.port == 0 {
        return Err("请输入主机、用户名和有效端口".into());
    }
    config.rows = config.rows.clamp(2, 120);
    config.cols = config.cols.clamp(10, 300);
    if config.pem.len() > 1024 * 1024 {
        return Err("私钥不能超过 1 MiB".into());
    }
    let password = Zeroizing::new(std::mem::take(&mut config.password));
    let pem = Zeroizing::new(std::mem::take(&mut config.pem));
    let passphrase = Zeroizing::new(std::mem::take(&mut config.passphrase));
    let state = Arc::new(Mutex::new(State {
        parser: vt100::Parser::new_with_callbacks(
            config.rows,
            config.cols,
            5000,
            Replies::default(),
        ),
        status: "连接中".into(),
        fingerprint: None,
        trust: None,
        revision: 1,
    }));
    let (tx, mut rx) = mpsc::channel(128);
    let worker = state.clone();
    let task=runtime().spawn(async move{
  let run=async {
   let handler=Handler{state:worker.clone(),expected:config.trusted};
   let socket=tokio::time::timeout(Duration::from_secs(20),tokio::net::TcpStream::connect((config.address.as_str(),config.port))).await.map_err(|_|"连接超时")?.map_err(|_|"无法连接 SSH 主机")?;
   let options=Arc::new(client::Config{keepalive_interval:Some(Duration::from_secs(30)),keepalive_max:3,..Default::default()});
   // Trust confirmation has its own 120s limit. Never authenticate before it.
   let mut connection=tokio::time::timeout(Duration::from_secs(150),client::connect_stream(options,socket,handler)).await.map_err(|_|"SSH 握手超时")?.map_err(|_|"SSH 握手失败或指纹未获信任")?;
   status(&worker,"认证中");
   let auth=async {
    if pem.is_empty(){connection.authenticate_password(&config.user,&*password).await.map_err(|_|"密码认证失败")}
    else{let key=decode_secret_key(&pem,if passphrase.is_empty(){None}else{Some(passphrase.as_str())}).map_err(|_|"私钥格式、口令不正确或算法不受支持")?;
     let hash=connection.best_supported_rsa_hash().await.map_err(|_|"无法协商公钥算法")?.flatten();
     connection.authenticate_publickey(&config.user,PrivateKeyWithHashAlg::new(Arc::new(key),hash)).await.map_err(|_|"私钥认证失败")}
   };
   if !tokio::time::timeout(Duration::from_secs(30),auth).await.map_err(|_|"认证超时")??.success(){return Err("认证被拒绝");}
   drop(password);drop(pem);drop(passphrase);
   let mut channel=connection.channel_open_session().await.map_err(|_|"无法创建终端通道")?;
   channel.request_pty(true,"xterm-256color",config.cols as u32,config.rows as u32,0,0,&[]).await.map_err(|_|"PTY 请求失败")?;
   // Wait for explicit request replies so shell refusal is not shown as connected.
   request_reply(&mut channel,&worker).await?;
   channel.request_shell(true).await.map_err(|_|"Shell 请求失败")?;
   request_reply(&mut channel,&worker).await?;
   status(&worker,"已连接");
   loop{tokio::select!{
    command=rx.recv()=>match command{
      Some(Command::Input(data))=>channel.data(&data[..]).await.map_err(|_|"发送失败")?,
      Some(Command::Resize(rows,cols))=>{channel.window_change(cols as u32,rows as u32,0,0).await.map_err(|_|"调整终端失败")?;let mut s=worker.lock().unwrap();s.parser.screen_mut().set_size(rows,cols);s.revision+=1;},
      None=>break,
    },
    message=channel.wait()=>match message{
     Some(ChannelMsg::Data{data})|Some(ChannelMsg::ExtendedData{data,..})=>{
      let reply={let mut s=worker.lock().unwrap();s.parser.process(&data);s.revision+=1;std::mem::take(&mut s.parser.callbacks_mut().0)};
      if !reply.is_empty(){channel.data(&reply[..]).await.map_err(|_|"终端响应失败")?;}
     },
     Some(ChannelMsg::ExitStatus{..})|Some(ChannelMsg::Close)|Some(ChannelMsg::Eof)|None=>break,
     _=>{}
    }
   }}
   let _=connection.disconnect(russh::Disconnect::ByApplication,"", "").await;
   Ok::<(),&str>(())
  }.await;
  let mut s=worker.lock().unwrap();
  // Keep the specific changed-key warning rather than masking it with handshake failure.
  if !s.status.contains("指纹已变化"){s.status=run.err().unwrap_or("已断开").into();}
  s.trust=None;s.revision+=1;
 });
    static NEXT: AtomicU64 = AtomicU64::new(1);
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    sessions().lock().unwrap().insert(
        id,
        Session {
            state,
            input: tx,
            task,
        },
    );
    Ok(json!({"id":id}))
}
fn rgb(color: vt100::Color, default: u32) -> u32 {
    match color {
        vt100::Color::Default => default,
        vt100::Color::Rgb(r, g, b) => ((r as u32) << 16) | ((g as u32) << 8) | b as u32,
        vt100::Color::Idx(i) => {
            const COLORS: [u32; 16] = [
                0x12151c, 0xcd3131, 0x0dbc79, 0xe5e510, 0x2472c8, 0xbc3fbc, 0x11a8cd, 0xe5e5e5,
                0x666666, 0xf14c4c, 0x23d18b, 0xf5f543, 0x3b8eea, 0xd670d6, 0x29b8db, 0xffffff,
            ];
            if i < 16 {
                COLORS[i as usize]
            } else if i >= 232 {
                let v = 8 + (i as u32 - 232) * 10;
                v * 0x010101
            } else {
                let j = i - 16;
                let level = |n: u8| if n == 0 { 0 } else { 55 + n as u32 * 40 };
                (level(j / 36) << 16) | (level((j / 6) % 6) << 8) | level(j % 6)
            }
        }
    }
}
pub fn frame(id: u64, revision: u64) -> Result<Value, String> {
    let all = sessions().lock().unwrap();
    let session = all.get(&id).ok_or("会话不存在")?;
    let s = session.state.lock().unwrap();
    if s.revision == revision {
        return Ok(json!({"unchanged":true}));
    }
    let screen = s.parser.screen();
    let (rows, cols) = screen.size();
    let mut cells = Vec::new();
    for row in 0..rows {
        for col in 0..cols {
            if let Some(cell) = screen.cell(row, col) {
                if cell.is_wide_continuation() {
                    continue;
                }
                let (mut fg, mut bg) =
                    (rgb(cell.fgcolor(), 0xe5e5e5), rgb(cell.bgcolor(), 0x12151c));
                if cell.inverse() {
                    std::mem::swap(&mut fg, &mut bg);
                }
                cells.push(json!([
                    row,
                    col,
                    cell.contents(),
                    fg,
                    bg,
                    cell.bold(),
                    cell.underline(),
                    cell.is_wide()
                ]));
            }
        }
    }
    Ok(
        json!({"revision":s.revision,"status":s.status,"fingerprint":s.fingerprint,"needsTrust":s.trust.is_some(),"rows":rows,"cols":cols,"cells":cells,"cursor":screen.cursor_position(),"hideCursor":screen.hide_cursor(),"text":screen.contents(),"applicationCursor":screen.application_cursor(),"bracketedPaste":screen.bracketed_paste()}),
    )
}
pub fn trust(id: u64, accept: bool) -> Result<Value, String> {
    let all = sessions().lock().unwrap();
    let session = all.get(&id).ok_or("会话不存在")?;
    let mut s = session.state.lock().unwrap();
    if let Some(tx) = s.trust.take() {
        let _ = tx.send(accept);
    }
    s.revision += 1;
    Ok(json!({}))
}
pub fn send(id: u64, text: &str, key: bool, paste: bool) -> Result<Value, String> {
    let all = sessions().lock().unwrap();
    let session = all.get(&id).ok_or("会话不存在")?;
    let mut state = session.state.lock().unwrap();
    state.parser.screen_mut().set_scrollback(0);
    state.revision += 1;
    if state.status != "已连接" {
        return Err("会话尚未连接".into());
    }
    let screen = state.parser.screen();
    let data = if key {
        let prefix = if screen.application_cursor() {
            "\x1bO"
        } else {
            "\x1b["
        };
        match text {
            "up" => format!("{prefix}A"),
            "down" => format!("{prefix}B"),
            "right" => format!("{prefix}C"),
            "left" => format!("{prefix}D"),
            "home" => format!("{prefix}H"),
            "end" => format!("{prefix}F"),
            "delete" => "\x1b[3~".into(),
            "pageup" => "\x1b[5~".into(),
            "pagedown" => "\x1b[6~".into(),
            _ => return Err("未知按键".into()),
        }
    } else if paste && screen.bracketed_paste() {
        format!("\x1b[200~{text}\x1b[201~")
    } else {
        text.into()
    };
    if data.len() > 1024 * 1024 {
        return Err("单次输入过大".into());
    }
    session
        .input
        .try_send(Command::Input(data.into_bytes()))
        .map_err(|_| "输入队列已满，请稍后重试")?;
    Ok(json!({}))
}
pub fn resize(id: u64, rows: u16, cols: u16) -> Result<Value, String> {
    let all = sessions().lock().unwrap();
    let s = all.get(&id).ok_or("会话不存在")?;
    s.input
        .try_send(Command::Resize(rows.clamp(2, 120), cols.clamp(10, 300)))
        .map_err(|_| "调整队列已满")?;
    Ok(json!({}))
}
pub fn scroll(id: u64, lines: i64) -> Result<Value, String> {
    let all = sessions().lock().unwrap();
    let session = all.get(&id).ok_or("会话不存在")?;
    let mut s = session.state.lock().unwrap();
    let current = s.parser.screen().scrollback() as i64;
    s.parser
        .screen_mut()
        .set_scrollback((current + lines.clamp(-5000, 5000)).clamp(0, 5000) as usize);
    s.revision += 1;
    Ok(json!({}))
}
pub fn close(id: u64) -> Value {
    if let Some(s) = sessions().lock().unwrap().remove(&id) {
        s.task.abort();
    }
    json!({})
}

#[cfg(test)]
mod tests {
    use super::*;
    use russh::{
        keys::{Algorithm, PrivateKey},
        server::{self, Auth, ChannelOpenHandle, Server as _, Session as ServerSession},
        Channel, ChannelId, Pty,
    };
    use std::sync::atomic::AtomicUsize;
    #[derive(Clone)]
    struct TestServer {
        password: Arc<Zeroizing<String>>,
        authenticated: Arc<AtomicUsize>,
        resized: Arc<AtomicUsize>,
        public: russh::keys::PublicKey,
    }
    impl server::Server for TestServer {
        type Handler = Self;
        fn new_client(&mut self, _: Option<std::net::SocketAddr>) -> Self {
            self.clone()
        }
    }
    impl server::Handler for TestServer {
        type Error = russh::Error;
        async fn auth_password(&mut self, _: &str, password: &str) -> Result<Auth, Self::Error> {
            if password == self.password.as_str() {
                self.authenticated.fetch_add(1, Ordering::SeqCst);
                Ok(Auth::Accept)
            } else {
                Ok(Auth::reject())
            }
        }
        async fn auth_publickey(
            &mut self,
            _: &str,
            key: server::VerifiedPublicKey<'_>,
        ) -> Result<Auth, Self::Error> {
            if key.public_key == &self.public {
                self.authenticated.fetch_add(1, Ordering::SeqCst);
                Ok(Auth::Accept)
            } else {
                Ok(Auth::reject())
            }
        }
        async fn channel_open_session(
            &mut self,
            _: Channel<server::Msg>,
            reply: ChannelOpenHandle,
            _: &mut ServerSession,
        ) -> Result<(), Self::Error> {
            reply.accept().await;
            Ok(())
        }
        async fn pty_request(
            &mut self,
            channel: ChannelId,
            _: &str,
            cols: u32,
            rows: u32,
            _: u32,
            _: u32,
            _: &[(Pty, u32)],
            session: &mut ServerSession,
        ) -> Result<(), Self::Error> {
            assert!(cols > 0 && rows > 0);
            session.channel_success(channel)?;
            Ok(())
        }
        async fn shell_request(
            &mut self,
            channel: ChannelId,
            session: &mut ServerSession,
        ) -> Result<(), Self::Error> {
            session.channel_success(channel)?;
            session.data(
                channel,
                b"\x1b[2J\x1b[H\x1b[32mready\x1b[0m\r\n\xe4\xb8\xad\xe6\x96\x87\r\n".to_vec(),
            )?;
            Ok(())
        }
        async fn data(
            &mut self,
            channel: ChannelId,
            data: &[u8],
            session: &mut ServerSession,
        ) -> Result<(), Self::Error> {
            session.data(channel, data.to_vec())?;
            Ok(())
        }
        async fn window_change_request(
            &mut self,
            _: ChannelId,
            _: u32,
            _: u32,
            _: u32,
            _: u32,
            _: &mut ServerSession,
        ) -> Result<(), Self::Error> {
            self.resized.fetch_add(1, Ordering::SeqCst);
            Ok(())
        }
    }
    fn until(id: u64, condition: impl Fn(&Value) -> bool) -> Value {
        let end = std::time::Instant::now() + Duration::from_secs(8);
        loop {
            let result = frame(id, 0).unwrap();
            if condition(&result) {
                return result;
            }
            assert!(
                std::time::Instant::now() < end,
                "session did not reach expected state"
            );
            std::thread::sleep(Duration::from_millis(15));
        }
    }
    #[test]
    fn actual_ssh_trust_password_private_key_resize_and_cancellation() {
        let key = PrivateKey::random(&mut rand10::rng(), Algorithm::Ed25519).unwrap();
        let clientkey = PrivateKey::random(&mut rand10::rng(), Algorithm::Ed25519).unwrap();
        let fingerprint = key.public_key().fingerprint(HashAlg::Sha256).to_string();
        let mut random = [0u8; 24];
        rand::RngCore::fill_bytes(&mut rand::rngs::OsRng, &mut random);
        use base64::Engine;
        let password = Arc::new(Zeroizing::new(
            base64::engine::general_purpose::STANDARD.encode(random),
        ));
        let authenticated = Arc::new(AtomicUsize::new(0));
        let resized = Arc::new(AtomicUsize::new(0));
        let listener = runtime()
            .block_on(tokio::net::TcpListener::bind("127.0.0.1:0"))
            .unwrap();
        let port = listener.local_addr().unwrap().port();
        let mut server = TestServer {
            password: password.clone(),
            authenticated: authenticated.clone(),
            resized: resized.clone(),
            public: clientkey.public_key().clone(),
        };
        let options = Arc::new(server::Config {
            keys: vec![key],
            auth_rejection_time: Duration::ZERO,
            auth_rejection_time_initial: Some(Duration::ZERO),
            ..Default::default()
        });
        let task = runtime().spawn(async move {
            server.run_on_socket(options, &listener).await.unwrap();
        });
        let config = || Connect {
            address: "127.0.0.1".into(),
            user: "test".into(),
            port,
            password: password.to_string(),
            pem: String::new(),
            passphrase: String::new(),
            trusted: String::new(),
            rows: 24,
            cols: 80,
        };
        let id = start(config()).unwrap()["id"].as_u64().unwrap();
        let pending = until(id, |v| v["needsTrust"] == true);
        assert_eq!(pending["fingerprint"], fingerprint);
        assert_eq!(authenticated.load(Ordering::SeqCst), 0);
        trust(id, true).unwrap();
        until(id, |v| {
            v["status"] == "已连接" && v["text"].as_str().unwrap_or("").contains("中文")
        });
        send(id, "echo-input", false, false).unwrap();
        until(id, |v| {
            v["text"].as_str().unwrap_or("").contains("echo-input")
        });
        resize(id, 30, 100).unwrap();
        until(id, |v| v["rows"] == 30 && v["cols"] == 100);
        assert!(resized.load(Ordering::SeqCst) > 0);
        close(id);
        assert!(frame(id, 0).is_err());
        let before = authenticated.load(Ordering::SeqCst);
        let mut changed = config();
        changed.trusted = "different-public-fingerprint".into();
        let id = start(changed).unwrap()["id"].as_u64().unwrap();
        until(id, |v| {
            v["status"].as_str().unwrap_or("").contains("指纹已变化")
        });
        assert_eq!(authenticated.load(Ordering::SeqCst), before);
        close(id);
        let mut private = config();
        private.password.clear();
        private.trusted = fingerprint.clone();
        let key_pass = Zeroizing::new(
            base64::engine::general_purpose::STANDARD.encode(rand::random::<[u8; 24]>()),
        );
        let encrypted = clientkey
            .encrypt(&mut rand10::rng(), key_pass.as_bytes())
            .unwrap();
        private.pem = encrypted
            .to_openssh(russh::keys::ssh_key::LineEnding::LF)
            .unwrap()
            .to_string();
        private.passphrase = key_pass.to_string();
        let id = start(private).unwrap()["id"].as_u64().unwrap();
        until(id, |v| v["status"] == "已连接");
        close(id);
        let id = start(config()).unwrap()["id"].as_u64().unwrap();
        until(id, |v| v["needsTrust"] == true);
        let before = authenticated.load(Ordering::SeqCst);
        trust(id, false).unwrap();
        until(id, |v| !v["needsTrust"].as_bool().unwrap_or(false));
        assert_eq!(authenticated.load(Ordering::SeqCst), before);
        close(id);
        task.abort();
    }
}

#[cfg(test)]
mod terminal_tests {
    use super::*;
    #[test]
    fn terminal_modes_unicode_scrollback_and_query_replies() {
        let mut parser = vt100::Parser::new_with_callbacks(4, 20, 20, Replies::default());
        parser.process("\x1b[32m中文\x1b[0m\x1b[?1h\x1b[?2004h".as_bytes());
        assert_eq!(parser.screen().cell(0, 0).unwrap().contents(), "中");
        assert!(parser.screen().cell(0, 0).unwrap().is_wide());
        assert_eq!(
            parser.screen().cell(0, 0).unwrap().fgcolor(),
            vt100::Color::Idx(2)
        );
        assert!(parser.screen().application_cursor());
        assert!(parser.screen().bracketed_paste());
        parser.process(b"\x1b[6n");
        assert_eq!(parser.callbacks().0, b"\x1b[1;5R");
        parser.process(b"\x1b[?1049halternate\x1b[?1049l");
        assert!(parser.screen().contents().contains("中文"));
        for _ in 0..10 {
            parser.process(b"\r\nline");
        }
        parser.screen_mut().set_scrollback(5);
        assert!(parser.screen().scrollback() > 0);
    }
}
