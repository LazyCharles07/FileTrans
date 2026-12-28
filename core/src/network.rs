use crate::{
    files::{Manifest, Part, Source, Stage, MAX_META},
    state::{nonce, Engine, Job, Reply},
    wire::{self, json, parse, recv, send, Client},
};
use anyhow::{bail, ensure, Context, Result};
use mdns_sd::{IfKind, ServiceDaemon, ServiceEvent, ServiceInfo};
use parking_lot::Mutex;
use serde::{Deserialize, Serialize};
use std::{
    collections::{HashSet, VecDeque}, net::{IpAddr, Ipv4Addr, SocketAddr},
    path::PathBuf, sync::{atomic::{AtomicUsize, Ordering}, Arc, Weak}, time::{Duration, Instant},
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt}, net::TcpListener,
    sync::Semaphore, task::{spawn_blocking, JoinHandle, JoinSet}, time::timeout,
};
use tokio_util::sync::CancellationToken;
use zeroize::Zeroizing;

pub(crate) mod picker;

const SERVICE: &str = "_filetrans._tcp.local.";
const LONG: Duration = Duration::from_secs(3600);

#[derive(Clone, Copy, Serialize)]
pub struct Lan {
    pub ip: Ipv4Addr,
    mask: Ipv4Addr,
}
impl Lan {
    fn allows(self, addr: IpAddr) -> bool {
        let IpAddr::V4(ip) = addr else { return false };
        let mask = u32::from(self.mask);
        (ip.is_private() || ip.is_link_local() || (cfg!(test) && ip.is_loopback())) &&
            (u32::from(ip) & mask) == (u32::from(self.ip) & mask)
    }
}

pub fn interfaces() -> Result<Vec<Lan>> {
    let mut found = vec![];
    for iface in if_addrs::get_if_addrs()? {
        if let if_addrs::IfAddr::V4(v) = iface.addr {
            if v.ip.is_private() || v.ip.is_link_local() {
                found.push(Lan {ip:v.ip,mask:v.netmask});
            }
        }
    }
    Ok(found)
}

pub struct Channel {
    pub addr: SocketAddr,
    pub lan: Lan,
    pub stop: CancellationToken,
    listener: JoinHandle<()>,
    discover: Option<JoinHandle<()>>,
}

impl Channel {
    pub async fn shutdown(self) {
        self.stop.cancel();
        let _ = self.listener.await;
        if let Some(d) = self.discover { let _ = d.await; }
    }
}

struct Discovery(ServiceDaemon);
impl Drop for Discovery {
    fn drop(&mut self) { let _ = self.0.shutdown(); }
}

fn discover(engine: Arc<Engine>, lan: Lan, addr: SocketAddr, name: &str, stop: CancellationToken) -> Result<JoinHandle<()>> {
    let daemon = Discovery(ServiceDaemon::new()?);
    daemon.0.disable_interface(IfKind::All)?;
    daemon.0.enable_interface(IpAddr::V4(lan.ip))?;
    let id = format!("ft-{}", nonce());
    let host = format!("{id}.local.");
    let txt = [("name",name),("version","1")];
    let info = ServiceInfo::new(SERVICE,&id,&host,addr.ip(),addr.port(),&txt[..])?;
    let full = info.get_fullname().to_owned();
    daemon.0.register(info)?;
    let events = daemon.0.browse(SERVICE)?;
    Ok(tokio::spawn(async move {
        loop {
            tokio::select! {
                _ = stop.cancelled() => break,
                event = events.recv_async() => match event {
                    Ok(ServiceEvent::ServiceResolved(info)) if info.get_fullname() != full => {
                        let mut peers = engine.peers.lock();
                        if peers.len() < 100 {
                            if let Some(ip) = info.get_addresses().iter().find(|ip| lan.allows(**ip)) {
                                let peer = SocketAddr::new(*ip,info.get_port());
                                let label = info.get_property_val_str("name").unwrap_or("FileTrans");
                                let label: String = label.chars().filter(|c| !c.is_control()).take(40).collect();
                                peers.insert(info.get_fullname().to_owned(),serde_json::json!({"addr":peer,"name":label}));
                            }
                        }
                    }
                    Ok(ServiceEvent::ServiceRemoved(_,key)) => { engine.peers.lock().remove(&key); }
                    Err(_) => break,
                    _ => (),
                }
            }
        }
        let _ = daemon.0.unregister(&full);
        drop(daemon);
        engine.peers.lock().clear();
    }))
}

pub async fn open(engine: Arc<Engine>, lan: Lan, name: &str) -> Result<Channel> {
    ensure!(!name.trim().is_empty() && name.len() <= 96, "设备名过长或为空");
    let tcp = TcpListener::bind((lan.ip,0)).await?;
    let addr = tcp.local_addr()?;
    let tls = wire::Listener::new()?;
    let stop = CancellationToken::new();
    engine.warning.lock().clear();
    let discover = if lan.ip.is_loopback() {None} else {
        discover(engine.clone(), lan, addr, name, stop.clone()).map_err(|e| {
            *engine.warning.lock() = format!("自动发现不可用，可手动连接 · {e}");
        }).ok()
    };
    let token = stop.clone();
    let listener = tokio::spawn(async move {
        let sockets = Arc::new(Semaphore::new(32));
        loop {
            let accepted = tokio::select! {
                biased;
                _ = token.cancelled() => break,
                accepted = tcp.accept() => accepted,
            };
            let Ok((stream,peer)) = accepted else { break };
            if !lan.allows(peer.ip()) { continue; }
            let Ok(permit) = sockets.clone().try_acquire_owned() else { continue };
            let (tls,engine,stop) = (tls.clone(),engine.clone(),token.child_token());
            tokio::spawn(async move {
                let _permit = permit;
                let setup = async {
                    let mut io = tls.accept(stream).await?;
                    let hello: Hello = parse(&mut io, 256).await?;
                    Ok::<_,anyhow::Error>((io,hello))
                };
                let ready = tokio::select! {
                    _ = stop.cancelled() => return,
                    v = timeout(Duration::from_secs(12),setup) => v,
                };
                let Ok(Ok((io,hello))) = ready else { return };
                match hello {
                    Hello::Offer => {
                        let IpAddr::V4(ip) = peer.ip() else { return };
                        if blocked(&engine, ip) { return; }
                        let Ok(mut job) = engine.create(peer,vec![],stop.clone()) else {return};
                        let result = tokio::select! {
                            _ = stop.cancelled() => Err(anyhow::anyhow!("已断开")),
                            res = receive(&mut job,io,ip) => res,
                        };
                        engine.finish(&job.id,result);
                    }
                    Hello::Resume(key) => {
                        picker::reconnect(&engine,peer.ip(),&key,Box::new(io)).await;
                    }
                    Hello::Data(key) => {
                        let grant = engine.grants.lock().get(&key).cloned();
                        if let Some(g) = grant {
                            if g.peer == peer.ip() {
                                tokio::select! {
                                    _ = g.stop.cancelled() => (),
                                    _ = download(&engine, &g, io) => (),
                                }
                            }
                        }
                    }
                }
            });
        }
    });
    Ok(Channel { addr,lan,stop,listener,discover })
}

#[derive(Serialize, Deserialize)]
enum Hello { Offer, Data(String), Resume(String) }

#[derive(Serialize, Deserialize)]
struct Ready {
    key: String,
    missing: Vec<Part>,
    // FileTrans/1 peers ignore unknown fields. A sender must see this
    // capability before using the already authenticated stream for data.
    #[serde(default)]
    inline: bool,
}
const INLINE_PART: u8 = 4;
const COMPLETE: u8 = 2;
const ACK: u8 = 1;
const SAVED: u8 = 3;

pub struct Grant {
    id: String, peer: IpAddr, stop: CancellationToken, stage: Arc<Stage>,
    remaining: Mutex<HashSet<(u32,u32)>>,
    write_error: tokio::sync::OnceCell<String>,
    failed: tokio::sync::Notify,
}

struct Guard(Weak<Engine>, String);
impl Drop for Guard {
    fn drop(&mut self) {
        if let Some(engine) = self.0.upgrade() { engine.grants.lock().remove(&self.1); }
    }
}

fn blocked(engine: &Engine, ip: Ipv4Addr) -> bool {
    let mut failures = engine.failures.lock();
    failures.retain(|_,x| x.0.elapsed() < Duration::from_secs(60));
    failures.get(&ip).is_some_and(|v| v.1 >= 5) ||
        engine.jobs.lock().values().any(|v| !v.rec.outgoing &&
            v.rec.peer.starts_with(&format!("{ip}:")) && matches!(v.rec.status.as_str(),"code"|"auth"))
}

async fn wait_reply<S: AsyncRead + Unpin>(job: &mut Job, io: &mut S) -> Result<Reply> {
    tokio::select! {
        answer = job.reply() => answer,
        _ = io.read_u8() => bail!("对方已断开或协议错误"),
    }
}

async fn receive<S: AsyncRead + AsyncWrite + Unpin + Send + 'static>(
    job: &mut Job, mut io: tokio_rustls::server::TlsStream<S>, ip: Ipv4Addr,
) -> Result<()> {
    let Reply::Code(pass) = wait_reply(job, &mut io).await? else { bail!("需要口令") };
    job.update("auth", |_| {})?;
    io.write_u8(1).await?;
    io.flush().await?;
    let binding = io.get_ref().1.export_keying_material([0u8;32], b"EXPORTER-Channel-Binding", Some(&[]))?;
    if let Err(err) = wire::authenticate(&mut io,false,&pass,binding).await {
        let mut failures = job.engine.failures.lock();
        let f = failures.entry(ip).or_insert((Instant::now(),0));
        f.1 += 1;
        f.0 = Instant::now();
        return Err(err);
    }
    drop(pass);
    let manifest: Manifest = parse(&mut io,MAX_META).await?;
    let total = manifest.validate()?;
    let hash = manifest.fingerprint()?;
    job.update("confirm", |r| {
        r.total = total;
        r.single_file = manifest.0.len() == 1 && !manifest.0[0].dir;
        r.fingerprint = hash.clone();
        r.title = manifest.0[0].name.clone();
        r.entries = manifest.0.iter().map(|e| e.name.clone()).collect();
    })?;
    // Keep this authenticated offer alive across destination failures. The
    // original manifest stays in memory so another choice needs no re-send.
    let supported = io.get_ref().1.alpn_protocol() == Some(wire::PICKER_PROTOCOL);
    let mut io: picker::Control = Box::new(io);
    let manifest = Arc::new(manifest);
    let deadline = tokio::time::Instant::now() + Duration::from_secs(600);
    let (_slot, stage_id, stage, missing, bytes) = loop {
        let (dest,stream) = tokio::time::timeout_at(deadline,picker::choose(job,io,ip,supported)).await
            .context("等待选择保存位置超时")??;
        io = stream;
        job.update("preparing", |r| r.detail.clear())?;
        let engine = &job.engine;
        let attempt = async {
            // Never hold a receive slot while waiting for a user decision.
            let slot = timeout(Duration::from_secs(5),engine.slots.acquire()).await
                .context("已有两个传输任务，请稍后重试")??;
            ensure!(dest != std::path::Path::new("ftdownloads") ||
                (manifest.0.len() == 1 && !manifest.0[0].dir), "请为多个文件选择系统文件夹");
            let id = engine.stage(&job.id, &hash, &dest)?;
            let (stop, stage_id, list) = (job.stop.clone(),id.clone(),manifest.clone());
            let (stage, (missing, bytes)) = spawn_blocking(move || {
                ensure!(!stop.is_cancelled(), "已中断");
                let stage = Stage::open_shared(&dest,&stage_id,list)?;
                let parts = stage.missing(&stop)?;
                Ok::<_,anyhow::Error>((Arc::new(stage),parts))
            }).await??;
            Ok::<_,anyhow::Error>((slot,id,stage,missing,bytes))
        }.await;
        match attempt {
            Ok(ready) => break ready,
            Err(error) if !job.stop.is_cancelled() => {
                job.update("confirm", |r| {
                    r.attempt += 1;
                    r.detail = format!("准备保存位置失败 · {error:#}。请重试或改用其他位置");
                })?;
            }
            Err(error) => return Err(error),
        }
    };
    let engine = &job.engine;
    let key = nonce();
    let grant = Grant { id:job.id.clone(),peer:ip.into(),stop:job.stop.clone(),stage:stage.clone(),
        remaining:Mutex::new(missing.iter().map(|p| (p.0,p.1)).collect()),
        write_error:Default::default(), failed:Default::default() };
    let grant = Arc::new(grant);
    let mut guard = Some(Guard(Arc::downgrade(engine),key.clone()));
    engine.grants.lock().insert(key.clone(),grant.clone());
    job.update("running", |r| r.done = total - bytes)?;
    io.write_u8(ACK).await?;
    let inline = cfg!(target_os="android") || bytes <= 32 * 1024 * 1024;
    json(&mut io,&Ready { key,missing,inline }).await?;
    let mut last = grant.remaining.lock().len();
    loop {
        let next = tokio::select! {
            _ = grant.failed.notified() => {
                bail!("{}",grant.write_error.get().context("写入分块失败")?);
            }
            v = timeout(Duration::from_secs(120),io.read_u8()) => v,
        };
        match next {
            Ok(Ok(COMPLETE)) => break,
            Ok(Ok(INLINE_PART)) if inline => {
                // No second TCP handshake and no further data grants.
                drop(guard.take());
                if let Err(e) = receive_part(engine, &grant, &mut io).await {
                    let _ = io.write_u8(0).await;
                    let _ = io.flush().await;
                    return Err(e);
                }
            }
            Ok(Ok(_)) => bail!("未正常结束"),
            Ok(Err(e)) => return Err(e).context("发送端已断开"),
            Err(_) => {
                let left = grant.remaining.lock().len();
                ensure!(left < last, "连续两分钟没有收到新分块");
                last = left;
            }
        }
    }
    drop(guard);
    ensure!(grant.remaining.lock().is_empty(), "分块未传完");
    job.update("checking", |_| {})?;
    let stop = job.stop.clone();
    let verified = spawn_blocking(move || { stage.verify(&stop)?; Ok::<_,anyhow::Error>(stage) }).await?;
    ensure!(!job.stop.is_cancelled(), "传输中断");
    // Android publication can block on DocumentsProvider. Keep the final
    // rename joined to this task so cancel cannot leave a detached publisher.
    let dest = match verified.and_then(|stage| tokio::task::block_in_place(|| stage.publish())) {
        Ok(dest) => dest,
        Err(e) => {
            let _ = io.write_u8(0).await;
            let _ = io.flush().await;
            return Err(e).context("校验或发布失败");
        }
    };
    engine.published(&stage_id)?;
    job.update("done", |r| { r.dest = dest; r.stage.clear(); })?;
    let _ = io.write_u8(SAVED).await;
    let _ = io.flush().await;
    Ok(())
}

async fn download(engine: &Engine, g: &Grant, mut io: wire::Server) -> Result<()> {
    loop { receive_part(engine,g,&mut io).await?; }
}

async fn receive_part<S: AsyncRead + AsyncWrite + Unpin>(
    engine: &Engine, g: &Grant, io: &mut S
) -> Result<()> {
    let part: Part = parse(io,64).await?;
    ensure!(g.remaining.lock().contains(&(part.0,part.1)), "无效分块");
    let (_,_,len,_) = g.stage.manifest.part(part)?;
    let _buffer = engine.buffers.acquire().await?;
    let data = recv(io,len).await?;
    let stage = g.stage.clone();
    // Propagate local failures to the controlling task, including when
    // talking to a legacy peer on a separate data connection.
    let write = spawn_blocking(move || stage.put(part,&data)).await
        .context("存储线程中断").and_then(|v| v).context("写入或校验分块失败");
    if let Err(e) = write {
        let _ = g.write_error.set(format!("{e:#}"));
        g.failed.notify_one();
        return Err(e);
    }
    if g.remaining.lock().remove(&(part.0,part.1)) {
        engine.progress(&g.id,len as u64)?;
    }
    io.write_u8(ACK).await?;
    io.flush().await?;
    Ok(())
}

pub async fn start(engine: Arc<Engine>, addr: SocketAddr, roots: Vec<PathBuf>, pass: Zeroizing<String>) -> Result<String> {
    ensure!(!roots.is_empty() && roots.iter().all(|p| p.is_absolute() || crate::documents::source(p)),"未选择文件");
    let lock = engine.channel.lock().await;
    let ch = lock.as_ref().context("请开启通道")?;
    ensure!(addr != ch.addr && ch.lan.allows(addr.ip()) && addr.port()!=0, "目标不在所选局域网内");
    let stop = ch.stop.child_token();
    let local = ch.lan.ip;
    let job = engine.create(addr,roots.clone(),stop.clone())?;
    let id = job.id.clone();
    drop(lock);
    tokio::spawn(async move {
        let result = tokio::select! {
            _ = stop.cancelled() => Err(anyhow::anyhow!("已断开")),
            res = upload(&job,addr,local,roots,pass) => res,
        };
        engine.finish(&job.id,result);
    });
    Ok(id)
}

async fn upload(job: &Job, addr: SocketAddr, local: Ipv4Addr, roots: Vec<PathBuf>, pass: Zeroizing<String>) -> Result<()> {
    let engine = &job.engine;
    let _slot = engine.next_slot(&job.id).await;
    job.update("scanning", |_| {})?;
    let token = job.stop.clone();
    let src = Arc::new(spawn_blocking(move || Source::scan(roots,&token)).await??);
    let total = src.manifest.validate()?;
    job.update("waiting", |r| r.total = total)?;
    let (mut io, pin) = wire::connect(local,addr,None).await?;
    json(&mut io,&Hello::Offer).await?;
    offer(job,io,src,pass,local,addr,&pin,total,|| async {
        let (stream,_) = wire::connect(local,addr,Some(&pin)).await?;
        Ok(Box::new(stream) as picker::Control)
    }).await
}

async fn offer<S: AsyncRead + AsyncWrite + Unpin + Send + 'static, F, Fut>(
    job: &Job, mut io: tokio_rustls::client::TlsStream<S>, src: Arc<Source>, pass: Zeroizing<String>,
    local: Ipv4Addr, addr: SocketAddr, pin: &[u8], total: u64, reconnect: F
) -> Result<()>
where F: Fn() -> Fut, Fut: std::future::Future<Output=Result<picker::Control>> {
    let engine = &job.engine;
    ensure!(timeout(Duration::from_secs(125),io.read_u8()).await?? == 1, "对方未验证");
    let binding = io.get_ref().1.export_keying_material([0u8;32], b"EXPORTER-Channel-Binding", Some(&[]))?;
    wire::authenticate(&mut io,true,&pass,binding).await?;
    drop(pass);
    job.update("offered", |_| {})?;
    json(&mut io,&src.manifest).await?;
    let supported = io.get_ref().1.alpn_protocol() == Some(wire::PICKER_PROTOCOL);
    let mut io = picker::wait_ready(job, Box::new(io), supported, reconnect).await?;
    let ready: Ready = parse(&mut io, MAX_META).await?;
    let mut bytes = 0u64;
    let mut seen = HashSet::new();
    for p in &ready.missing {
        ensure!(seen.insert((p.0,p.1)), "重复分块请求");
        bytes += src.manifest.part(*p)?.2 as u64;
    }
    job.update("running", |r| r.done = total - bytes)?;
    if ready.inline {
        for part in ready.missing {
            let _buffer = engine.buffers.acquire().await?;
            let file = src.clone();
            let data = spawn_blocking(move || file.read(part)).await??;
            engine.throttle(data.len() as u64).await;
            io.write_u8(INLINE_PART).await?;
            json(&mut io,&part).await?;
            send(&mut io,&data).await?;
            ensure!(timeout(wire::IDLE,io.read_u8()).await.context("等待接收端分块确认超时")?
                .context("收到分块确认前连接中断")? == ACK, "接收端未能写入分块，请查看接收端的保存位置和可用空间");
            engine.progress(&job.id,data.len() as u64)?;
        }
    } else {
        let queue = Arc::new(Mutex::new(VecDeque::from(ready.missing)));
        let mut workers = JoinSet::new();
        let mut target = if queue.lock().len() <= 1 { 1 } else { 2 };
        let retire = Arc::new(AtomicUsize::new(0));
        let mut baseline = 0.0;
        let mut sampling = target > 1;
        let mut last = Instant::now();
        let mut previous = bytes;
        let mut ticker = tokio::time::interval(Duration::from_secs(2));
        ticker.tick().await;
        loop {
            while workers.len() < target && !queue.lock().is_empty() {
                let (src,q,engine,key,pin,id) = (src.clone(),queue.clone(),engine.clone(),ready.key.clone(),pin.to_vec(),job.id.clone());
                let retire = retire.clone();
                workers.spawn(async move {
                    let (mut data,_) = wire::connect(local,addr,Some(&pin)).await?;
                    json(&mut data,&Hello::Data(key)).await?;
                    worker(data,src,q,engine,id,retire).await
                });
            }
            if workers.is_empty() { break; }
            tokio::select! {
                result = workers.join_next() => { result.context("工作线程退出")???; }
                _ = ticker.tick(), if sampling => {
                    let left = total - engine.jobs.lock().get(&job.id).context("任务中断")?.rec.done;
                    let rate = (previous - left) as f64 / last.elapsed().as_secs_f64();
                    if baseline == 0.0 && rate == 0.0 { last = Instant::now(); continue; }
                    if rate > baseline * 1.08 && target < 8 {
                        baseline = rate;
                        target *= 2;
                    } else {
                        if rate < baseline * 0.95 && target > 1 {
                            target /= 2;
                            retire.store(workers.len().saturating_sub(target),Ordering::Relaxed);
                        }
                        sampling = false;
                    }
                    last = Instant::now();
                    previous = left;
                }
                _ = io.read_u8() => bail!("接收端中断了传输，请查看接收端历史记录"),
            }
        }
    }
    job.update("checking", |_| {})?;
    io.write_u8(COMPLETE).await?;
    io.flush().await?;
    ensure!(timeout(LONG,io.read_u8()).await.context("等待最终校验超时")?
        .context("确认保存前接收端断开")? == SAVED, "接收端校验或保存失败，请查看接收端历史记录");
    Ok(())
}

async fn worker(mut io: Client, src: Arc<Source>, queue: Arc<Mutex<VecDeque<Part>>>,
                engine: Arc<Engine>, id: String, retire: Arc<AtomicUsize>) -> Result<()> {
    loop {
        if retire.try_update(Ordering::Relaxed, Ordering::Relaxed, |v| v.checked_sub(1)).is_ok() {
            return Ok(());
        }
        let part = queue.lock().pop_front();
        let Some(part) = part else { return Ok(()) };
        let _buffer = engine.buffers.acquire().await?;
        let source = src.clone();
        let data = spawn_blocking(move || source.read(part)).await??;
        let n = data.len() as u64;
        engine.throttle(n).await;
        json(&mut io,&part).await?;
        send(&mut io,&data).await?;
        ensure!(timeout(wire::IDLE,io.read_u8()).await?? == 1,"未收到分块确认");
        engine.progress(&id,n)?;
    }
}

#[cfg(test)]
impl Lan {
    pub fn test() -> Self {
        Self {ip:Ipv4Addr::LOCALHOST,mask:Ipv4Addr::new(255,0,0,0)}
    }
}

#[cfg(all(test, not(target_os = "android")))]
mod tests;
