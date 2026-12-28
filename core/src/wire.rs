// The in-band certificate gives encryption only. The SPAKE2 exchange and both
// exporter-bound confirmations MUST succeed before a manifest or data grant.
use anyhow::{ensure, Context, Result};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use rustls::{pki_types::{CertificateDer, PrivatePkcs8KeyDer, ServerName}, ClientConfig, RootCertStore, ServerConfig};
use serde::{de::DeserializeOwned, Serialize};
use sha2::Sha256;
use spake2::{Ed25519Group, Identity, Password, Spake2};
use std::{net::SocketAddr, sync::{Arc, LazyLock}, time::Duration};
use tokio::{io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt}, net::TcpStream, time::timeout};
use tokio_rustls::{TlsAcceptor, TlsConnector};
use zeroize::Zeroizing;

pub type Client = tokio_rustls::client::TlsStream<TcpStream>;
pub type Server = tokio_rustls::server::TlsStream<TcpStream>;
const HOST: &str = "filetrans.local";
pub const PICKER_PROTOCOL: &[u8] = b"filetrans/1-picker";
const MAGIC: &[u8] = b"FileTrans/1";
pub const IDLE: Duration = Duration::from_secs(45);

// Both sides use the same provider explicitly, independent of other libraries
// loaded by Flutter. ring is the provider enabled by this project's Cargo.toml.
static PROVIDER: LazyLock<Arc<rustls::crypto::CryptoProvider>> =
    LazyLock::new(|| Arc::new(rustls::crypto::ring::default_provider()));

pub async fn send<W: AsyncWrite + Unpin>(w: &mut W, data: &[u8]) -> Result<()> {
    timeout(IDLE, async {
        w.write_u32(u32::try_from(data.len())?).await?;
        w.write_all(data).await?;
        w.flush().await?;
        Ok::<_, anyhow::Error>(())
    }).await?
}

pub async fn recv<R: AsyncRead + Unpin>(r: &mut R, limit: usize) -> Result<Vec<u8>> {
    timeout(IDLE, async {
        let n = r.read_u32().await? as usize;
        ensure!(n <= limit, "接收消息过大");
        let mut v = vec![0; n];
        r.read_exact(&mut v).await?;
        Ok(v)
    }).await?
}

pub async fn json<W: AsyncWrite + Unpin, T: Serialize + Sync>(w: &mut W, data: &T) -> Result<()> {
    send(w, &serde_json::to_vec(data)?).await
}

pub async fn parse<R: AsyncRead + Unpin, T: DeserializeOwned>(r: &mut R, limit: usize) -> Result<T> {
    Ok(serde_json::from_slice(&recv(r, limit).await?)?)
}

#[derive(Clone)]
pub struct Listener {
    der: Vec<u8>,
    tls: TlsAcceptor,
}

impl Listener {
    pub fn new() -> Result<Self> {
        let rcgen::CertifiedKey { cert, key_pair } =
            rcgen::generate_simple_self_signed(vec![HOST.to_owned()])?;
        let key = PrivatePkcs8KeyDer::from(key_pair.serialize_der());
        let mut cfg = ServerConfig::builder_with_provider(PROVIDER.clone())
            .with_protocol_versions(&[&rustls::version::TLS13])?
            .with_no_client_auth().with_single_cert(vec![cert.der().clone()], key.into())?;
        cfg.alpn_protocols.push(PICKER_PROTOCOL.to_vec());
        Ok(Self { der: cert.der().to_vec(), tls: TlsAcceptor::from(Arc::new(cfg)) })
    }

    pub async fn accept(&self, mut tcp: TcpStream) -> Result<Server> {
        tcp.set_nodelay(true)?;
        ensure!(recv(&mut tcp, 32).await? == MAGIC, "不支持的协议版本");
        send(&mut tcp, &self.der).await?;
        Ok(self.tls.accept(tcp).await?)
    }
}

fn connector(der: &[u8]) -> Result<TlsConnector> {
    let mut roots = RootCertStore::empty();
    roots.add(CertificateDer::from(der.to_vec()))?;
    let mut cfg = ClientConfig::builder_with_provider(PROVIDER.clone())
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .with_root_certificates(roots).with_no_client_auth();
    cfg.alpn_protocols.push(PICKER_PROTOCOL.to_vec());
    Ok(TlsConnector::from(Arc::new(cfg)))
}

pub async fn connect(local: std::net::Ipv4Addr, addr: SocketAddr, pin: Option<&[u8]>) -> Result<(Client, Vec<u8>)> {
    timeout(Duration::from_secs(12), async {
        let socket = tokio::net::TcpSocket::new_v4()?;
        socket.bind((local,0).into())?;
        let mut tcp = socket.connect(addr).await?;
        tcp.set_nodelay(true)?;
        send(&mut tcp, MAGIC).await?;
        let der = recv(&mut tcp, 4096).await?;
        if let Some(p) = pin { ensure!(der == p, "目标证书发生变化"); }
        let io = connector(&der)?.connect(ServerName::try_from(HOST)?, tcp).await?;
        let leaf = io.get_ref().1.peer_certificates().and_then(|v| v.first()).context("缺少证书")?;
        ensure!(leaf.as_ref() == der.as_slice(), "证书不匹配");
        Ok((io, der))
    }).await?
}

#[cfg(test)]
pub async fn memory_pair() -> Result<(
    tokio_rustls::client::TlsStream<tokio::io::DuplexStream>,
    tokio_rustls::server::TlsStream<tokio::io::DuplexStream>,
)> {
    let (a,b) = tokio::io::duplex(65536);
    Listener::new()?.test_pair(a,b).await
}

#[cfg(test)]
impl Listener {
    pub async fn test_pair(&self,a:tokio::io::DuplexStream,b:tokio::io::DuplexStream) -> Result<(
        tokio_rustls::client::TlsStream<tokio::io::DuplexStream>,
        tokio_rustls::server::TlsStream<tokio::io::DuplexStream>,
    )> {
        let client = connector(&self.der)?;
        Ok(tokio::try_join!(
            client.connect(ServerName::try_from(HOST)?, a),
            self.tls.accept(b)
        )?)
    }
}

#[tokio::test]
async fn tls13_in_memory() -> Result<()> {
    let (tx, rx) = memory_pair().await?;
    assert_eq!(tx.get_ref().1.protocol_version(), Some(rustls::ProtocolVersion::TLSv1_3));
    let label = b"EXPORTER-Channel-Binding";
    assert_eq!(
        tx.get_ref().1.export_keying_material([0u8; 32], label, Some(&[]))?,
        rx.get_ref().1.export_keying_material([0u8; 32], label, Some(&[]))?
    );
    Ok(())
}


pub async fn authenticate<S: AsyncRead + AsyncWrite + Unpin>(
    io: &mut S, sender: bool, code: &str, binding: [u8;32],
) -> Result<()> {
    let pass = Password::new(code.as_bytes());
    let a = Identity::new(b"FileTrans/1 sender");
    let b = Identity::new(b"FileTrans/1 receiver");
    let (state, msg) = if sender {
        Spake2::<Ed25519Group>::start_a(&pass, &a, &b)
    } else {
        Spake2::<Ed25519Group>::start_b(&pass, &a, &b)
    };
    send(io, &msg).await?;
    let other = recv(io, 128).await?;
    let shared = Zeroizing::new(state.finish(&other).map_err(|_| anyhow::anyhow!("认证失败"))?);
    let mut keys = Zeroizing::new([0u8;64]);
    Hkdf::<Sha256>::new(Some(&binding), &shared).expand(b"FileTrans/1 confirmations", &mut keys[..])
        .map_err(|_| anyhow::anyhow!("认证初始化失败"))?;
    let mac = |role: usize| -> Result<Hmac<Sha256>> {
        let mut m = Hmac::<Sha256>::new_from_slice(&keys[role*32..role*32+32])?;
        m.update(&binding);
        Ok(m)
    };
    let outbound = if sender { 0 } else { 1 };
    send(io, &mac(outbound)?.finalize().into_bytes()).await?;
    let proof = recv(io, 32).await?;
    mac(1-outbound)?.verify_slice(&proof).map_err(|_| anyhow::anyhow!("口令不匹配或连接未通过验证"))?;
    Ok(())
}

#[tokio::test]
async fn legacy_peer_negotiates_without_picker_messages() -> Result<()> {
    let listener = Listener::new()?;
    for legacy_client in [true, false] {
        let mut client = connector(&listener.der)?.config().as_ref().clone();
        let mut server = listener.tls.config().as_ref().clone();
        if legacy_client {
            client.alpn_protocols.clear();
        } else {
            server.alpn_protocols.clear();
        }
        let (a, b) = tokio::io::duplex(65536);
        let (client,server) = (TlsConnector::from(Arc::new(client)), TlsAcceptor::from(Arc::new(server)));
        let (tx,rx) = tokio::try_join!(
            client.connect(ServerName::try_from(HOST)?, a), server.accept(b)
        )?;
        assert!(tx.get_ref().1.alpn_protocol().is_none());
        assert!(rx.get_ref().1.alpn_protocol().is_none());
    }
    Ok(())
}
