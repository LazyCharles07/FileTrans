use super::*;
use crate::documents::RESOLVER;
use serde_json::json;
use std::{fs, fs::OpenOptions, path::Path};

#[test]
fn legacy_ready_does_not_enable_inline() -> Result<()> {
    let ready: Ready = serde_json::from_value(json!({"key":"token","missing":[[0,1]]}))?;
    assert!(!ready.inline);
    Ok(())
}

// Only the Android ContentResolver is substituted. Exercise real TLS,
// authentication, manifests, document handles, SQLite, file I/O and ACKs.
#[derive(Clone, Copy, PartialEq)]
enum Scenario {
    Folder,
    FirstWriteFails,
    ResumeDownload,
    PickerDisconnected,
    PickerFastAccept,
}

fn run_transfer(scenario: Scenario) -> Result<()> {
    let single = scenario == Scenario::ResumeDownload;
    let read_only = scenario == Scenario::FirstWriteFails;
    let dir = tempfile::tempdir()?;
    let root = dir.path().to_owned();
    let sample = if let Some(path) = std::env::var_os("FILETRANS_SAMPLE") {
        PathBuf::from(path)
    } else {
        let path = root.join("样本");
        fs::create_dir_all(path.join("子目录"))?;
        fs::create_dir(path.join("空目录"))?;
        fs::write(path.join("零字节.bin"), [])?;
        fs::write(path.join("子目录/hello world.txt"), [4; 32])?;
        fs::write(path.join("payload.bin"), vec![7; 8 * 1024 * 1024 + 37])?;
        path
    };
    let published = root.join("received");
    let output = published.clone();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(3)
        .enable_all()
        .on_thread_start(move || {
            let output = output.clone();
            let stage = output.with_file_name("pending");
            RESOLVER.with(|slot| {
                *slot.borrow_mut() = Some(Box::new(move |request| {
                    Ok(match request["op"].as_str().unwrap() {
                        "begin" if single => {
                            assert_eq!(request["dest"], "ftdownloads");
                            assert_eq!(request["label"], "payload.bin");
                            ensure!(stage.is_file());
                            json!({})
                        }
                        "begin" => {
                            ensure!(request["dest"] == "fttree:ok/接收", "授权失效");
                            fs::create_dir_all(&stage)?;
                            json!({})
                        }
                        "entry" => {
                            let file = if single {
                                assert_eq!(request["path"], "");
                                stage.clone()
                            } else {
                                stage.join(request["path"].as_str().unwrap())
                            };
                            let create = request["create"] == true;
                            if request["dir"] == true {
                                if create {
                                    fs::create_dir_all(&file)?;
                                }
                                ensure!(file.is_dir());
                                json!({})
                            } else {
                                let mut handle = OpenOptions::new()
                                    .read(true)
                                    .write(true)
                                    .create(create)
                                    .truncate(false)
                                    .open(&file)?;
                                if read_only && file.ends_with("payload.bin") {
                                    handle.set_len(8 * 1024 * 1024 + 37)?;
                                    handle = fs::File::open(file)?;
                                }
                                json!({"fd":crate::documents::test_handle(handle)})
                            }
                        }
                        "publish" if single => {
                            fs::rename(&stage, &output)?;
                            json!({"result":"ftopen:f/ok/Download/FileTrans/payload.bin"})
                        }
                        "publish" => {
                            fs::rename(&stage, &output)?;
                            json!({"result":"ftopen:d/ok/接收/样本"})
                        }
                        _ => bail!("unexpected resolver operation"),
                    })
                }))
            });
        })
        .build()?;
    runtime.block_on(runtime.spawn(async move {
        let local = Ipv4Addr::LOCALHOST;
        let addr = (local, 12345).into();
        let a = Engine::init(&root.join("a"))?;
        let roots = vec![if single {
            sample.join("payload.bin")
        } else {
            sample.clone()
        }];
        let sender = a.create(addr, roots.clone(), CancellationToken::new())?;
        let src = Arc::new(Source::scan(roots, &sender.stop)?);
        let total = src.manifest.validate()?;
        assert_eq!(total, if single { 8_388_645 } else { 8_388_677 });
        if single {
            let old = Engine::init(&root.join("b"))?;
            let prior = old.create(addr, vec![], CancellationToken::new())?;
            old.stage(
                &prior.id,
                &src.manifest.fingerprint()?,
                Path::new("ftdownloads"),
            )?;
            fs::write(root.join("pending"), src.read(Part(0, 0))?)?;
            prior.stop.cancel();
            old.finish(&prior.id, Err(anyhow::anyhow!("interrupted")));
        }
        let b = Engine::init(&root.join("b"))?;
        let mut receiver = b.create(addr, vec![], CancellationToken::new())?;
        sender.update("waiting", |r| r.total = total)?;
        let id = receiver.id.clone();
        let listener = wire::Listener::new()?;
        let (a1, mut bridge1) = tokio::io::duplex(65536);
        let (mut bridge2, b1) = tokio::io::duplex(65536);
        let mut proxy =
            tokio::spawn(
                async move { tokio::io::copy_bidirectional(&mut bridge1, &mut bridge2).await },
            );
        let (client, server) = listener.test_pair(a1, b1).await?;
        let picker = matches!(
            scenario,
            Scenario::PickerDisconnected | Scenario::PickerFastAccept
        );
        let attempts = AtomicUsize::new(0);
        let connected = Arc::new(AtomicUsize::new(0));
        let reconnected = Arc::new(tokio::sync::Notify::new());
        let reconnect = || async {
            ensure!(picker, "unexpected reconnect");
            if attempts.fetch_add(1, Ordering::Relaxed) == 0 {
                return Err(std::io::Error::from(std::io::ErrorKind::ConnectionRefused).into());
            }
            let (c, d) = tokio::io::duplex(65536);
            let (client, mut server) = listener.test_pair(c, d).await?;
            let (b, connected) = (b.clone(), connected.clone());
            let reconnected = reconnected.clone();
            tokio::spawn(async move {
                let Hello::Resume(key) = parse(&mut server, 256).await.unwrap() else {
                    panic!()
                };
                assert!(!serde_json::to_string(&b.history().unwrap())
                    .unwrap()
                    .contains(&key));
                picker::reconnect(&b, local.into(), &key, Box::new(server)).await;
                connected.fetch_add(1, Ordering::Relaxed);
                reconnected.notify_one();
            });
            Ok(Box::new(client) as picker::Control)
        };
        let code = || Zeroizing::new("abc123".to_owned());
        let reply = async {
            assert!(b.jobs.lock()[&id].rec.entries.is_empty());
            b.answer(&id, Reply::Code(code()))?;
            let destinations: &[&str] = if single {
                &["ftdownloads"]
            } else {
                &["fttree:bad/失效", "fttree:ok/接收"]
            };
            for (attempt, dest) in destinations.iter().enumerate() {
                loop {
                    let record = b.jobs.lock()[&id].rec.clone();
                    if record.status == "confirm" && record.attempt == attempt as u32 {
                        assert_eq!(record.entries.len(), if single { 1 } else { 6 });
                        if attempt > 0 {
                            assert!(record.detail.contains("授权失效"));
                        }
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(5)).await;
                }
                if picker {
                    for _ in 0..2 {
                        let (tx, rx) = tokio::sync::oneshot::channel();
                        b.answer(&id, Reply::Picker(tx))?;
                        assert!(rx.await?);
                        assert_eq!(b.pending.lock().len(), 1);
                    }
                    if attempt == 0 {
                        // abort() only requests cancellation. Wait for both proxy
                        // endpoints to drop so the resume probe cannot race through
                        // the old connection and lose its ACK during teardown.
                        proxy.abort();
                        assert!((&mut proxy).await.unwrap_err().is_cancelled());
                        if scenario == Scenario::PickerDisconnected {
                            reconnected.notified().await;
                        } else {
                            assert_eq!(connected.load(Ordering::Relaxed), 0);
                        }
                        assert_eq!(b.jobs.lock()[&id].rec.status, "confirm");
                        assert!(!root.join("pending").exists());
                    }
                }
                assert!(!published.exists());
                b.answer(&id, Reply::Accept(PathBuf::from(dest)))?;
            }
            Ok::<_, anyhow::Error>(())
        };
        let (sent, received, answered) = timeout(Duration::from_secs(15), async {
            tokio::join!(
                offer(
                    &sender,
                    client,
                    src,
                    code(),
                    local,
                    addr,
                    &[],
                    total,
                    reconnect
                ),
                receive(&mut receiver, server, local),
                reply
            )
        })
        .await?;
        answered?;
        if read_only {
            assert!(sent.unwrap_err().to_string().contains("未能写入分块"));
            let err = received.unwrap_err();
            b.finish(&id, Err(err));
            let record = &b.history()?[0];
            assert!(record.detail.contains("写入或校验分块失败"));
            assert_eq!(record.status, "failed");
            assert!(!record.stage.is_empty());
            assert!(!published.exists());
        } else {
            received?;
            sent?;
            let actual = if single {
                total - crate::files::BLOCK as u64
            } else {
                total
            };
            assert_eq!(a.jobs.lock()[&sender.id].rec.transferred, actual);
            assert_eq!(b.jobs.lock()[&id].rec.transferred, actual);
            assert_eq!(a.jobs.lock()[&sender.id].rec.done, total);
            assert_eq!(b.jobs.lock()[&id].rec.done, total);
            a.finish(&sender.id, Ok(()));
            b.finish(&id, Ok(()));
            assert_eq!(b.history()?[0].status, "done");
            if single {
                assert_eq!(
                    b.history()?[0].dest,
                    Path::new("ftopen:f/ok/Download/FileTrans/payload.bin")
                );
                assert!(b.history()?[1].stage.is_empty());
                assert_eq!(fs::read(sample.join("payload.bin"))?, fs::read(&published)?);
            } else {
                assert_eq!(b.history()?[0].dest, Path::new("ftopen:d/ok/接收/样本"));
                for path in ["payload.bin", "子目录/hello world.txt", "零字节.bin"] {
                    assert_eq!(
                        fs::read(sample.join(path))?,
                        fs::read(published.join(path))?
                    );
                }
                assert!(published.join("空目录").is_dir());
            }
        }
        assert!(b.pending.lock().is_empty());
        assert_eq!(connected.load(Ordering::Relaxed), usize::from(picker));
        assert!(b.grants.lock().is_empty());
        Ok(())
    }))?
}

#[test]
fn inline_folder_reselect_after_storage_error() -> Result<()> {
    run_transfer(Scenario::Folder)
}

#[test]
fn inline_first_write_error_reaches_both_peers() -> Result<()> {
    run_transfer(Scenario::FirstWriteFails)
}

#[test]
fn inline_single_download_after_restart() -> Result<()> {
    run_transfer(Scenario::ResumeDownload)
}

#[test]
fn picker_disconnect_before_accept_recovers_original_offer() -> Result<()> {
    run_transfer(Scenario::PickerDisconnected)
}

#[tokio::test]
async fn pending_picker_rejects_other_peers_and_expires_on_stop() -> Result<()> {
    let root = tempfile::tempdir()?;
    let engine = Engine::init(root.path())?;
    let ip = Ipv4Addr::LOCALHOST;
    let mut job = engine.create((ip, 1234).into(), vec![], CancellationToken::new())?;
    job.update("confirm", |_| {})?;
    let id = job.id.clone();
    let (mut client, server) = wire::memory_pair().await?;
    let (open, opened) = tokio::sync::oneshot::channel();
    engine.answer(&id, Reply::Picker(open))?;
    let stop = job.stop.clone();
    let receiver = tokio::spawn(async move {
        tokio::select! {
            _ = stop.cancelled() => (),
            _ = picker::choose(&mut job, Box::new(server),ip,true) => panic!("unexpected accept"),
        }
    });
    client.read_u8().await?;
    let key = String::from_utf8(recv(&mut client, 32).await?)?;
    client.write_u8(ACK).await?;
    client.flush().await?;
    assert!(opened.await?);
    engine.pause_transfers(false);
    assert!(!engine.jobs.lock()[&id].stop.is_cancelled());
    for addr in [Ipv4Addr::new(127, 0, 0, 2), ip] {
        if addr == ip {
            engine.pause_transfers(true);
        }
        let (mut tx, rx) = wire::memory_pair().await?;
        picker::reconnect(&engine, addr.into(), &key, Box::new(rx)).await;
        assert_eq!(timeout(Duration::from_secs(1), tx.read_u8()).await??, 0);
    }
    receiver.await?;
    assert!(engine.pending.lock().is_empty());
    assert!(engine.jobs.lock()[&id].rec.stage.is_empty());
    Ok(())
}

#[test]
fn picker_accept_while_connection_is_still_recovering() -> Result<()> {
    run_transfer(Scenario::PickerFastAccept)
}
