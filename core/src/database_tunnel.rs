use crate::ssh::Connect;
use russh::{
    client,
    keys::{decode_secret_key, HashAlg, PrivateKeyWithHashAlg, PublicKeyOrCertificate},
};
#[cfg(unix)]
use std::{os::unix::fs::DirBuilderExt, path::PathBuf};
use std::{path::Path, sync::Arc};
#[cfg(unix)]
use tokio::net::UnixListener;
use tokio::task::{JoinHandle, JoinSet};
#[cfg(windows)]
use tokio::{
    net::{TcpListener, TcpStream},
    sync::mpsc,
};
use zeroize::Zeroizing;

struct PinnedKey(String);

impl client::Handler for PinnedKey {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        key: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        Ok(key.public_key().fingerprint(HashAlg::Sha256).to_string() == self.0)
    }
}

#[cfg(unix)]
struct SocketDirectory(PathBuf);

#[cfg(unix)]
impl Drop for SocketDirectory {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

pub struct Tunnel {
    #[cfg(unix)]
    directory: PathBuf,
    #[cfg(windows)]
    sender: mpsc::Sender<TcpStream>,
    task: JoinHandle<()>,
}

impl Drop for Tunnel {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl Tunnel {
    #[cfg(windows)]
    pub async fn route<T>(
        &self,
        work: impl std::future::Future<Output = Result<T, String>>,
    ) -> Result<T, String> {
        // Only a verified loopback pair reaches SSH. No persistent forwarding port.
        let pair = async {
            let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
            let client = TcpStream::connect(listener.local_addr()?).await?;
            let (server, peer) = listener.accept().await?;
            if peer != client.local_addr()? {
                return Err(std::io::Error::other("unexpected peer"));
            }
            Ok((client, server))
        };
        let (client, server) = pair.await.map_err(|_| "无法创建 SSH 隧道套接字")?;
        self.sender
            .send(server)
            .await
            .map_err(|_| "SSH 隧道已关闭")?;
        sqlx::__rt::POCKETSSH_SOCKET
            .scope(std::sync::Mutex::new(Some(client)), work)
            .await
    }

    #[cfg(unix)]
    pub fn path(&self) -> &Path {
        &self.directory
    }

    pub async fn open(
        mut ssh: Connect,
        host: String,
        port: u16,
        base: &Path,
    ) -> Result<Self, String> {
        #[cfg(unix)]
        if !base.is_absolute() {
            return Err("无法创建 SSH 隧道目录".into());
        }
        if ssh.trusted.is_empty() {
            return Err("请先在 SSH 会话中验证此主机的指纹".into());
        }
        let password = Zeroizing::new(std::mem::take(&mut ssh.password));
        let pem = Zeroizing::new(std::mem::take(&mut ssh.pem));
        let passphrase = Zeroizing::new(std::mem::take(&mut ssh.passphrase));
        let mut connection = client::connect(
            Arc::new(client::Config {
                keepalive_interval: Some(std::time::Duration::from_secs(30)),
                keepalive_max: 3,
                ..Default::default()
            }),
            (ssh.address.as_str(), ssh.port),
            PinnedKey(ssh.trusted),
        )
        .await
        .map_err(|_| "SSH 隧道握手失败，请检查网络和已验证的主机指纹")?;
        let authenticated = if pem.is_empty() {
            connection
                .authenticate_password(&ssh.user, password.as_str())
                .await
        } else {
            let key = decode_secret_key(
                &pem,
                (!passphrase.is_empty()).then_some(passphrase.as_str()),
            )
            .map_err(|_| "SSH 私钥或口令无效")?;
            let hash = connection
                .best_supported_rsa_hash()
                .await
                .map_err(|_| "SSH 公钥算法协商失败")?
                .flatten();
            connection
                .authenticate_publickey(&ssh.user, PrivateKeyWithHashAlg::new(Arc::new(key), hash))
                .await
        }
        .map_err(|_| "SSH 隧道认证失败")?;
        if !authenticated.success() {
            return Err("SSH 隧道认证被拒绝".into());
        }

        #[cfg(windows)]
        let _ = base;
        #[cfg(windows)]
        let (sender, mut incoming) = mpsc::channel::<TcpStream>(4);
        #[cfg(unix)]
        let (path, directory, listener) = {
            // A private Unix socket lets SQLx keep the remote hostname for TLS validation.
            let path = base.join(format!("pocket-pg-{:032x}", rand::random::<u128>()));
            std::fs::DirBuilder::new()
                .mode(0o700)
                .create(&path)
                .map_err(|_| "无法创建 SSH 隧道目录")?;
            let directory = SocketDirectory(path.clone());
            let listener = UnixListener::bind(path.join(format!(".s.PGSQL.{port}")))
                .map_err(|_| "无法创建 SSH 隧道套接字")?;
            (path, directory, listener)
        };
        let task = tokio::spawn(async move {
            #[cfg(unix)]
            let _directory = directory;
            let mut channels = JoinSet::new();
            loop {
                #[cfg(unix)]
                let accept = async { listener.accept().await.ok().map(|(stream, _)| stream) };
                #[cfg(windows)]
                let accept = incoming.recv();
                tokio::select! {
                    accepted = accept, if channels.len() < 4 => {
                        let Some(mut socket) = accepted else { break };
                        match connection.channel_open_direct_tcpip(&host, u32::from(port), "127.0.0.1", 0).await {
                            Ok(channel) => {
                                channels.spawn(async move {
                                    let mut remote = channel.into_stream();
                                    let _ = tokio::io::copy_bidirectional(&mut socket, &mut remote).await;
                                });
                            }
                            Err(_) => break,
                        }
                    }
                    _ = channels.join_next(), if !channels.is_empty() => {}
                }
            }
        });
        Ok(Self {
            #[cfg(unix)]
            directory: path,
            #[cfg(windows)]
            sender,
            task,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use russh::{
        keys::{Algorithm, PrivateKey},
        server::{self, Server as _},
    };
    use std::{net::SocketAddr, time::Duration};
    use tokio::net::TcpListener;

    #[derive(Clone)]
    struct ForwardServer {
        password: Arc<Zeroizing<String>>,
        destination: SocketAddr,
    }

    impl server::Server for ForwardServer {
        type Handler = Self;
        fn new_client(&mut self, _: Option<SocketAddr>) -> Self {
            self.clone()
        }
    }

    impl server::Handler for ForwardServer {
        type Error = russh::Error;

        async fn auth_password(
            &mut self,
            _: &str,
            password: &str,
        ) -> Result<server::Auth, Self::Error> {
            Ok(if password == self.password.as_str() {
                server::Auth::Accept
            } else {
                server::Auth::reject()
            })
        }

        async fn channel_open_direct_tcpip(
            &mut self,
            channel: russh::Channel<server::Msg>,
            host: &str,
            port: u32,
            _: &str,
            _: u32,
            reply: server::ChannelOpenHandle,
            _: &mut server::Session,
        ) -> Result<(), Self::Error> {
            if !matches!(host, "127.0.0.1" | "localhost")
                || port != u32::from(self.destination.port())
            {
                return Ok(());
            }
            let mut socket = tokio::net::TcpStream::connect(self.destination).await?;
            reply.accept().await;
            tokio::spawn(async move {
                let mut stream = channel.into_stream();
                let _ = tokio::io::copy_bidirectional(&mut stream, &mut socket).await;
            });
            Ok(())
        }
    }

    #[tokio::test]
    async fn private_socket_forwards_and_rejects_mismatched_host_key() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let destination = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let destination_addr = destination.local_addr().unwrap();
        let echo = tokio::spawn(async move {
            let (mut socket, _) = destination.accept().await.unwrap();
            let mut bytes = [0; 4];
            socket.read_exact(&mut bytes).await.unwrap();
            socket.write_all(&bytes).await.unwrap();
        });
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let key = PrivateKey::random(&mut rand10::rng(), Algorithm::Ed25519).unwrap();
        let fingerprint = key.public_key().fingerprint(HashAlg::Sha256).to_string();
        let password = Arc::new(Zeroizing::new(format!("{:032x}", rand::random::<u128>())));
        let mut server = ForwardServer {
            password: password.clone(),
            destination: destination_addr,
        };
        let task = tokio::spawn(async move {
            let config = Arc::new(server::Config {
                keys: vec![key],
                auth_rejection_time: Duration::ZERO,
                ..Default::default()
            });
            server.run_on_socket(config, &listener).await.unwrap();
        });
        let connection = |trusted| Connect {
            address: "127.0.0.1".into(),
            port,
            user: "tester".into(),
            password: password.to_string(),
            pem: String::new(),
            passphrase: String::new(),
            trusted,
            rows: 24,
            cols: 80,
        };
        let pg_port = destination_addr.port();
        assert!(Tunnel::open(
            connection("bad fingerprint".into()),
            "127.0.0.1".into(),
            pg_port,
            Path::new("/tmp"),
        )
        .await
        .is_err());
        let tunnel = Tunnel::open(
            connection(fingerprint),
            "127.0.0.1".into(),
            pg_port,
            Path::new("/tmp"),
        )
        .await
        .unwrap();
        #[cfg(unix)]
        let directory = tunnel.path().to_owned();
        #[cfg(unix)]
        let mut socket =
            tokio::net::UnixStream::connect(directory.join(format!(".s.PGSQL.{pg_port}")))
                .await
                .unwrap();
        #[cfg(windows)]
        let mut socket = tunnel
            .route(async {
                Ok(sqlx::__rt::POCKETSSH_SOCKET
                    .with(|socket| socket.lock().unwrap().take().unwrap()))
            })
            .await
            .unwrap();
        socket.write_all(b"test").await.unwrap();
        let mut bytes = [0; 4];
        tokio::time::timeout(Duration::from_secs(5), socket.read_exact(&mut bytes))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(&bytes, b"test");
        drop(tunnel);
        echo.await.unwrap();
        #[cfg(unix)]
        tokio::time::timeout(Duration::from_secs(2), async {
            while directory.exists() {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
        task.abort();
    }
    #[test]
    #[ignore = "requires an isolated local PostgreSQL instance with TLS"]
    fn postgres_verifies_remote_tls_hostname_through_ssh() {
        verify_database_tls("PG");
    }

    #[test]
    #[ignore = "requires an isolated local MySQL instance with TLS"]
    fn mysql_verifies_remote_tls_hostname_through_ssh() {
        verify_database_tls("MYSQL");
    }

    fn verify_database_tls(engine: &str) {
        let port: u16 = std::env::var(format!("POCKETSSH_TEST_{engine}_PORT"))
            .unwrap()
            .parse()
            .unwrap();
        let ca =
            std::fs::read_to_string(std::env::var(format!("POCKETSSH_TEST_{engine}_CA")).unwrap())
                .unwrap();
        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .unwrap();
        let listener = rt.block_on(TcpListener::bind("127.0.0.1:0")).unwrap();
        let ssh_port = listener.local_addr().unwrap().port();
        let key = PrivateKey::random(&mut rand10::rng(), Algorithm::Ed25519).unwrap();
        let fingerprint = key.public_key().fingerprint(HashAlg::Sha256).to_string();
        let password = Arc::new(Zeroizing::new(format!("{:032x}", rand::random::<u128>())));
        let mut server = ForwardServer {
            password: password.clone(),
            destination: SocketAddr::from(([127, 0, 0, 1], port)),
        };
        let task = rt.spawn(async move {
            let config = Arc::new(server::Config {
                keys: vec![key],
                auth_rejection_time: Duration::ZERO,
                ..Default::default()
            });
            server.run_on_socket(config, &listener).await.unwrap();
        });
        let mut request = serde_json::json!({
            "host":"localhost","port":port,"user":"p0","database":"postgres","tls":"verify-full","ca":ca,
            "ssh":{"address":"127.0.0.1","port":ssh_port,"user":"test","password":password.as_str(),"trusted":fingerprint}
        });
        let mysql = engine == "MYSQL";
        if mysql {
            request["engine"] = serde_json::json!("mysql");
            request["database"] = serde_json::json!("smoke");
            request["user"] = serde_json::json!("checkuser");
            request["password"] =
                serde_json::json!(std::env::var("POCKETSSH_TEST_MYSQL_PASSWORD").unwrap());
        }
        let session = crate::database::dispatch("pg_open", &request).unwrap();
        let result = crate::database::dispatch(
            "pg_query",
            &serde_json::json!({
                "id":session["id"],"sql":if mysql { "SHOW SESSION STATUS LIKE 'Ssl_cipher'" } else { "SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()" }
            }),
        )
        .unwrap();
        if mysql {
            assert!(!result["rows"][0][1].as_str().unwrap().is_empty());
        } else {
            assert_eq!(result["rows"], serde_json::json!([["t"]]));
        }
        crate::database::dispatch("pg_close", &session).unwrap();
        request["host"] = serde_json::json!("127.0.0.1");
        assert!(crate::database::dispatch("pg_open", &request).is_err());
        task.abort();
    }
}
