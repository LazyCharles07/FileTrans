use crate::{network, state::{Engine, Reply}};
use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};
use std::{net::Ipv4Addr, path::PathBuf, sync::{Arc, OnceLock}};
use zeroize::Zeroizing;

static ENGINE: OnceLock<Arc<Engine>> = OnceLock::new();
static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();

fn text<'a>(v: &'a Value, key: &str) -> Result<&'a str> {
    v[key].as_str().with_context(|| format!("缺少参数 {key}"))
}

fn code(v: &Value) -> Result<Zeroizing<String>> {
    let code = text(v,"code")?;
    ensure!((6..=64).contains(&code.len()) && code.bytes().all(|b| b.is_ascii_alphanumeric()),
        "请输入 6 至 64 位数字或英文字母");
    Ok(Zeroizing::new(code.to_string()))
}

async fn call(v: Value) -> Result<Value> {
    let op = text(&v,"op")?;
    if op == "init" {
        if ENGINE.get().is_none() {
            let _ = ENGINE.set(Engine::init(std::path::Path::new(text(&v,"home")?))?);
        }
        return Ok(Value::Null);
    }
    let e = ENGINE.get().context("传输引擎未初始化")?;
    match op {
        "interfaces" => return Ok(json!(network::interfaces()?)),
        "open" => {
            let ip: Ipv4Addr = text(&v,"ip")?.parse()?;
            let lan = network::interfaces()?.into_iter().find(|l| l.ip == ip).context("网络不可用")?;
            let mut channel = e.channel.lock().await;
            ensure!(channel.is_none(),"已开启");
            *channel = Some(network::open(e.clone(),lan,text(&v,"name")?).await?);
        }
        "close" => {
            let mut channel = e.channel.lock().await;
            if let Some(ch) = channel.take() { ch.shutdown().await; }
        }
        "state" => return Ok(e.snapshot().await),
        "entries" => {
            let jobs = e.jobs.lock();
            let job = jobs.get(text(&v,"id")?).context("任务已结束")?;
            ensure!(job.rec.status == "confirm", "尚未验证");
            return Ok(json!(job.rec.entries));
        }
        "history" => return Ok(json!(e.history()?)),
        "send" => {
            let addr = text(&v,"addr")?.parse()?;
            let files = serde_json::from_value(v["paths"].clone())?;
            return Ok(json!(network::start(e.clone(),addr,files,code(&v)?).await?));
        }
        "code" => e.answer(text(&v,"id")?,Reply::Code(code(&v)?))?,
        "picker" => {
            let (tx, rx) = tokio::sync::oneshot::channel();
            e.answer(text(&v,"id")?,Reply::Picker(tx))?;
            return Ok(json!(rx.await.context("连接已中断，请重新发起传输")?));
        }
        "accept" => {
            let mut dest = PathBuf::from(text(&v,"dest")?);
            if !crate::documents::destination(&dest) {
                dest = dest.canonicalize()?;
                ensure!(dest.is_dir(), "保存位置不可用");
            }
            e.answer(text(&v,"id")?,Reply::Accept(dest))?;
        }
        "pause" | "cancel" => {
            let mut jobs = e.jobs.lock();
            let job = jobs.get_mut(text(&v,"id")?).context("任务已结束")?;
            job.cancelled = op == "cancel";
            job.stop.cancel();
        }
        "prioritize" => e.prioritize(text(&v,"id")?)?,
        "discard" => e.discard_partial(text(&v,"id")?)?,
        "limit" => {
            let n = v["mib"].as_u64().context("无效限速")?;
            ensure!(n <= 10000, "无效限速");
            *e.speed_limit.lock() = (n*1024*1024,std::time::Instant::now());
        }
        _ => anyhow::bail!("未知命令"),
    }
    Ok(Value::Null)
}

// FRB dispatches this ordinary (non-sync) function off the Flutter UI isolate.
pub fn command(input: String) -> String {
    let input = Zeroizing::new(input);
    let runtime = RUNTIME.get_or_init(|| tokio::runtime::Runtime::new().expect("Tokio"));
    let result = serde_json::from_str(&input).map_err(anyhow::Error::from)
        .and_then(|v| runtime.block_on(call(v)));
    match result {
        Ok(data) => json!({"data":data}),
        Err(error) => json!({"error":format!("{error:#}")}),
    }.to_string()
}

#[cfg(target_os="android")]
mod android {
    use super::*;
    use std::ffi::c_void;

    #[no_mangle]
    pub unsafe extern "system" fn Java_org_filetrans_filetrans_Transfer_bindStorage(
        env: *mut c_void, instance: *mut c_void,
    ) -> u8 {
        (crate::documents::jni::ft_bind(env, instance) != 0) as u8
    }

    #[no_mangle]
    pub extern "system" fn Java_org_filetrans_filetrans_Transfer_progress(
        _: *mut c_void, _: *mut c_void,
    ) -> i32 {
        let Some(engine) = ENGINE.get() else { return -1 };
        let jobs = engine.jobs.lock();
        if jobs.is_empty() { return -1; }
        let mut total = 0u128;
        let mut done = 0u128;
        for job in jobs.values() {
            total += job.rec.total as u128;
            done += job.rec.done as u128;
        }
        if total == 0 { 0 } else { (done*100 / total) as i32 }
    }

    #[no_mangle]
    pub extern "system" fn Java_org_filetrans_filetrans_Transfer_pause(
        _: *mut c_void, _: *mut c_void, user_stop: u8,
    ) {
        if let Some(engine) = ENGINE.get() {
            engine.pause_transfers(user_stop != 0);
        }
    }
}
