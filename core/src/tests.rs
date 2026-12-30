use super::{files::*, network, state::{Engine, Reply}, wire};
use std::{fs, path::Path, sync::Arc, time::Duration};
use tempfile::tempdir;
use tokio_util::sync::CancellationToken;
use anyhow::Result;

fn sample(root: &Path) -> Result<Source> {
    let dir = root.join("资料");
    fs::create_dir_all(dir.join("空文件夹"))?;
    fs::write(dir.join("a.bin"), vec![42u8;BLOCK+2])?;
    fs::write(dir.join("empty"), [])?;
    #[cfg(unix)]
    if !dir.join("link").is_symlink() { std::os::unix::fs::symlink("/etc",dir.join("link"))?; }
    Source::scan(vec![dir],&CancellationToken::new())
}

#[test]
fn restart_rechecks_existing_parts() -> Result<()> {
    let dir = tempdir()?;
    let cancel = CancellationToken::new();
    let src = sample(dir.path())?;
    assert_eq!(src.manifest.0.len(),4);
    let hash = src.manifest.fingerprint()?;
    let db = Engine::init(dir.path())?;
    let job = db.create("127.0.0.1:3".parse()?,vec![],cancel.clone())?;
    let id = db.stage(&job.id,&hash,dir.path())?;
    let stage = Stage::open(dir.path(),&id,sample(dir.path())?.manifest)?;
    let (parts,n) = stage.missing(&cancel)?;
    assert_eq!((parts.len(),n),(2,BLOCK as u64+2));
    assert!(stage.put(parts[0],&vec![0;BLOCK]).is_err());
    stage.put(parts[0],&src.read(parts[0])?)?;
    drop(stage);
    drop(job);
    drop(db);
    let db = Engine::init(dir.path())?;
    assert_eq!(db.history()?[0].status,"interrupted");
    let j = db.create("127.0.0.1:4".parse()?,vec![],cancel.clone())?;
    assert_eq!(id,db.stage(&j.id,&hash,dir.path())?);
    let stage = Stage::open(dir.path(),&id,src.manifest)?;
    let (left,n) = stage.missing(&cancel)?;
    assert_eq!((left.len(),n),(1,2));
    stage.put(left[0],&[42,42])?;
    stage.verify(&cancel)?;
    let output = stage.publish()?;
    assert!(output.join("资料/空文件夹").is_dir());
    assert!(output.join("资料/empty").is_file());
    Ok(())
}

#[test]
fn reject_unsafe_names_and_links() -> Result<()> {
    for name in ["/etc","../x","a/../b","a\\b","a//b","a\0b",".","..",""] {
        let list = Manifest(vec![Entry {name:name.into(),dir:true,size:0,hashes:vec![],whole:String::new()}]);
        assert!(list.validate().is_err());
    }
    let d = tempdir()?;
    let id = super::state::nonce();
    #[cfg(windows)]
    fs::write(d.path().join(format!(".filetrans-{id}.part")), [])?;
    #[cfg(unix)]
    std::os::unix::fs::symlink(d.path(),d.path().join(format!(".filetrans-{id}.part")))?;
    assert!(Stage::open(d.path(),&id,sample(d.path())?.manifest).is_err());
    Ok(())
}

#[tokio::test]
async fn both_proofs_are_required() {
    for (password,binding,ok) in [("123456",1,true),("654321",1,false),("123456",2,false)] {
        let (mut a,mut b) = tokio::io::duplex(1024);
        let (s,r) = tokio::join!(
            wire::authenticate(&mut a,true,"123456",[1;32]),
            wire::authenticate(&mut b,false,password,[binding;32]));
        assert_eq!((s.is_ok(),r.is_ok()), (ok,ok));
    }
}

#[cfg(windows)]
#[test]
fn windows_rejects_ambiguous_names_before_writing() {
    let folder = |name: &str| Entry {
        name: name.into(), dir: true, size: 0, hashes: vec![], whole: String::new(),
    };
    for name in ["aux.txt", "COM1", "lpt².doc", "Nul .bin", "con", "a.", "a ", "x|y",
        "a?b", "a*b", "a<b", "a>b", "x:y", "a\"b", "CONOUT$"] {
        assert!(Manifest(vec![folder(name)]).validate().is_err(), "{name}");
    }
    assert!(Manifest(vec![folder("资料"), folder("资料/A"), folder("资料/a")]).validate().is_err());
    assert!(Manifest(vec![folder("COM10"), folder("auxiliary")]).validate().is_ok());
}

#[cfg(windows)]
#[test]
fn windows_resume_rejects_hard_links() -> Result<()> {
    let dir = tempdir()?;
    let id = super::state::nonce();
    let partial = dir.path().join(format!(".filetrans-{id}.part")).join("资料");
    fs::create_dir_all(&partial)?;
    let original = dir.path().join("original");
    fs::write(&original, b"keep")?;
    fs::hard_link(&original, partial.join("a.bin"))?;
    let stage = Stage::open(dir.path(), &id, sample(dir.path())?.manifest)?;
    assert!(stage.missing(&CancellationToken::new()).is_err());
    assert_eq!(fs::read(original)?, b"keep");
    Ok(())
}

#[test]
fn publish_never_replaces_existing_directory_or_file() -> Result<()> {
    let dir = tempdir()?;
    let target = dir.path().canonicalize()?;
    let id = super::state::nonce();
    let label = format!("FileTrans-{}", &id[..8]);
    fs::create_dir(target.join(&label))?;
    let file = target.join(format!("{label} (1)"));
    fs::write(&file, b"keep")?;
    let cancel = CancellationToken::new();
    let empty = target.join("空目录");
    fs::create_dir(&empty)?;
    let src = Source::scan(vec![empty], &cancel)?;
    let stage = Stage::open(&target, &id, src.manifest)?;
    stage.missing(&cancel)?;
    stage.verify(&cancel)?;
    let published = stage.publish()?;
    assert_eq!(published, target.join(format!("{label} (2)")));
    assert!(published.join("空目录").is_dir());
    assert!(target.join(label).is_dir());
    assert_eq!(fs::read(file)?, b"keep");
    Ok(())
}

async fn wait(engine: &Arc<Engine>, status: &str) -> Result<String> {
    for _ in 0..400 {
        if status == "done" {
            if let Some(r) = engine.history()?.iter().find(|r| r.status == status) {
                return Ok(r.id.clone());
            }
        } else if let Some((k,_)) = engine.jobs.lock().iter().find(|(_,j)| j.rec.status == status) {
            return Ok(k.clone());
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    anyhow::bail!("timeout waiting for {status}: {:?}",engine.history()?)
}

#[tokio::test(flavor="multi_thread",worker_threads=4)]
async fn loopback_transfer() -> Result<()> {
    let from = tempdir()?;
    let to = tempdir()?;
    sample(from.path())?;
    let a = Engine::init(from.path())?;
    let b = Engine::init(to.path())?;
    let lan = network::Lan::test();
    let receiver = network::open(b.clone(),lan,"to").await?;
    *a.channel.lock().await = Some(network::open(a.clone(),lan,"from").await?);
    network::start(a.clone(),receiver.addr,vec![from.path().join("资料")],"123456".to_string().into()).await?;
    let id = wait(&b,"code").await?;
    assert!(b.jobs.lock()[&id].rec.entries.is_empty());
    b.answer(&id,Reply::Code("123456".to_string().into()))?;
    wait(&b,"confirm").await?;
    assert!(!to.path().join("资料").exists());
    b.answer(&id,Reply::Accept(to.path().into()))?;
    wait(&b,"done").await?;
    wait(&a,"done").await?;
    let dest = &b.history()?[0].dest;
    assert_eq!(fs::read(dest.join("资料/a.bin"))?,vec![42;BLOCK+2]);
    receiver.shutdown().await;
    a.channel.lock().await.take().unwrap().shutdown().await;
    Ok(())
}

#[test]
fn partial_cleanup_is_scoped_to_one_ledger_entry() -> Result<()> {
    let dir = tempdir()?;
    let db = Engine::init(dir.path())?;
    let j = db.create("127.0.0.1:4".parse()?,vec![],CancellationToken::new())?;
    let id = db.stage(&j.id,"test",&dir.path().canonicalize()?)?;
    let temp = dir.path().join(format!(".filetrans-{id}.part"));
    fs::create_dir(&temp)?;
    fs::write(dir.path().join("keep"),"original")?;
    assert!(db.discard_partial(&j.id).is_err());
    j.stop.cancel();
    db.finish(&j.id,Err(anyhow::anyhow!("cancel")));
    db.discard_partial(&j.id)?;
    assert!(!temp.exists());
    assert!(db.discard_partial(&j.id).is_err());
    assert_eq!(fs::read(dir.path().join("keep"))?,b"original");
    Ok(())
}

#[tokio::test(flavor="multi_thread",worker_threads=4)]
async fn close_during_auth_stops_listener_and_never_writes_files() -> Result<()> {
    let from = tempdir()?;
    let to = tempdir()?;
    let file = from.path().join("private.txt");
    fs::write(&file,"sample")?;
    let a = Engine::init(from.path())?;
    let b = Engine::init(to.path())?;
    let lan = network::Lan::test();
    let receiver = network::open(b.clone(),lan,"to").await?;
    let addr = receiver.addr;
    *a.channel.lock().await = Some(network::open(a.clone(),lan,"from").await?);
    network::start(a.clone(),addr,vec![file],"Secret123".to_string().into()).await?;
    wait(&b,"code").await?;
    receiver.shutdown().await;
    assert!(tokio::net::TcpStream::connect(addr).await.is_err());
    assert!(!to.path().join("private.txt").exists());
    for _ in 0..100 {
        if b.jobs.lock().is_empty() && a.jobs.lock().is_empty() { break; }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert!(b.jobs.lock().is_empty() && a.jobs.lock().is_empty());
    assert_eq!(b.history()?[0].status,"interrupted");
    a.channel.lock().await.take().unwrap().shutdown().await;
    Ok(())
}

#[tokio::test]
async fn queue_reorders_and_cancel_releases_turn() -> Result<()> {
    let dir = tempdir()?;
    let db = Engine::init(dir.path())?;
    let mut jobs = vec![];
    for _ in 0..4 {
        jobs.push(db.create("127.0.0.1:4".parse()?,vec![dir.path().into()],CancellationToken::new())?);
    }
    let a = db.next_slot(&jobs[0].id).await;
    let _b = db.next_slot(&jobs[1].id).await;
    db.prioritize(&jobs[3].id)?;
    assert!(tokio::time::timeout(Duration::from_millis(10),db.next_slot(&jobs[3].id)).await.is_err());
    drop(a);
    db.finish(&jobs[0].id,Ok(()));
    let _next = tokio::time::timeout(Duration::from_secs(1),db.next_slot(&jobs[3].id)).await?;
    db.finish(&jobs[2].id,Err(anyhow::anyhow!("cancel")));
    assert!(db.prioritize(&jobs[2].id).is_err());
    Ok(())
}

#[test]
fn only_successful_last_sender_removes_its_compatibility_cache() -> Result<()> {
    let temp = tempdir()?;
    let engine = Engine::init(temp.path())?;
    let home = temp.path().join("Files");
    let cache = home.join(".send-12345678-1234-1234-1234-123456789012");
    let original = home.join("导入-12345678");
    fs::create_dir_all(&cache)?;
    fs::create_dir(&original)?;
    fs::write(original.join("file"), b"original")?;
    fs::write(cache.join("file"), b"temporary")?;
    let send = || engine.create("127.0.0.1:3".parse()?,
        vec![cache.join("file"), original.join("file")], CancellationToken::new());
    let one = send()?;
    let two = send()?;
    engine.finish(&one.id, Ok(()));
    assert!(cache.exists());
    engine.finish(&two.id, Err(anyhow::anyhow!("interrupted")));
    assert!(cache.exists());
    let retry = send()?;
    engine.finish(&retry.id, Ok(()));
    assert!(!cache.exists());
    assert_eq!(fs::read(original.join("file"))?, b"original");
    Ok(())
}

#[test]
fn old_private_history_survives_the_upgrade() -> Result<()> {
    let record: super::state::Record = serde_json::from_value(serde_json::json!({
        "id":"a", "outgoing":false, "peer":"127.0.0.1:3", "title":"文件", "status":"interrupted",
        "detail":"", "total":123, "done":10, "roots":[], "dest":"/private/Files",
        "fingerprint":"old", "stage":"oldstage"
    }))?;
    assert!(!record.single_file);
    assert_eq!(record.dest, Path::new("/private/Files"));
    assert_eq!(record.stage, "oldstage");
    Ok(())
}

#[tokio::test]
async fn releasing_a_receive_slot_wakes_a_queued_sender() -> Result<()> {
    let dir = tempdir()?;
    let engine = Engine::init(dir.path())?;
    let _other = engine.slots.acquire().await?;
    let preparing = engine.slots.acquire().await?;
    let send = engine.create("127.0.0.1:4".parse()?,vec![dir.path().into()],CancellationToken::new())?;
    let ready = engine.next_slot(&send.id);
    tokio::pin!(ready);
    assert!(tokio::time::timeout(Duration::from_millis(10), &mut ready).await.is_err());
    // A failed preparation returns to confirmation, without Engine::finish.
    drop(preparing);
    let _slot = tokio::time::timeout(Duration::from_millis(150), ready).await?;
    Ok(())
}
