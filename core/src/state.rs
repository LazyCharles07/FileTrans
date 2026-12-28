use anyhow::{ensure, Context, Result};
use parking_lot::Mutex;
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, HashMap, HashSet, VecDeque}, net::{Ipv4Addr, SocketAddr}, path::{Path, PathBuf},
    sync::Arc, time::{Duration, Instant},
};
use tokio::sync::{mpsc, Semaphore};
use tokio_util::sync::CancellationToken;
use zeroize::Zeroizing;
use crate::network::{Channel, Grant};

pub fn nonce() -> String { hex::encode(rand::random::<[u8;16]>()) }

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
pub struct Record {
    pub id: String,
    pub outgoing: bool,
    pub peer: String,
    pub title: String,
    pub status: String,
    pub detail: String,
    pub total: u64,
    pub done: u64,
    // Actual payload for this session. 'done' also counts verified old blocks.
    #[serde(default)]
    pub transferred: u64,
    #[serde(default)]
    pub transfer_ms: u64,
    pub roots: Vec<PathBuf>,
    pub dest: PathBuf,
    pub fingerprint: String,
    pub stage: String,
    #[serde(default)]
    pub single_file: bool,
    #[serde(default)]
    pub attempt: u32,
    #[serde(skip)]
    pub entries: Vec<String>,
}

pub enum Reply {
    Code(Zeroizing<String>),
    Accept(PathBuf),
    Picker(tokio::sync::oneshot::Sender<bool>),
}

pub struct Job {
    pub id: String,
    pub stop: CancellationToken,
    pub input: mpsc::Receiver<Reply>,
    pub engine: Arc<Engine>,
}

pub struct Live {
    pub rec: Record,
    pub tx: mpsc::Sender<Reply>,
    pub stop: CancellationToken,
    pub cancelled: bool,
    saved: Instant,
    transfer_start: Option<Instant>,
}

pub struct Engine {
    db: Mutex<Connection>,
    #[cfg(any(target_os="android",test))]
    private_home: PathBuf,
    pub jobs: Mutex<BTreeMap<String, Live>>,
    cleaning: Mutex<HashSet<String>>,
    pub channel: tokio::sync::Mutex<Option<Channel>>,
    pub peers: Mutex<BTreeMap<String, Value>>,
    pub warning: Mutex<String>,
    pub pending: Mutex<HashMap<String, crate::network::picker::Pending>>,
    pub grants: Mutex<HashMap<String, Arc<Grant>>>,
    pub failures: Mutex<HashMap<Ipv4Addr, (Instant,u32)>>,
    pub slots: Semaphore,
    queue: Mutex<VecDeque<String>>,
    changed: tokio::sync::Notify,
    pub buffers: Semaphore,
    pub speed_limit: Mutex<(u64, Instant)>,
}

impl Engine {
    pub fn init(dir: &Path) -> Result<Arc<Self>> {
        std::fs::create_dir_all(dir)?;
        let db = Connection::open(dir.join("transfers.sqlite"))?;
        db.execute_batch("PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS tasks(id TEXT PRIMARY KEY, body TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS partials(hash TEXT, dest TEXT, stage TEXT, PRIMARY KEY(hash,dest));")?;
        let engine = Arc::new(Self {
            #[cfg(any(target_os="android",test))]
            private_home: dir.join("Files"),
            cleaning: Mutex::default(),
            db: Mutex::new(db), jobs: Mutex::default(), channel: Default::default(),
            pending: Mutex::default(),
            peers: Mutex::default(), warning: Mutex::default(), grants: Mutex::default(),
            failures: Mutex::default(), slots: Semaphore::new(2), queue: Mutex::default(), changed: Default::default(), buffers: Semaphore::new(16),
            speed_limit: Mutex::new((0, Instant::now())),
        });
        for mut rec in engine.history()? {
            if !matches!(rec.status.as_str(), "done"|"interrupted"|"failed"|"cancelled") {
                rec.status = "interrupted".into();
                rec.detail = "应用已重启，需重新验证".into();
                engine.save(&rec)?;
            }
        }
        Ok(engine)
    }

    fn save(&self, r: &Record) -> Result<()> {
        self.db.lock().execute("INSERT OR REPLACE INTO tasks VALUES (?1,?2)",
            params![r.id,serde_json::to_string(r)?])?;
        Ok(())
    }

    pub fn history(&self) -> Result<Vec<Record>> {
        let db = self.db.lock();
        let mut stmt = db.prepare("SELECT body FROM tasks ORDER BY rowid DESC LIMIT 200")?;
        let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
        let mut records = vec![];
        for item in rows { records.push(serde_json::from_str(&item?)?); }
        Ok(records)
    }

    pub fn stage(&self, id: &str, hash: &str, dest: &Path) -> Result<String> {
        let mut jobs = self.jobs.lock();
        ensure!(!jobs.values().any(|v| v.rec.id != id && v.rec.fingerprint == hash && v.rec.dest == dest),
            "相同内容正在接收");
        let job = jobs.get_mut(id).context("任务已结束")?;
        let path = dest.to_str().context("目标路径无效")?;
        let db = self.db.lock();
        db.execute("INSERT OR IGNORE INTO partials VALUES (?1,?2,?3)", params![hash,path,nonce()])?;
        let stage: String = db.query_row("SELECT stage FROM partials WHERE hash=?1 AND dest=?2",
            params![hash,path], |r| r.get(0))?;
        ensure!(!self.cleaning.lock().contains(&stage), "正在清理之前的接收进度");
        // If a second location is selected, keep the original partial
        // reachable in history. Never discard a previously verified block.
        if !job.rec.stage.is_empty() && job.rec.stage != stage {
            let mut old = job.rec.clone();
            old.id = nonce();
            old.status = "interrupted".into();
            old.detail = "已改用其他保存位置，原位置的临时数据可单独清理".into();
            db.execute("INSERT OR REPLACE INTO tasks VALUES (?1,?2)",
                params![old.id,serde_json::to_string(&old)?])?;
        }
        job.rec.dest = dest.to_owned();
        job.rec.fingerprint = hash.into();
        job.rec.stage = stage.clone();
        drop(db);
        self.save(&job.rec)?;
        Ok(stage)
    }

    pub fn published(&self, stage: &str) -> Result<()> {
        let db = self.db.lock();
        db.execute("DELETE FROM partials WHERE stage=?1", [stage])?;
        db.execute("UPDATE tasks SET body=json_set(body,'$.stage','') WHERE json_extract(body,'$.stage')=?1", [stage])?;
        Ok(())
    }

    pub fn discard_partial(&self, id: &str) -> Result<()> {
        let jobs = self.jobs.lock();
        let rec = self.history()?.into_iter().find(|r| r.id == id).context("任务不存在")?;
        ensure!(!rec.outgoing && matches!(rec.status.as_str(), "interrupted" | "cancelled" | "failed"),
            "仅允许清理未完成的接收任务");
        let stage = &rec.stage;
        ensure!(stage.len() == 32 && stage.bytes().all(|c| c.is_ascii_hexdigit()),"没有可清理的数据");
        ensure!(!jobs.values().any(|j| j.rec.stage == *stage),"正在接收，请先暂停");
        let found: String = self.db.lock().query_row(
            "SELECT stage FROM partials WHERE hash=?1 AND dest=?2",
            params![rec.fingerprint,rec.dest.to_str()], |r| r.get(0))?;
        ensure!(found == *stage, "接收进度已变化");
        ensure!(self.cleaning.lock().insert(stage.clone()), "正在清理");
        // Android may need many resolver calls. Do not hold the live job
        // lock or a SQLite transaction across storage operations.
        drop(jobs);
        let result = self.remove_partial(&rec);
        self.cleaning.lock().remove(stage);
        result
    }

    fn remove_partial(&self, rec: &Record) -> Result<()> {
        let stage = &rec.stage;
        if crate::documents::destination(&rec.dest) {
            crate::documents::discard(stage, &rec.dest)?;
        } else {
            ensure!(rec.dest.canonicalize()? == rec.dest, "目标目录已变化");
            let partial = rec.dest.join(format!(".filetrans-{stage}.part"));
            match std::fs::remove_dir_all(partial) {
                Ok(()) => (),
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
                Err(e) => return Err(e.into()),
            }
        }
        let mut db = self.db.lock();
        let tx = db.transaction()?;
        let count = tx.execute("DELETE FROM partials WHERE stage=?1 AND dest=?2 AND hash=?3",
            params![stage,rec.dest.to_str(),rec.fingerprint])?;
        ensure!(count == 1, "这份临时数据已清理或已完成接收");
        tx.execute("UPDATE tasks SET body=json_set(body,'$.stage','') WHERE json_extract(body,'$.stage')=?1", [stage])?;
        tx.commit()?;
        Ok(())
    }

    pub fn create(self: &Arc<Self>, peer: SocketAddr, roots: Vec<PathBuf>, stop: CancellationToken) -> Result<Job> {
        let mut jobs = self.jobs.lock();
        ensure!(jobs.len() < 16 && !stop.is_cancelled(), "队列已满或通道关闭");
        let outgoing = !roots.is_empty();
        let title = if outgoing {
            roots[0].file_name().context("无效文件名")?.to_string_lossy().into_owned()
        } else { "接收请求".into() };
        let id = nonce();
        let rec = Record { id:id.clone(), title, peer:peer.to_string(), outgoing, roots,
            status: if outgoing { "queued" } else { "code" }.into(), ..Default::default() };
        let (tx,input) = mpsc::channel(1);
        self.save(&rec)?;
        if outgoing { self.queue.lock().push_back(id.clone()); }
        jobs.insert(id.clone(), Live { rec, tx, stop:stop.clone(), cancelled:false, saved:Instant::now(), transfer_start:None });
        Ok(Job { id, stop, input, engine:self.clone() })
    }

    pub fn prioritize(&self, id: &str) -> Result<()> {
        let mut q = self.queue.lock();
        let i = q.iter().position(|key| key == id).context("任务已开始")?;
        q.remove(i);
        q.push_front(id.to_string());
        self.changed.notify_waiters();
        Ok(())
    }

    pub async fn next_slot(&self, id: &str) -> tokio::sync::SemaphorePermit<'_> {
        loop {
            let pending = self.changed.notified();
            let first = self.queue.lock().front().is_some_and(|key| key == id);
            if !first {
                pending.await;
                continue;
            }
            // A receive permit may be released without a job finishing
            // (e.g. when a folder has to be chosen again).
            let permit = tokio::select! {
                _ = pending => continue,
                permit = self.slots.acquire() => permit.expect("engine never closes its semaphore"),
            };
            let mut q = self.queue.lock();
            if q.front().is_some_and(|key| key == id) {
                q.pop_front();
                self.changed.notify_waiters();
                return permit;
            }
        }
    }

    pub fn answer(&self, id: &str, reply: Reply) -> Result<()> {
        let jobs = self.jobs.lock();
        let j = jobs.get(id).context("请求已失效")?;
        ensure!(matches!((&reply,j.rec.status.as_str()), (Reply::Code(_),"code") | (Reply::Accept(_) | Reply::Picker(_),"confirm")),
            "任务状态已变化");
        j.tx.try_send(reply).map_err(|_| anyhow::anyhow!("已提交"))?;
        Ok(())
    }

    #[cfg(any(target_os="android",test))]
    pub fn pause_transfers(&self, user_stop: bool) {
        for live in self.jobs.lock().values() {
            // The system picker covers the activity. Ending a previous
            // background job must not discard this unaccepted offer.
            if user_stop || !matches!(live.rec.status.as_str(), "code" | "auth" | "confirm") {
                live.stop.cancel();
            }
        }
    }

    pub fn finish(&self, id: &str, result: Result<()>) {
        self.queue.lock().retain(|v| v != id);
        self.changed.notify_waiters();
        let mut jobs = self.jobs.lock();
        if let Some(mut j) = jobs.remove(id) {
            let r = &mut j.rec;
            r.entries.clear();
            if j.cancelled {
                r.status = "cancelled".into();
            } else if j.stop.is_cancelled() && result.is_err() {
                r.status = "interrupted".into();
                r.detail = "已暂停，续传需新口令".into();
            } else if let Err(err) = result {
                let step = match r.status.as_str() {
                    "scanning" => "读取源文件",
                    "auth" | "waiting" => "连接或验证",
                    "confirm" | "offered" => "等待确认",
                    "preparing" => "准备接收目录",
                    "running" => "传输分块",
                    "checking" => "校验和保存",
                    _ => "请求",
                };
                r.status = "failed".into();
                r.detail = format!("{step}失败 · {err:#}");
            } else {
                r.status = "done".into();
                r.done = r.total;
            }
            j.stop.cancel();
            if let Err(e) = self.save(r) { *self.warning.lock() = e.to_string(); }
            #[cfg(any(target_os="android",test))]
            if r.outgoing && r.status == "done" {
                for file in &r.roots {
                    let Some(parent) = file.parent() else { continue };
                    let Some(token) = parent.file_name().and_then(|n| n.to_str())
                        .and_then(|n| n.strip_prefix(".send-")) else { continue };
                    if parent.parent() == Some(self.private_home.as_path()) &&
                        token.len() == 36 && token.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-') &&
                        !jobs.values().any(|other| other.rec.roots.iter().any(|p| p.starts_with(parent))) &&
                        !parent.is_symlink() && parent.is_dir() {
                        if std::fs::remove_dir_all(parent).is_err() {
                            *self.warning.lock() = "发送完成，临时副本请到存储管理中清理".into();
                        }
                    }
                }
            }
        }
    }

    pub fn progress(&self, id: &str, n: u64) -> Result<()> {
        let mut jobs = self.jobs.lock();
        let j = jobs.get_mut(id).context("传输结束")?;
        j.rec.done = j.rec.done.saturating_add(n).min(j.rec.total);
        j.rec.transferred += n;
        if let Some(start) = j.transfer_start {
            j.rec.transfer_ms = start.elapsed().as_millis() as u64;
        }
        if j.saved.elapsed() > Duration::from_secs(1) {
            self.save(&j.rec)?;
            j.saved = Instant::now();
        }
        Ok(())
    }

    pub async fn throttle(&self, bytes: u64) {
        let at = {
            let mut state = self.speed_limit.lock();
            if state.0 == 0 { return; }
            let start = state.1.max(Instant::now());
            state.1 = start + Duration::from_secs_f64(bytes as f64 / state.0 as f64);
            start
        };
        tokio::time::sleep_until(at.into()).await;
    }

    pub async fn snapshot(&self) -> Value {
        let local = self.channel.lock().await.as_ref().map(|c| c.addr);
        let jobs = self.jobs.lock();
        let order = self.queue.lock();
        let mut active: Vec<_> = jobs.values().map(|j| {
            let mut v = json!(&j.rec);
            v["order"] = json!(order.iter().position(|key| key == &j.rec.id).map_or(0, |i| i+1));
            v["count"] = json!(j.rec.entries.len());
            v
        }).collect();
        active.sort_by_key(|v| v["order"].as_u64().unwrap_or_default());
        json!({"version":env!("CARGO_PKG_VERSION"),"local":local,"tasks":active,"peers":self.peers.lock().values().collect::<Vec<_>>(),
            "warning":self.warning.lock().as_str()})
    }
}

impl Job {
    pub fn update(&self, status: &str, f: impl FnOnce(&mut Record)) -> Result<()> {
        let mut jobs = self.engine.jobs.lock();
        let j = jobs.get_mut(&self.id).context("任务已结束")?;
        if status == "running" {
            j.transfer_start = Some(Instant::now());
        } else if let Some(start) = j.transfer_start.take() {
            j.rec.transfer_ms = start.elapsed().as_millis() as u64;
        }
        j.rec.status = status.to_owned();
        f(&mut j.rec);
        self.engine.save(&j.rec)
    }

    pub async fn reply(&mut self) -> Result<Reply> {
        let confirm = self.engine.jobs.lock().get(&self.id).is_some_and(|j| j.rec.status == "confirm");
        let seconds = if confirm { 600 } else { 120 };
        tokio::time::timeout(Duration::from_secs(seconds), self.input.recv()).await
            .context(if confirm { "等待选择保存位置超时" } else { "等待口令超时" })?.context("已取消")
    }
}
