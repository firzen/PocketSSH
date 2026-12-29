//! ZMODEM owns terminal bytes only after a CRC-checked startup header.
//! File I/O is bounded per pump; no file payload crosses the JSON/UI boundary.
use serde_json::{json, Value};
use std::{
    collections::VecDeque,
    fs::{File, OpenOptions},
    io::{Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
    time::{Duration, Instant},
};
use zmodem2::{Action, Event, FileInfo, Position, Receiver, Sender};

const CANCEL: &[u8] =
    b"\x18\x18\x18\x18\x18\x18\x18\x18\x18\x18\x08\x08\x08\x08\x08\x08\x08\x08\x08\x08";
const PREFIX: &[u8] = b"**\x18B";

enum Protocol {
    Send(Sender),
    Receive(Receiver),
}
struct Recovery {
    started: Instant,
    tail: Vec<u8>,
    acknowledged: bool,
}
#[derive(Default)]
pub struct Output {
    pub wire: Vec<u8>,
    pub terminal: Vec<u8>,
}
pub struct Engine {
    protocol: Option<Protocol>,
    pending: Vec<u8>,
    probe: Vec<u8>,
    waiting: bool,
    direction: &'static str,
    serial: u64,
    phase: &'static str,
    message: String,
    name: String,
    transferred: u64,
    total: u64,
    completed: u64,
    sources: VecDeque<PathBuf>,
    directory: PathBuf,
    file: Option<File>,
    partial: Option<PathBuf>,
    finished: bool,
    last: Instant,
    started: Instant,
    // The receiver's ZFIN reply is followed by the sender's literal OO.
    trailer: Option<Vec<u8>>,
    recovery: Option<Recovery>,
}
impl Default for Engine {
    fn default() -> Self {
        Self {
            protocol: None,
            pending: vec![],
            probe: vec![],
            waiting: false,
            direction: "",
            serial: 0,
            phase: "idle",
            message: String::new(),
            name: String::new(),
            transferred: 0,
            total: 0,
            completed: 0,
            sources: VecDeque::new(),
            directory: PathBuf::new(),
            file: None,
            partial: None,
            finished: false,
            last: Instant::now(),
            started: Instant::now(),
            trailer: None,
            recovery: None,
        }
    }
}
impl Drop for Engine {
    fn drop(&mut self) {
        self.cleanup();
    }
}
impl Engine {
    pub fn busy(&self) -> bool {
        self.waiting || self.protocol.is_some() || self.recovery.is_some()
    }
    pub fn needs_tick(&self) -> bool {
        self.busy() || !self.probe.is_empty() || self.trailer.is_some()
    }
    pub fn status(&self) -> Value {
        json!({"serial":self.serial,"phase":self.phase,"direction":self.direction,"name":self.name,"bytes":self.transferred,"total":self.total,"completed":self.completed,"message":self.message})
    }
    fn cleanup(&mut self) {
        self.file = None;
        if let Some(path) = self.partial.take() {
            let _ = std::fs::remove_file(path);
        }
    }
    pub fn cancel(&mut self, message: &str) -> Output {
        if self.recovery.is_some() {
            return Output::default();
        }
        let wire = if self.busy() { CANCEL.to_vec() } else { vec![] };
        self.cleanup();
        self.protocol = None;
        self.waiting = false;
        self.pending.clear();
        self.sources.clear();
        self.probe.clear();
        self.trailer = None;
        self.phase = if wire.is_empty() {
            "error"
        } else {
            "cancelling"
        };
        if !wire.is_empty() {
            self.recovery = Some(Recovery {
                started: Instant::now(),
                tail: vec![],
                acknowledged: false,
            });
            self.last = Instant::now();
        }
        self.message = message.into();
        Output {
            wire,
            terminal: vec![],
        }
    }
    pub fn disconnected(&mut self) {
        if self.busy() {
            self.cancel("连接已断开，ZMODEM 传输已停止");
            self.recovery = None;
            self.phase = "error";
            self.message = "连接已断开，ZMODEM 传输已停止".into();
        }
    }
    pub fn choose(
        &mut self,
        serial: u64,
        files: Vec<PathBuf>,
        directory: PathBuf,
    ) -> Result<(), String> {
        if !self.waiting || serial != self.serial {
            return Err("ZMODEM 请求已失效".into());
        }
        if self.direction == "send" {
            if files.is_empty() {
                return Err("请选择文件".into());
            }
            for path in &files {
                let meta = std::fs::symlink_metadata(path).map_err(|e| e.to_string())?;
                if !meta.is_file() || meta.len() > u32::MAX as u64 {
                    return Err("ZMODEM 仅支持小于 4 GiB 的普通文件".into());
                }
                safe_name(
                    path.file_name()
                        .and_then(|n| n.to_str())
                        .ok_or("文件名不是 UTF-8")?
                        .as_bytes(),
                )?;
            }
            self.sources = files.into();
            self.protocol = Some(Protocol::Send(Sender::new().map_err(|e| e.to_string())?));
        } else {
            if !directory.is_dir() {
                return Err("请选择下载目录".into());
            }
            self.directory = directory;
            let mut receiver = Receiver::new().map_err(|e| e.to_string())?;
            receiver.set_manual_file_accept(true);
            self.protocol = Some(Protocol::Receive(receiver));
        }
        self.waiting = false;
        self.phase = "active";
        self.last = Instant::now();
        self.started = Instant::now();
        Ok(())
    }
    pub fn feed(&mut self, data: &[u8]) -> Output {
        let mut output = Output::default();
        if let Some(recovery) = self.recovery.as_mut() {
            // The peer can already have binary packets in flight when CAN is
            // sent. Drain them through the cancel acknowledgement, never VT100.
            recovery.tail.extend_from_slice(data);
            recovery.acknowledged |= recovery.tail.windows(5).any(|w| w == [0x18; 5]);
            if recovery.tail.len() > 16384 {
                recovery.tail.drain(..recovery.tail.len() - 16384);
            }
            self.last = Instant::now();
            return output;
        }
        if self.busy() {
            // While the picker is open, remote peers may repeat their startup frame.
            if self.pending.len() + data.len() > 1024 * 1024 {
                return self.cancel("ZMODEM 接收缓冲区已满");
            }
            self.pending.extend_from_slice(data);
            self.last = Instant::now();
        } else {
            self.last = Instant::now();
            let mut data = data;
            if let Some(mut tail) = self.trailer.take() {
                // Hex ZFIN's CR/LF may remain in the parser input, or arrive
                // separately before OO. Preserve line endings without ending
                // the closing handshake prematurely.
                if tail.is_empty() {
                    while let Some(&byte) = data.first() {
                        if !matches!(byte, b'\r' | b'\n' | 0x8a | 0x11) {
                            break;
                        }
                        if byte != 0x11 {
                            output
                                .terminal
                                .push(if byte == 0x8a { b'\n' } else { byte });
                        }
                        data = &data[1..];
                    }
                }
                while !data.is_empty() && tail.len() < 2 && data[0] == b'O' {
                    tail.push(b'O');
                    data = &data[1..];
                }
                if tail.len() < 2 && data.is_empty() {
                    self.trailer = Some(tail);
                    return output;
                }
                if tail.len() < 2 {
                    output.terminal.extend(tail);
                }
            }
            self.probe.extend_from_slice(data);
            let mut cursor = 0;
            while cursor < self.probe.len() {
                let remaining = &self.probe[cursor..];
                if remaining.starts_with(PREFIX) {
                    if remaining.len() < 18 {
                        break;
                    }
                    if let Some(direction) = startup(&remaining[..18]) {
                        self.serial += 1;
                        self.direction = direction;
                        self.phase = "choose";
                        self.message.clear();
                        self.name.clear();
                        self.completed = 0;
                        self.transferred = 0;
                        self.total = 0;
                        self.finished = false;
                        self.waiting = true;
                        self.started = Instant::now();
                        self.last = Instant::now();
                        break;
                    }
                } else if PREFIX.starts_with(remaining) {
                    break;
                }
                cursor += 1;
            }
            output.terminal.extend(self.probe.drain(..cursor));
            if self.waiting {
                self.pending = std::mem::take(&mut self.probe);
            }
        }
        output
    }
    pub fn tick(&mut self) -> Output {
        if let Some(recovery) = self.recovery.as_ref() {
            if (recovery.acknowledged && self.last.elapsed() > Duration::from_millis(100))
                || recovery.started.elapsed() > Duration::from_secs(2)
            {
                let recovery = self.recovery.take().unwrap();
                let mut terminal = vec![];
                if let Some(end) = recovery.tail.windows(5).rposition(|w| w == [0x18; 5]) {
                    let rest = &recovery.tail[end + 5..];
                    let skip = rest.iter().take_while(|&&b| b == 0x18 || b == 8).count();
                    terminal.extend_from_slice(&rest[skip..]);
                }
                self.phase = "error";
                self.last = Instant::now();
                // Request a fresh prompt after the remote tool restores its PTY.
                return Output {
                    wire: b"\r".to_vec(),
                    terminal,
                };
            }
            return Output::default();
        }
        if self.waiting && self.started.elapsed() > Duration::from_secs(120) {
            return self.cancel("ZMODEM 文件选择超时");
        }
        if self.protocol.is_some() && self.last.elapsed() > Duration::from_secs(10) {
            if self.started.elapsed() > Duration::from_secs(120) {
                return self.cancel("ZMODEM 传输超时");
            }
            let result = match self.protocol.as_mut().unwrap() {
                Protocol::Send(p) => p.timeout(),
                Protocol::Receive(p) => p.timeout(),
            };
            self.last = Instant::now();
            if result.is_err() {
                return self.cancel("ZMODEM 传输超时");
            }
        }
        let mut output = Output::default();
        if !self.busy() && self.last.elapsed() > Duration::from_secs(1) {
            output.terminal.append(&mut self.probe);
            if let Some(tail) = self.trailer.take() {
                output.terminal.extend(tail);
            }
        }
        if let Err(error) = self.pump(&mut output) {
            let cancelled = self.cancel(&format!("ZMODEM：{error}"));
            output.wire.extend(cancelled.wire);
        }
        output
    }
    fn next_file(&mut self) -> Result<(), String> {
        if let Some(path) = self.sources.pop_front() {
            let file = File::open(&path).map_err(|e| e.to_string())?;
            let meta = file.metadata().map_err(|e| e.to_string())?;
            self.total = meta.len();
            self.transferred = 0;
            let size = u32::try_from(meta.len()).map_err(|_| "文件超过 ZMODEM 大小限制")?;
            self.name = safe_name(
                path.file_name()
                    .and_then(|n| n.to_str())
                    .ok_or("文件名不是 UTF-8")?
                    .as_bytes(),
            )?;
            if let Some(Protocol::Send(sender)) = self.protocol.as_mut() {
                sender
                    .start_file(
                        FileInfo::new(self.name.as_bytes(), Some(Position::new(size)))
                            .with_mode(0o100600),
                    )
                    .map_err(|e| e.to_string())?;
            }
            self.file = Some(file);
        } else if let Some(Protocol::Send(sender)) = self.protocol.as_mut() {
            sender.finish().map_err(|e| e.to_string())?;
        }
        Ok(())
    }
    fn pump(&mut self, output: &mut Output) -> Result<(), String> {
        // Bound each turn so input, cancellation and other sessions remain responsive.
        for _ in 0..512 {
            let Some(protocol) = self.protocol.as_mut() else {
                break;
            };
            let action = match protocol {
                Protocol::Send(p) => p.poll(),
                Protocol::Receive(p) => p.poll(),
            };
            match action {
                Action::WriteWire(bytes) => {
                    let n = bytes.len();
                    output.wire.extend_from_slice(bytes);
                    match self.protocol.as_mut().unwrap() {
                        Protocol::Send(p) => p.wire_written(n),
                        Protocol::Receive(p) => p.wire_written(n),
                    }
                }
                Action::ReadFile { offset, max_len } => {
                    let file = self.file.as_mut().ok_or("上传文件尚未打开")?;
                    file.seek(SeekFrom::Start(offset.get() as u64))
                        .map_err(|e| e.to_string())?;
                    let mut data = vec![0; max_len];
                    let n = file.read(&mut data).map_err(|e| e.to_string())?;
                    if n == 0 && (offset.get() as u64) < self.total {
                        return Err("上传文件在传输期间发生变化".into());
                    }
                    if let Some(Protocol::Send(p)) = self.protocol.as_mut() {
                        p.submit_file(&data[..n]).map_err(|e| e.to_string())?;
                    }
                    self.transferred = offset.get() as u64 + n as u64;
                }
                Action::WriteFile(bytes) => {
                    let n = bytes.len();
                    self.file
                        .as_mut()
                        .ok_or("下载文件尚未打开")?
                        .write_all(bytes)
                        .map_err(|e| e.to_string())?;
                    self.transferred += n as u64;
                    if let Some(Protocol::Receive(p)) = self.protocol.as_mut() {
                        p.file_written(n).map_err(|e| e.to_string())?;
                    }
                }
                Action::Event(Event::FileStarted(info)) => {
                    let name = safe_name(info.name)?;
                    let total = info.size.map(|s| s.get() as u64).unwrap_or(0);
                    self.cleanup();
                    let (file, path) = create_download(&self.directory, &name)?;
                    self.name = path.file_name().unwrap().to_string_lossy().into();
                    self.total = total;
                    self.transferred = 0;
                    self.file = Some(file);
                    self.partial = Some(path);
                    if let Some(Protocol::Receive(p)) = self.protocol.as_mut() {
                        p.accept_file_at(0).map_err(|e| e.to_string())?;
                    }
                }
                Action::Event(Event::FileCompleted) => {
                    if let Some(file) = self.file.take() {
                        if matches!(self.protocol, Some(Protocol::Receive(_))) {
                            file.sync_all().map_err(|e| e.to_string())?;
                        }
                    }
                    self.partial = None;
                    self.completed += 1;
                    if matches!(self.protocol, Some(Protocol::Send(_))) {
                        self.next_file()?;
                    }
                }
                Action::Event(Event::SessionCompleted) => self.finished = true,
                Action::Event(Event::Aborted) => return Err("远端已取消传输".into()),
                Action::Idle => {
                    if self.finished {
                        let receive = matches!(self.protocol, Some(Protocol::Receive(_)));
                        self.protocol = None;
                        self.phase = "done";
                        self.message = "ZMODEM 传输完成".into();
                        let remaining = std::mem::take(&mut self.pending);
                        if receive {
                            self.trailer = Some(vec![]);
                        }
                        let rest = self.feed(&remaining);
                        output.terminal.extend(rest.terminal);
                        break;
                    }
                    if !self.pending.is_empty() {
                        let n = match self.protocol.as_mut().unwrap() {
                            Protocol::Send(p) => p.submit_wire(&self.pending),
                            Protocol::Receive(p) => p.submit_wire(&self.pending),
                        }
                        .map_err(|e| e.to_string())?;
                        self.pending.drain(..n);
                        if n == 0 {
                            break;
                        }
                    } else {
                        break;
                    }
                    // Sender is ready for metadata only after its startup bytes have drained.
                    if self.direction == "send" && self.file.is_none() && self.completed == 0 {
                        self.next_file()?;
                    }
                }
                _ => {}
            }
            if output.wire.len() >= 128 * 1024 {
                break;
            }
        }
        Ok(())
    }
}
#[cfg(any(windows, test))]
fn windows_name_allowed(name: &str) -> bool {
    if name.contains([':', '"', '<', '>', '|', '?', '*']) || name.ends_with([' ', '.']) {
        return false;
    }
    let stem = name
        .split('.')
        .next()
        .unwrap_or("")
        .trim_end()
        .to_ascii_uppercase();
    if matches!(
        stem.as_str(),
        "CON" | "NUL" | "PRN" | "AUX" | "CONIN$" | "CONOUT$"
    ) {
        return false;
    }
    !matches!(
        stem.strip_prefix("COM")
            .or_else(|| stem.strip_prefix("LPT")),
        Some("1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³")
    )
}

#[test]
fn windows_download_names_reject_devices_and_streams() {
    for name in [
        "C:local",
        "file:stream",
        "aux.dat",
        "NUL .txt",
        "COM1",
        "lpt².txt",
        "foo.",
    ] {
        assert!(!windows_name_allowed(name));
    }
    assert!(windows_name_allowed("项目 1.txt"));
}

fn safe_name(bytes: &[u8]) -> Result<String, String> {
    let name = std::str::from_utf8(bytes).map_err(|_| "文件名不是 UTF-8")?;
    if name.is_empty()
        || name == "."
        || name == ".."
        || name.len() > 220
        || name
            .chars()
            .any(|c| c.is_control() || c == '/' || c == '\\')
    {
        return Err("ZMODEM 文件名无效".into());
    }
    #[cfg(windows)]
    if !windows_name_allowed(name) {
        return Err("ZMODEM 文件名无效".into());
    }
    Ok(name.into())
}
fn create_download(directory: &Path, name: &str) -> Result<(File, PathBuf), String> {
    for i in 0..10000 {
        let path = directory.join(if i == 0 {
            name.into()
        } else {
            format!("{name} ({i})")
        });
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        match options.open(&path) {
            Ok(file) => return Ok((file, path)),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e.to_string()),
        }
    }
    Err("下载目录中的同名文件过多".into())
}
fn startup(header: &[u8]) -> Option<&'static str> {
    if header.len() != 18 || !header.starts_with(PREFIX) {
        return None;
    }
    let mut bytes = [0u8; 7];
    for (i, pair) in header[4..].as_chunks::<2>().0.iter().enumerate() {
        bytes[i] =
            (pair[0] as char).to_digit(16)? as u8 * 16 + (pair[1] as char).to_digit(16)? as u8;
    }
    let mut crc = 0u16;
    for b in &bytes[..5] {
        crc ^= (*b as u16) << 8;
        for _ in 0..8 {
            crc = if crc & 0x8000 != 0 {
                (crc << 1) ^ 0x1021
            } else {
                crc << 1
            };
        }
    }
    if crc != u16::from_be_bytes([bytes[5], bytes[6]]) {
        return None;
    }
    match bytes[0] {
        0 => Some("receive"),
        1 => Some("send"),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        process::{Child, Command, Stdio},
        sync::mpsc,
        thread,
    };
    struct Peer(Child);
    impl Drop for Peer {
        fn drop(&mut self) {
            let _ = self.0.kill();
            let _ = self.0.wait();
        }
    }
    struct Temp(PathBuf);
    impl Temp {
        fn new() -> Self {
            let path =
                std::env::temp_dir().join(format!("pocketssh-zmodem-{:x}", rand::random::<u64>()));
            std::fs::create_dir_all(&path).unwrap();
            Self(path)
        }
    }
    impl Drop for Temp {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
    fn header(kind: u8) -> Vec<u8> {
        if kind == 0 {
            b"**\x18B00000000000000\r\n\x11".to_vec()
        } else {
            let mut receiver = Receiver::new().unwrap();
            match receiver.poll() {
                Action::WriteWire(b) => b.to_vec(),
                other => panic!("{other:?}"),
            }
        }
    }
    #[test]
    fn detects_fragmented_crc_checked_headers_and_preserves_terminal() {
        for kind in [0, 1] {
            let h = header(kind);
            for split in 0..=h.len() {
                let mut e = Engine::default();
                assert_eq!(e.feed(b"shell prompt ").terminal, b"shell prompt ");
                let a = e.feed(&h[..split]);
                let b = e.feed(&h[split..]);
                assert!(a.terminal.is_empty() && b.terminal.is_empty());
                assert!(e.waiting, "{split}");
                assert_eq!(e.direction, if kind == 0 { "receive" } else { "send" });
                let cancel = e.cancel("cancelled");
                assert_eq!(cancel.wire, CANCEL);
                e.recovery.as_mut().unwrap().started -= Duration::from_secs(3);
                e.tick();
                assert!(!e.busy());
                assert_eq!(e.feed(b"prompt$ ").terminal, b"prompt$ ");
            }
        }
        let mut bad = header(0);
        bad[17] = b'1';
        let mut e = Engine::default();
        assert_eq!(e.feed(&bad).terminal, bad);
        assert!(!e.busy());
        for name in [b"../x".as_slice(), b"/tmp/x", b"..", b"a\\b", b"a\0b"] {
            assert!(safe_name(name).is_err());
        }
    }
    fn run_peer(sending: bool, cancel: bool) {
        let source = Temp::new();
        let destination = Temp::new();
        let names = ["二进制 @.bin", "empty", "second.txt"];
        let binary: Vec<u8> = (0..200_000).map(|i| (i % 256) as u8).collect();
        for (i, name) in names.iter().enumerate() {
            std::fs::write(source.0.join(name), if i == 1 { &[][..] } else { &binary }).unwrap();
        }
        let executable = if sending { "rz" } else { "sz" };
        let mut command = Command::new(executable);
        command
            .current_dir(&destination.0)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        if sending {
            command.args(["-b", "-y"]);
        } else {
            command.arg("-b");
            for name in names {
                command.arg(source.0.join(name));
            }
        }
        let mut peer = Peer(
            command
                .spawn()
                .expect("install lrzsz to run interoperability tests"),
        );
        let mut input = peer.0.stdin.take().unwrap();
        let mut output = peer.0.stdout.take().unwrap();
        let (tx, rx) = mpsc::channel();
        thread::spawn(move || {
            let mut buffer = [0; 8192];
            loop {
                let n = output.read(&mut buffer).unwrap_or(0);
                if n == 0 {
                    break;
                }
                if tx.send(buffer[..n].to_vec()).is_err() {
                    break;
                }
            }
        });
        let mut engine = Engine::default();
        let start = Instant::now();
        let mut cancelled = false;
        loop {
            assert!(
                start.elapsed() < Duration::from_secs(20),
                "timeout {}",
                engine.status()
            );
            if let Ok(data) = rx.recv_timeout(Duration::from_millis(1)) {
                // Force packet fragmentation, including escaped binary bytes.
                for part in data.chunks(7) {
                    let out = engine.feed(part);
                    input.write_all(&out.wire).unwrap();
                    if engine.waiting {
                        engine
                            .choose(
                                engine.serial,
                                if sending {
                                    names.iter().map(|n| source.0.join(n)).collect()
                                } else {
                                    vec![]
                                },
                                destination.0.clone(),
                            )
                            .unwrap();
                    }
                    let out = engine.tick();
                    input.write_all(&out.wire).unwrap();
                    if cancel && engine.transferred > 0 && !cancelled {
                        let out = engine.cancel("cancelled");
                        let _ = input.write_all(&out.wire);
                        cancelled = true;
                        break;
                    }
                }
            }
            if cancelled {
                break;
            }
            let out = engine.tick();
            input.write_all(&out.wire).unwrap();
            assert_ne!(engine.phase, "error", "{}", engine.status());
            if engine.phase == "done" {
                break;
            }
        }
        if cancel {
            assert!(engine.protocol.is_none());
            assert!(engine.partial.is_none());
            assert_eq!(std::fs::read_dir(&destination.0).unwrap().count(), 0);
        } else {
            assert_eq!(engine.completed, 3);
            for name in names {
                assert_eq!(
                    std::fs::read(source.0.join(name)).unwrap(),
                    std::fs::read(destination.0.join(name)).unwrap()
                );
            }
        }
    }
    #[test]
    #[ignore = "requires lrzsz on PATH"]
    fn interoperates_with_real_rz_and_sz() {
        run_peer(true, false);
        run_peer(false, false);
        run_peer(false, true);
    }
    #[test]
    fn download_collision_and_partial_cleanup() {
        let directory = Temp::new();
        std::fs::write(directory.0.join("file"), b"keep").unwrap();
        let (file, path) = create_download(&directory.0, "file").unwrap();
        assert_eq!(path.file_name().unwrap(), "file (1)");
        let mut engine = Engine::default();
        engine.file = Some(file);
        engine.partial = Some(path.clone());
        drop(engine);
        assert!(!path.exists());
        assert_eq!(std::fs::read(directory.0.join("file")).unwrap(), b"keep");
    }

    #[test]
    fn closing_handshake_spans_line_endings_and_packets() {
        for trailer in [b"\r\nOO", b"\r\x8aOO"] {
            for split in 0..=4 {
                let mut engine = Engine::default();
                engine.trailer = Some(vec![]);
                let mut terminal = engine.feed(&trailer[..split]).terminal;
                terminal.extend(engine.feed(&trailer[split..]).terminal);
                terminal.extend(engine.feed(b"ready$ ").terminal);
                assert_eq!(terminal, b"\r\nready$ ");
            }
        }
    }
}
