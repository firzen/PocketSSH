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
    transfer: Arc<Mutex<Transfer>>,
}
struct State {
    parser: vt100::Parser<Replies>,
    status: String,
    fingerprint: Option<String>,
    verified_fingerprint: Option<String>,
    trust: Option<oneshot::Sender<bool>>,
    revision: u64,
    ended: bool,
    zmodem: Value,
}
#[derive(Default)]
struct Replies(Vec<u8>, Option<String>);
impl vt100::Callbacks for Replies {
    fn unhandled_osc(&mut self, _: &mut vt100::Screen, params: &[&[u8]]) {
        use base64::Engine;
        if params.len() == 4 && params[0] == b"777" && params[1] == b"PocketSSH" && params[2] == b"cwd" {
            if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(params[3]) {
                if let Ok(path) = String::from_utf8(bytes) {
                    if path.starts_with('/') && !path.contains('\0') { self.1 = Some(path); }
                }
            }
        } else if params.len() == 2 && params[0] == b"7" {
            if let Ok(uri) = std::str::from_utf8(params[1]) {
                if let Ok(mut url) = url::Url::parse(uri) {
                    if url.scheme() == "file" {
                        let _ = url.set_host(Some("localhost"));
                        if let Ok(path) = url.to_file_path() {
                            if let Some(path) = path.to_str() { self.1 = Some(path.to_owned()); }
                        }
                    }
                }
            }
        }
    }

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
#[derive(Default)]
struct Transfer { busy: bool, cancelled: bool, sent: u64, total: u64 }
enum Command {
    Zmodem(Value),
    Sftp(oneshot::Sender<Result<russh::Channel<client::Msg>, String>>),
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
    #[serde(default)]
    pub report_directory: bool,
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
                crate::changes::notify();
                return Ok(false);
            }
            state.verified_fingerprint = Some(fingerprint);
            return Ok(true);
        }
        let (tx, rx) = oneshot::channel();
        {
            let mut s = self.state.lock().unwrap();
            s.fingerprint = Some(fingerprint);
            s.status = "等待验证主机指纹".into();
            s.trust = Some(tx);
            s.revision += 1;
            crate::changes::notify();
        }
        let decision = tokio::time::timeout(Duration::from_secs(120), rx).await;
        let accepted = matches!(decision, Ok(Ok(true)));
        if accepted {
            let mut s = self.state.lock().unwrap();
            s.verified_fingerprint = s.fingerprint.clone();
        } else {
            status(
                &self.state,
                if decision.is_err() {
                    "指纹确认超时，请重新连接"
                } else {
                    "已拒绝主机指纹，连接已取消"
                },
            );
        }
        Ok(accepted)
    }
}
fn status(state: &Arc<Mutex<State>>, text: &str) {
    let mut s = state.lock().unwrap();
    s.status = text.into();
    s.revision += 1;
    crate::changes::notify();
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
                    crate::changes::notify();
                }
                _ => {}
            }
        }
    })
    .await
    .map_err(|_| "终端请求超时")?
}
struct ConnectionFailure {
    message: &'static str,
    retryable: bool,
}
fn handshake_failure(error: &russh::Error) -> ConnectionFailure {
    use russh::Error;
    let (message, retryable) = match error {
        Error::UnknownKey | Error::KeyChanged { .. } => ("主机指纹未获信任，连接已阻止", false),
        Error::NoCommonAlgo { .. } | Error::UnknownAlgo => {
            ("SSH 握手失败：客户端与服务器没有共同算法", false)
        }
        Error::WrongServerSig | Error::PacketAuth | Error::DecryptionError => {
            ("SSH 握手失败：服务器签名或数据完整性校验未通过", false)
        }
        Error::Version => ("SSH 握手失败：服务器未返回有效的 SSH 版本", false),
        Error::Disconnect | Error::HUP => ("SSH 握手期间连接被关闭", true),
        Error::ConnectionTimeout | Error::KeepaliveTimeout | Error::InactivityTimeout => {
            ("SSH 握手超时", true)
        }
        Error::IO(error) => {
            let retryable = matches!(
                error.kind(),
                std::io::ErrorKind::UnexpectedEof
                    | std::io::ErrorKind::ConnectionReset
                    | std::io::ErrorKind::ConnectionAborted
                    | std::io::ErrorKind::BrokenPipe
                    | std::io::ErrorKind::TimedOut
                    | std::io::ErrorKind::Interrupted
            );
            ("SSH 握手期间网络读写失败", retryable)
        }
        _ => ("SSH 协议握手失败", false),
    };
    ConnectionFailure { message, retryable }
}
async fn connect_transport(
    address: &str,
    port: u16,
    mut expected: String,
    state: &Arc<Mutex<State>>,
) -> Result<client::Handle<Handler>, String> {
    for attempt in 0..2 {
        let result = async {
            let socket = tokio::time::timeout(
                Duration::from_secs(20),
                tokio::net::TcpStream::connect((address, port)),
            )
            .await
            .map_err(|_| ConnectionFailure {
                message: "TCP 连接超时",
                retryable: true,
            })?
            .map_err(|error| {
                let mut failure = handshake_failure(&russh::Error::IO(error));
                failure.message = "无法建立 SSH 的 TCP 连接";
                failure
            })?;
            socket.set_nodelay(true).map_err(|_| ConnectionFailure {
                message: "无法设置 SSH 低延迟传输",
                retryable: false,
            })?;
            let options = Arc::new(client::Config {
                keepalive_interval: Some(Duration::from_secs(30)),
                keepalive_max: 3,
                ..Default::default()
            });
            let handler = Handler {
                state: state.clone(),
                expected: expected.clone(),
            };
            tokio::time::timeout(
                Duration::from_secs(150),
                client::connect_stream(options, socket, handler),
            )
            .await
            .map_err(|_| ConnectionFailure {
                message: "SSH 握手超时",
                retryable: true,
            })?
            .map_err(|error| handshake_failure(&error))
        }
        .await;
        match result {
            Ok(connection) => return Ok(connection),
            Err(failure) if failure.retryable && attempt == 0 => {
                {
                    let s = state.lock().unwrap();
                    if let Some(verified) = &s.verified_fingerprint {
                        expected = verified.clone();
                    }
                }
                status(state, "SSH 连接暂时中断，正在重试（1/1）");
                tokio::time::sleep(Duration::from_millis(250)).await;
            }
            Err(failure) => {
                return Err(if attempt == 0 {
                    failure.message.into()
                } else {
                    format!("{}（已重试一次）", failure.message)
                })
            }
        }
    }
    unreachable!()
}
// A private OSC message uses base64 so arbitrary directory names cannot inject controls.
// This command is sent only once, immediately after starting the interactive shell.
const CWD_INTEGRATION: &str = concat!(r#" __pocketssh_cwd() { printf '\033]777;PocketSSH;cwd;%s\007' "$(printf '%s' "$PWD" | base64 | tr -d '\r\n')"; }; if [ -n "${BASH_VERSION-}" ]; then if declare -p PROMPT_COMMAND 2>/dev/null | grep -q '^declare -a'; then eval 'PROMPT_COMMAND+=(__pocketssh_cwd)'; else PROMPT_COMMAND="${PROMPT_COMMAND-}"$'\n''__pocketssh_cwd'; fi; elif [ -n "${ZSH_VERSION-}" ]; then eval 'precmd_functions+=(__pocketssh_cwd)'; fi; __pocketssh_cwd"#, "\n");

// Bootstrap output is kept outside the visible parser, including PTY/readline echoes.
// Remove only the injected command echoes; retain banners and other server output.
#[derive(Default)]
struct DirectoryBootstrap(Vec<u8>);
impl DirectoryBootstrap {
    fn without_command_echo(data: &[u8]) -> Vec<u8> {
        let begin = b" __pocketssh_cwd() {";
        let end = b"; __pocketssh_cwd";
        let mut output = Vec::new();
        let mut remaining = data;
        while let Some(start) = remaining.windows(begin.len()).position(|w| w == begin) {
            let command = &remaining[start..];
            if let Some(finish) = command.windows(end.len()).position(|w| w == end) {
                let line_start = remaining[..start].iter().rposition(|b| *b == b'\n').map_or(0, |i| i + 1);
                let prefix = &remaining[line_start..start];
                let mut prompt = vt100::Parser::new(4, 300, 0);
                prompt.process(prefix);
                let text = prompt.screen().contents();
                let is_prompt = text.trim_end().ends_with(['$', '#', '%', '>']);
                let remove_line = prefix.is_empty() || is_prompt;
                output.extend_from_slice(&remaining[..if remove_line { line_start } else { start }]);
                remaining = &command[finish + end.len()..];
                if remove_line {
                    if remaining.starts_with(b"\r\n") { remaining = &remaining[2..]; }
                    else if remaining.starts_with(b"\n") { remaining = &remaining[1..]; }
                }
            } else {
                // No complete echo: preserve all bytes rather than deleting server output.
                output.extend_from_slice(remaining);
                return output;
            }
        }
        output.extend_from_slice(remaining);
        output
    }
    fn push(&mut self, data: &[u8]) -> Option<Vec<u8>> {
        self.0.extend_from_slice(data);
        let marker = b"\x1b]777;PocketSSH;cwd;";
        let mut offset = 0;
        while let Some(start) = self.0[offset..].windows(marker.len()).position(|w| w == marker) {
            let start = offset + start;
            let body = start + marker.len();
            let end = body + self.0[body..].iter().position(|b| *b == 7)?;
            use base64::Engine;
            if let Ok(path) = base64::engine::general_purpose::STANDARD.decode(&self.0[body..end]) {
                if std::str::from_utf8(&path).is_ok_and(|p| p.starts_with('/') && !p.contains('\0')) {
                    return Some(Self::without_command_echo(&self.0));
                }
            }
            offset = end + 1;
        }
        None
    }
}
async fn install_directory_reporting(
    channel: &mut russh::Channel<client::Msg>,
    state: &Arc<Mutex<State>>,
) -> Result<(), String> {
    channel.data(CWD_INTEGRATION.as_bytes()).await.map_err(|_| "无法启用目录报告")?;
    let mut bootstrap = DirectoryBootstrap::default();
    let result = tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            match channel.wait().await {
                Some(ChannelMsg::Data { data }) | Some(ChannelMsg::ExtendedData { data, .. }) => {
                    if let Some(visible) = bootstrap.push(&data) {
                        let mut s = state.lock().unwrap();
                        s.parser.process(&visible); s.revision += 1;
                        crate::changes::notify();
                        return Ok(());
                    }
                }
                Some(ChannelMsg::Close) | Some(ChannelMsg::Eof) | None => return Err("会话已断开".to_string()),
                _ => {}
            }
        }
    }).await;
    // Unsupported shells remain usable; uploads require an explicit directory.
    if result.is_err() {
        let visible = DirectoryBootstrap::without_command_echo(&bootstrap.0);
        let mut s = state.lock().unwrap();
        s.parser.process(&visible); s.revision += 1;
        crate::changes::notify();
    }
    result.unwrap_or(Ok(()))
}

pub fn current_directory(id: u64) -> Result<Value, String> {
    let all = sessions().lock().unwrap();
    let session = all.get(&id).ok_or("会话已关闭")?;
    let state = session.state.lock().unwrap();
    Ok(json!({"directory":state.parser.callbacks().1}))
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
        verified_fingerprint: None,
        trust: None,
        revision: 1,
        ended: false,
        zmodem: json!({"phase":"idle"}),
    }));
    let (tx, mut rx) = mpsc::channel(128);
    let worker = state.clone();
    let transfer = Arc::new(Mutex::new(Transfer::default()));
    let worker_transfer = transfer.clone();
    let task=runtime().spawn(async move{
  let run=async {
   let mut connection=connect_transport(&config.address,config.port,config.trusted,&worker).await?;
   status(&worker,"认证中");
   let auth=async {
    if pem.is_empty(){connection.authenticate_password(&config.user,&*password).await.map_err(|_|"密码认证失败")}
    else{let key=decode_secret_key(&pem,if passphrase.is_empty(){None}else{Some(passphrase.as_str())}).map_err(|_|"私钥格式、口令不正确或算法不受支持")?;
     let hash=connection.best_supported_rsa_hash().await.map_err(|_|"无法协商公钥算法")?.flatten();
     connection.authenticate_publickey(&config.user,PrivateKeyWithHashAlg::new(Arc::new(key),hash)).await.map_err(|_|"私钥认证失败")}
   };
   if !tokio::time::timeout(Duration::from_secs(30),auth).await.map_err(|_|"认证超时")??.success(){return Err("认证被拒绝".into());}
   drop(password);drop(pem);drop(passphrase);
   let mut channel=connection.channel_open_session().await.map_err(|_|"无法创建终端通道")?;
   channel.request_pty(true,"xterm-256color",config.cols as u32,config.rows as u32,0,0,&[]).await.map_err(|_|"PTY 请求失败")?;
   // Wait for explicit request replies so shell refusal is not shown as connected.
   request_reply(&mut channel,&worker).await?;
   channel.request_shell(true).await.map_err(|_|"Shell 请求失败")?;
   request_reply(&mut channel,&worker).await?;
   // Install an in-memory prompt hook, preserving existing Bash/Zsh hooks.
   if config.report_directory { install_directory_reporting(&mut channel,&worker).await?; }
   status(&worker,"已连接");
   let mut zmodem = crate::zmodem::Engine::default();
   let mut clock = tokio::time::interval(Duration::from_millis(25));
   clock.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
   loop{tokio::select!{
    _=clock.tick(), if zmodem.needs_tick()=>{},
    command=rx.recv()=>match command{
      Some(Command::Zmodem(value))=>{
       if value["serial"]!=zmodem.status()["serial"] {continue;}
       let output=if value["action"]=="cancel" {zmodem.cancel("ZMODEM 传输已取消")} else {
        let files=value["files"].as_array().map(|a| a.iter().filter_map(|v|v.as_str().map(std::path::PathBuf::from)).collect()).unwrap_or_default();
        match zmodem.choose(value["serial"].as_u64().unwrap_or(0),files,std::path::PathBuf::from(value["directory"].as_str().unwrap_or(""))) {
         Ok(())=>crate::zmodem::Output::default(), Err(e)=>zmodem.cancel(&e)
        }
       };
       if !output.wire.is_empty(){channel.data(&output.wire[..]).await.map_err(|_|"ZMODEM 发送失败")?;}
      },
      Some(Command::Sftp(reply))=>{
       let result=connection.channel_open_session().await.map_err(|_|"无法创建 SFTP 通道".to_string());
       let _=reply.send(result);
      },
      Some(Command::Input(data))=>{
       if zmodem.busy() {
        if data==b"\x03" {let output=zmodem.cancel("ZMODEM 传输已取消");channel.data(&output.wire[..]).await.map_err(|_|"发送失败")?;}
       } else {channel.data(&data[..]).await.map_err(|_|"发送失败")?;}
      },
      Some(Command::Resize(rows,cols))=>{channel.window_change(cols as u32,rows as u32,0,0).await.map_err(|_|"调整终端失败")?;let mut s=worker.lock().unwrap();s.parser.screen_mut().set_size(rows,cols);s.revision+=1;crate::changes::notify();},
      None=>break,
    },
    message=channel.wait()=>match message{
     Some(ChannelMsg::Data{data})|Some(ChannelMsg::ExtendedData{data,..})=>{
      let output=zmodem.feed(&data);
      if !output.wire.is_empty(){channel.data(&output.wire[..]).await.map_err(|_|"ZMODEM 发送失败")?;}
      let reply={let mut s=worker.lock().unwrap();s.parser.process(&output.terminal);s.revision+=1;crate::changes::notify();std::mem::take(&mut s.parser.callbacks_mut().0)};
      if !reply.is_empty(){channel.data(&reply[..]).await.map_err(|_|"终端响应失败")?;}
     },
     Some(ChannelMsg::ExitStatus{..})|Some(ChannelMsg::Close)|Some(ChannelMsg::Eof)|None=>break,
     _=>{}
    }
   }
    let output=zmodem.tick();
    if !output.wire.is_empty(){channel.data(&output.wire[..]).await.map_err(|_|"ZMODEM 发送失败")?;}
    let reply={let mut s=worker.lock().unwrap();let update=zmodem.status();if update!=s.zmodem || !output.terminal.is_empty(){s.zmodem=update;s.parser.process(&output.terminal);s.revision+=1;crate::changes::notify();}std::mem::take(&mut s.parser.callbacks_mut().0)};
    if !reply.is_empty() && !zmodem.busy(){channel.data(&reply[..]).await.map_err(|_|"终端响应失败")?;}
   }
   zmodem.disconnected();
   worker.lock().unwrap().zmodem=zmodem.status();
   let _=connection.disconnect(russh::Disconnect::ByApplication,"", "").await;
   Ok::<(),String>(())
  }.await;
  worker_transfer.lock().unwrap().cancelled=true;
  let mut s=worker.lock().unwrap();
  if matches!(s.zmodem["phase"].as_str(),Some("choose"|"active"|"cancelling")) {s.zmodem["phase"]=json!("error");s.zmodem["message"]=json!("连接已断开，ZMODEM 传输已停止");}
  // Keep the specific changed-key warning rather than masking it with handshake failure.
  if !s.status.contains("指纹已变化") && !s.status.starts_with("指纹确认超时") && !s.status.starts_with("已拒绝主机指纹"){s.status=run.err().unwrap_or_else(||"已断开".into());}
  s.trust=None;s.ended=true;s.revision+=1;crate::changes::notify();
 });
    static NEXT: AtomicU64 = AtomicU64::new(1);
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    sessions().lock().unwrap().insert(
        id,
        Session {
            state,
            input: tx,
            task,
            transfer,
        },
    );
    crate::changes::notify();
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
    let state = sessions()
        .lock()
        .unwrap()
        .get(&id)
        .ok_or("会话不存在")?
        .state
        .clone();
    let s = state.lock().unwrap();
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
                cells.push((
                    row,
                    col,
                    cell.contents().to_owned(),
                    fg,
                    bg,
                    cell.bold(),
                    cell.underline(),
                    cell.is_wide(),
                ));
            }
        }
    }
    let mut result = json!({"zmodem":s.zmodem,"revision":s.revision,"ended":s.ended,"status":s.status,"fingerprint":s.fingerprint,"needsTrust":s.trust.is_some(),"rows":rows,"cols":cols,"cursor":screen.cursor_position(),"hideCursor":screen.hide_cursor(),"text":screen.contents(),"applicationCursor":screen.application_cursor(),"bracketedPaste":screen.bracketed_paste()});
    // JSON construction must not block input or incoming SSH packets on the state lock.
    drop(s);
    result["cells"] = serde_json::to_value(cells).map_err(|_| "终端快照编码失败")?;
    Ok(result)
}

pub fn trust(id: u64, accept: bool) -> Result<Value, String> {
    let all = sessions().lock().unwrap();
    let session = all.get(&id).ok_or("会话不存在")?;
    let mut s = session.state.lock().unwrap();
    if let Some(tx) = s.trust.take() {
        let _ = tx.send(accept);
    }
    s.revision += 1;
    crate::changes::notify();
    Ok(json!({}))
}
pub fn zmodem(id: u64, value: &Value) -> Result<Value, String> {
    let all = sessions().lock().unwrap();
    let session = all.get(&id).ok_or("会话不存在")?;
    let state = session.state.lock().unwrap();
    if state.ended { return Err("会话已断开".into()); }
    if state.zmodem["serial"] != value["serial"] { return Err("ZMODEM 请求已失效".into()); }
    if !matches!(value["action"].as_str(), Some("cancel" | "start")) { return Err("ZMODEM 操作无效".into()); }
    session.input.try_send(Command::Zmodem(value.clone())).map_err(|_| "输入队列已满，请稍后重试")?;
    Ok(json!({}))
}
pub fn send(id: u64, text: &str, key: bool, paste: bool) -> Result<Value, String> {
    let all = sessions().lock().unwrap();
    let session = all.get(&id).ok_or("会话不存在")?;
    let mut state = session.state.lock().unwrap();
    if state.parser.screen().scrollback() != 0 {
        state.parser.screen_mut().set_scrollback(0);
        state.revision += 1;
        crate::changes::notify();
    }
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
    crate::changes::notify();
    Ok(json!({}))
}
pub fn close(id: u64) -> Value {
    if let Some(s) = sessions().lock().unwrap().remove(&id) {
        s.transfer.lock().unwrap().cancelled = true;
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
            if data == b"test-session-exit" {
                session.close(channel)?;
            } else {
                session.data(channel, data.to_vec())?;
            }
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
            let generation = crate::changes::wait(0, 0);
            let result = frame(id, 0).unwrap();
            if condition(&result) {
                return result;
            }
            assert!(
                std::time::Instant::now() < end,
                "session did not reach expected state"
            );
            crate::changes::wait(generation, 250);
        }
    }
    #[test]
    fn handshake_retry_is_limited_to_transient_transport_errors() {
        for error in [
            russh::Error::UnknownKey,
            russh::Error::KeyChanged { line: 0 },
            russh::Error::WrongServerSig,
            russh::Error::PacketAuth,
            russh::Error::UnknownAlgo,
            russh::Error::Version,
        ] {
            assert!(!handshake_failure(&error).retryable);
        }
        assert!(
            handshake_failure(&russh::Error::IO(
                std::io::ErrorKind::ConnectionReset.into()
            ))
            .retryable
        );
        assert!(
            handshake_failure(&russh::Error::IO(std::io::ErrorKind::UnexpectedEof.into()))
                .retryable
        );
        assert!(
            !handshake_failure(&russh::Error::IO(
                std::io::ErrorKind::PermissionDenied.into()
            ))
            .retryable
        );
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
            report_directory: false,
            rows: 24,
            cols: 80,
        };
        // A peer that drops the first pre-authentication connection must recover
        // without asking the user to click reconnect or submitting credentials twice.
        let proxy = runtime()
            .block_on(tokio::net::TcpListener::bind("127.0.0.1:0"))
            .unwrap();
        let proxy_port = proxy.local_addr().unwrap().port();
        let proxy_task = runtime().spawn(async move {
            let (first, _) = proxy.accept().await.unwrap();
            drop(first);
            let (mut second, _) = proxy.accept().await.unwrap();
            let mut upstream = tokio::net::TcpStream::connect(("127.0.0.1", port))
                .await
                .unwrap();
            let _ = tokio::io::copy_bidirectional(&mut second, &mut upstream).await;
        });
        let before_retry = authenticated.load(Ordering::SeqCst);
        let mut retry = config();
        retry.port = proxy_port;
        retry.trusted = fingerprint.clone();
        let retry_id = start(retry).unwrap()["id"].as_u64().unwrap();
        until(retry_id, |v| v["status"] == "已连接");
        assert_eq!(authenticated.load(Ordering::SeqCst), before_retry + 1);
        close(retry_id);
        proxy_task.abort();
        // The original first-use trust flow must still authenticate only after approval.
        let id = start(config()).unwrap()["id"].as_u64().unwrap();
        let pending = until(id, |v| v["needsTrust"] == true);
        assert_eq!(pending["fingerprint"], fingerprint);
        assert_eq!(authenticated.load(Ordering::SeqCst), before_retry + 1);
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
        assert_eq!(frame(id, 0).unwrap()["ended"], false);
        send(id, "test-session-exit", false, false).unwrap();
        let exited = until(id, |v| v["ended"] == true);
        assert_eq!(exited["status"], "已断开");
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
        until(id, |v| {
            v["status"]
                .as_str()
                .unwrap_or("")
                .starts_with("已拒绝主机指纹")
        });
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

// File transfers use a separate channel on the authenticated SSH transport.
async fn sftp(id: u64) -> Result<russh_sftp::client::SftpSession, String> {
    let tx = {
        sessions()
            .lock()
            .unwrap()
            .get(&id)
            .ok_or("会话已关闭")?
            .input
            .clone()
    };
    let (reply, result) = oneshot::channel();
    tx.send(Command::Sftp(reply))
        .await
        .map_err(|_| "会话已断开")?;
    let channel = tokio::time::timeout(Duration::from_secs(30), result)
        .await
        .map_err(|_| "SFTP 通道超时")?
        .map_err(|_| "会话已断开")??;
    channel
        .request_subsystem(true, "sftp")
        .await
        .map_err(|_| "服务器不支持 SFTP")?;
    let client = tokio::time::timeout(
        Duration::from_secs(30),
        russh_sftp::client::SftpSession::new(channel.into_stream()),
    )
    .await
    .map_err(|_| "SFTP 初始化超时")?
    .map_err(|e| format!("SFTP 初始化失败：{e}"))?;
    client.set_timeout(30);
    Ok(client)
}
pub fn transfer_status(id: u64, cancel: bool) -> Result<Value, String> {
    let all = sessions().lock().unwrap();
    let mut t = all.get(&id).ok_or("会话已关闭")?.transfer.lock().unwrap();
    if cancel {
        t.cancelled = true;
    }
    Ok(json!({"busy":t.busy,"sent":t.sent,"total":t.total}))
}
pub fn upload_check(id: u64, directory: &str, name: &str) -> Result<Value, String> {
    runtime().block_on(async {
        let client = sftp(id).await?;
        let result = async {
            let directory = client
                .canonicalize(if directory.is_empty() { "." } else { directory })
                .await
                .map_err(|e| e.to_string())?
                .to_string();
            if !client
                .metadata(directory.clone())
                .await
                .map_err(|e| e.to_string())?
                .is_dir()
            {
                return Err("远程路径不是目录".into());
            }
            let exists = if name.is_empty() {
                false
            } else {
                client
                    .try_exists(format!("{}/{}", directory.trim_end_matches('/'), name))
                    .await
                    .map_err(|e| e.to_string())?
            };
            Ok(json!({"directory":directory,"exists":exists}))
        }
        .await;
        let _ = client.close().await;
        result
    })
}
pub fn upload_file(
    id: u64,
    local: &str,
    directory: &str,
    overwrite: bool,
) -> Result<Value, String> {
    use russh_sftp::protocol::OpenFlags;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let state = sessions()
        .lock()
        .unwrap()
        .get(&id)
        .ok_or("会话已关闭")?
        .transfer
        .clone();
    {
        let mut t = state.lock().unwrap();
        if t.busy {
            return Err("已有文件正在上传".into());
        }
        *t = Transfer {
            busy: true,
            ..Default::default()
        };
    }
    let result = runtime().block_on(async {
        let mut source = tokio::fs::File::open(local)
            .await
            .map_err(|e| format!("无法读取文件：{e}"))?;
        let meta = source.metadata().await.map_err(|e| e.to_string())?;
        if !meta.is_file() {
            return Err("仅支持普通文件".into());
        }
        state.lock().unwrap().total = meta.len();
        let name = std::path::Path::new(local)
            .file_name()
            .and_then(|n| n.to_str())
            .ok_or("文件名无效")?;
        let client = sftp(id).await?;
        let target = format!("{}/{}", directory.trim_end_matches('/'), name);
        let temporary = format!(
            "{}/.pocketssh-{:032x}.part",
            directory.trim_end_matches('/'),
            rand::random::<u128>()
        );
        let result = async {
            if !overwrite
                && client
                    .try_exists(target.clone())
                    .await
                    .map_err(|e| e.to_string())?
            {
                return Err("目标文件已存在，请重新选择重名处理方式".into());
            }
            let mut dest = client
                .open_with_flags(
                    temporary.clone(),
                    OpenFlags::WRITE | OpenFlags::CREATE | OpenFlags::EXCLUDE,
                )
                .await
                .map_err(|e| e.to_string())?;
            let mut buffer = vec![0u8; 65536];
            loop {
                if state.lock().unwrap().cancelled {
                    return Err("上传已取消".into());
                }
                let size = source.read(&mut buffer).await.map_err(|e| e.to_string())?;
                if size == 0 {
                    break;
                }
                dest.write_all(&buffer[..size])
                    .await
                    .map_err(|e| e.to_string())?;
                state.lock().unwrap().sent += size as u64;
            }
            dest.shutdown().await.map_err(|e| e.to_string())?;
            if state.lock().unwrap().cancelled {
                return Err("上传已取消".into());
            }
            if overwrite {
                if !client
                    .posix_rename(temporary.clone(), target.clone())
                    .await
                    .map_err(|e| e.to_string())?
                {
                    // Never remove the old file to emulate atomic replacement.
                    if client
                        .try_exists(target.clone())
                        .await
                        .map_err(|e| e.to_string())?
                    {
                        return Err("服务器不支持安全覆盖，请更换文件名后上传".into());
                    }
                    client
                        .rename(temporary.clone(), target.clone())
                        .await
                        .map_err(|e| e.to_string())?;
                }
            } else {
                client
                    .rename(temporary.clone(), target.clone())
                    .await
                    .map_err(|e| e.to_string())?;
            }
            Ok(json!({"uploaded":true}))
        }
        .await;
        if result.is_err() {
            let _ = client.remove_file(temporary).await;
        }
        let _ = client.close().await;
        result
    });
    state.lock().unwrap().busy = false;
    result
}

#[cfg(all(test, target_os = "macos"))]
#[path = "upload_tests.rs"]
mod upload_tests;

#[cfg(test)]
#[path = "zmodem_ssh_tests.rs"]
mod zmodem_ssh_tests;

#[cfg(test)]
mod cwd_tests {
    use super::*;
    #[cfg(unix)]
    use std::io::Write;
    #[test]
    fn directory_reports_decode_fragmented_osc_and_standard_urls() {
        let mut parser=vt100::Parser::new_with_callbacks(24,80,0,Replies::default());
        use base64::Engine;
        let path="/tmp/中文 空格;\nfolder";
        let report=format!("\x1b]777;PocketSSH;cwd;{}\x07",base64::engine::general_purpose::STANDARD.encode(path));
        for chunk in report.as_bytes().chunks(3) { parser.process(chunk); }
        assert_eq!(parser.callbacks().1.as_deref(),Some(path));
        parser.process(b"\x1b]777;PocketSSH;cwd;invalid!\x07");
        assert_eq!(parser.callbacks().1.as_deref(),Some(path));
        parser.process(b"\x1b]7;file://remote-host/tmp/new%20directory\x1b\\");
        #[cfg(unix)]
        assert_eq!(parser.callbacks().1.as_deref(),Some("/tmp/new directory"));
    }
    #[cfg(unix)]
    #[test]
    fn bash_zsh_prompt_hooks_follow_cd_without_changing_configuration() {
        let root=std::env::temp_dir().join(format!("pocketssh-cwd-{:x}",rand::random::<u64>()));
        let destination=root.join("中文 空格; folder");
        std::fs::create_dir_all(&destination).unwrap();
        for (shell,args) in [("/bin/bash",vec!["--noprofile","--norc","-i"]),("/bin/zsh",vec!["-f","-i"])] {
            for previous in ["printf old-hook", "printf old-hook;"] {
                let mut child=std::process::Command::new(shell).args(&args)
                    .env("PROMPT_COMMAND",previous)
                    .stdin(std::process::Stdio::piped()).stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::null()).spawn().unwrap();
                let commands=format!("{}cd '{}'\nprintf 'done'\nexit\n",CWD_INTEGRATION,destination.to_string_lossy());
                child.stdin.take().unwrap().write_all(commands.as_bytes()).unwrap();
                let output=child.wait_with_output().unwrap();
                assert!(output.status.success());
                let mut parser=vt100::Parser::new_with_callbacks(24,80,0,Replies::default());
                parser.process(&output.stdout);
                assert_eq!(parser.callbacks().1.as_deref(),destination.to_str(),"{shell}");
                if shell.ends_with("bash") { assert!(String::from_utf8_lossy(&output.stdout).contains("old-hook")); }
            }
        }
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[cfg(test)]
mod silent_bootstrap_tests {
    use super::*;
    #[test]
    fn fragmented_bootstrap_hides_echo_and_retains_prompt_and_directory() {
        let mut bootstrap=DirectoryBootstrap::default();
        let mut output=None;
        let raw=b"login banner\r\n __pocketssh_cwd() { echoed bootstrap }; __pocketssh_cwd\r\n\x1b]777;PocketSSH;cwd;L3RtcA==\x07user@host $ ";
        for chunk in raw.chunks(5) {
            if let Some(visible)=bootstrap.push(chunk) { output=Some(visible); break; }
        }
        let visible=output.unwrap();
        assert!(String::from_utf8_lossy(&visible).contains("login banner"));
        assert!(!String::from_utf8_lossy(&visible).contains("__pocketssh_cwd"));
        let mut parser=vt100::Parser::new_with_callbacks(24,80,100,Replies::default());
        parser.process(&visible);
        assert_eq!(parser.callbacks().1.as_deref(),Some("/tmp"));
        // A bogus report must not expose the remaining echoed command.
        let mut bootstrap=DirectoryBootstrap::default();
        assert!(bootstrap.push(b"\x1b]777;PocketSSH;cwd;invalid!\x07echo").is_none());
        assert!(bootstrap.push(b"\x1b]777;PocketSSH;cwd;L3RtcA==\x07$ ").unwrap().ends_with(b"$ "));
    }
    #[test]
    fn initialization_removes_only_its_prompt_line_and_enter() {
        let command = CWD_INTEGRATION.trim_end_matches('\n');
        let banner = "Last login: today\r\nWelcome to server\r\n";
        let prompt = "\x1b[32mubuntu@server\x1b[0m:~$ ";
        let report = "\x1b]777;PocketSSH;cwd;L3RtcA==\x07";
        let raw = format!("{command}\r\n{banner}{prompt}{command}\r\n{report}{prompt}");
        let visible = DirectoryBootstrap::without_command_echo(raw.as_bytes());
        assert_eq!(visible, format!("{banner}{report}{prompt}").as_bytes());
        let mut parser = vt100::Parser::new(24, 80, 100);
        parser.process(&visible);
        assert_eq!(parser.screen().contents().matches("ubuntu@server").count(), 1);
        assert_eq!(parser.screen().cursor_position().0, 2);
    }
    #[cfg(target_os="macos")]
    #[test]
    fn real_bash_and_zsh_pty_echoes_are_hidden_and_cd_still_reports() {
        use std::io::Write;
        let runner=r#"
import os, pty, subprocess, sys, select, time, fcntl, termios
master, slave = pty.openpty()
def setup():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
    os.write(1, b"SERVER-WELCOME-BANNER\r\n")
p = subprocess.Popen(["/bin/sh", "-c", "sleep 0.05; printf 'SERVER-AFTER-ECHO\\n'; exec \"$@\"", "bootstrap-test"] + sys.argv[1:], stdin=slave, stdout=slave, stderr=slave, preexec_fn=setup)
os.close(slave)
os.write(master, sys.stdin.buffer.read())
output = bytearray()
deadline = time.monotonic() + 10
while time.monotonic() < deadline:
    if select.select([master], [], [], 0.1)[0]:
        try:
            data = os.read(master, 65536)
        except OSError:
            break
        if not data:
            break
        output.extend(data)
if p.poll() is None:
    p.kill()
p.wait()
os.close(master)
sys.stdout.buffer.write(output)
"#;
        for args in [vec!["/bin/bash","--noprofile","--norc","-i"],vec!["/bin/zsh","-f","-i"]] {
            let mut process=std::process::Command::new("/usr/bin/python3").arg("-c").arg(runner).args(&args)
                .stdin(std::process::Stdio::piped()).stdout(std::process::Stdio::piped()).spawn().unwrap();
            let commands=format!("{}cd /tmp\nprintf 'terminal-ready\\n'\nexit\n",CWD_INTEGRATION);
            process.stdin.take().unwrap().write_all(commands.as_bytes()).unwrap();
            let output=process.wait_with_output().unwrap();
            assert!(output.status.success());
            assert!(String::from_utf8_lossy(&output.stdout).contains("__pocketssh_cwd"),"test must exercise actual echo");
            let mut bootstrap=DirectoryBootstrap::default();
            let visible=bootstrap.push(&output.stdout).expect("directory report missing");
            assert!(!String::from_utf8_lossy(&visible).contains("__pocketssh_cwd"),"{} leaked bootstrap",args[0]);
            let mut parser=vt100::Parser::new_with_callbacks(24,80,100,Replies::default());
            parser.process(&visible);
            assert_eq!(parser.callbacks().1.as_deref(),Some("/tmp"));
            assert!(parser.screen().contents().contains("terminal-ready"));
            assert!(parser.screen().contents().contains("SERVER-WELCOME-BANNER"));
            assert!(parser.screen().contents().contains("SERVER-AFTER-ECHO"));
        }
    }
}
