// During Android's document picker the process may lose its TCP connection.
// Park only an authenticated, unaccepted offer. A ticket is valid only during
// this choice, on this listener and from the original address. Never persist it.
use super::*;
use tokio::sync::mpsc;

pub(super) trait Stream: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> Stream for T {}
pub(super) type Control = Box<dyn Stream>;

const PICKING: u8 = 5;
const RESUMED: u8 = 6;
const EXPIRED: u8 = 0;

pub(crate) struct Pending {
    peer: Ipv4Addr,
    stop: CancellationToken,
    tx: mpsc::Sender<Control>,
}

struct Ticket(Arc<Engine>, String);
impl Drop for Ticket {
    fn drop(&mut self) {
        self.0.pending.lock().remove(&self.1);
    }
}

pub(super) async fn reconnect(engine: &Engine, peer: IpAddr, key: &str, mut io: Control) {
    let tx = engine
        .pending
        .lock()
        .get(key)
        .filter(|p| peer == p.peer && !p.stop.is_cancelled())
        .map(|p| p.tx.clone());
    if let Some(tx) = tx {
        let _ = tx.try_send(io);
    } else {
        let _ = io.write_u8(EXPIRED).await;
        let _ = io.flush().await;
    }
}

// No file descriptors or transfer slots are acquired while picking. A second
// picker invocation (cancel, bad permission, retry) keeps the existing ticket.
pub(super) async fn choose(
    job: &mut Job,
    mut io: Control,
    ip: Ipv4Addr,
    supported: bool,
) -> Result<(PathBuf, Control)> {
    let (tx, mut rx) = mpsc::channel(1);
    let mut ticket = None;
    let dest = loop {
        let reply = if ticket.is_some() {
            tokio::select! {
                next = rx.recv() => {
                    io = next.context("请求已失效")?;
                    continue;
                }
                reply = job.reply() => reply?,
            }
        } else {
            wait_reply(job, &mut io).await?
        };
        match reply {
            Reply::Picker(open) => {
                if supported && ticket.is_none() {
                    let key = nonce();
                    job.engine.pending.lock().insert(
                        key.clone(),
                        Pending {
                            peer: ip,
                            stop: job.stop.clone(),
                            tx: tx.clone(),
                        },
                    );
                    ticket = Some(Ticket(job.engine.clone(), key.clone()));
                    timeout(Duration::from_secs(8), async {
                        io.write_u8(PICKING).await?;
                        send(&mut io, key.as_bytes()).await?;
                        ensure!(io.read_u8().await? == ACK, "发送端未确认目录选择");
                        Ok::<_, anyhow::Error>(())
                    })
                    .await
                    .context("发送端未响应目录选择")??;
                }
                let _ = open.send(supported);
            }
            Reply::Accept(dest) => break dest,
            Reply::Code(_) => bail!("需要确认接收"),
        }
    };
    if ticket.is_some() {
        // A half-open connection may look writable after the picker returns.
        // Require a response before handing the stream back to receive().
        timeout(Duration::from_secs(25), async {
            loop {
                let probe = async {
                    io.write_u8(RESUMED).await?;
                    io.flush().await?;
                    io.read_u8().await
                };
                tokio::select! {
                    next = rx.recv() => io = next.context("请求已失效")?,
                    answer = probe => match answer {
                        Ok(ACK) => break,
                        Ok(_) => bail!("发送端未确认恢复请求"),
                        Err(_) => io = rx.recv().await.context("请求已失效")?,
                    }
                }
            }
            Ok::<_, anyhow::Error>(())
        })
        .await
        .context("选好目录后未能恢复连接，请重新发起传输")??;
    }
    Ok((dest, io))
}

pub(super) async fn wait_ready<F, Fut>(
    job: &Job,
    mut io: Control,
    supported: bool,
    connect: F,
) -> Result<Control>
where
    F: Fn() -> Fut,
    Fut: std::future::Future<Output = Result<Control>>,
{
    loop {
        let flag = timeout(LONG, io.read_u8())
            .await
            .context("等待接收端准备超时")?
            .context("接收端在确认或准备保存位置时断开")?;
        if flag == ACK {
            return Ok(io);
        }
        ensure!(flag == PICKING && supported, "对方未接受");
        let key = Zeroizing::new(String::from_utf8(recv(&mut io, 32).await?)?);
        ensure!(
            key.len() == 32 && key.bytes().all(|c| c.is_ascii_hexdigit()),
            "无效的目录选择请求"
        );
        job.update("offered", |r| r.detail = "对方正在选择接收文件夹".into())?;
        io.write_u8(ACK).await?;
        io.flush().await?;
        timeout(Duration::from_secs(625), async {
            let mut recovering = false;
            loop {
                match io.read_u8().await {
                    Ok(RESUMED) => {
                        io.write_u8(ACK).await?;
                        io.flush().await?;
                        break;
                    }
                    Ok(_) => bail!("接收请求已拒绝或失效"),
                    Err(_) => {
                        if !recovering {
                            job.update("offered", |r| {
                                r.detail = "正在恢复选目录时中断的连接".into()
                            })?;
                            recovering = true;
                        }
                        let disconnected = Instant::now();
                        loop {
                            tokio::time::sleep(Duration::from_millis(750)).await;
                            // connect() pins the original certificate before we present the ticket.
                            let mut next = match connect().await {
                                Ok(next) => next,
                                Err(e) if e.is::<tokio::time::error::Elapsed>() => continue,
                                Err(e)
                                    if e.downcast_ref::<std::io::Error>().is_some_and(|io| {
                                        match io.kind() {
                                            std::io::ErrorKind::InvalidData => false,
                                            // Let the phone return to the foreground before giving up.
                                            std::io::ErrorKind::ConnectionRefused => {
                                                disconnected.elapsed() < Duration::from_secs(12)
                                            }
                                            _ => true,
                                        }
                                    }) =>
                                {
                                    continue
                                }
                                Err(e) => return Err(e).context("无法恢复原接收通道"),
                            };
                            if json(&mut next, &Hello::Resume(key.to_string()))
                                .await
                                .is_ok()
                            {
                                io = next;
                                break;
                            }
                        }
                    }
                }
            }
            Ok::<_, anyhow::Error>(())
        })
        .await
        .context("等候接收目录超时")??;
        job.update("offered", |r| r.detail.clear())?;
    }
}
