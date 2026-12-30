// Local handles never enter the manifest or the wire protocol. Only the
// Android resolver can turn one into an owned descriptor in this process.
use anyhow::{ensure, Context, Result};
use parking_lot::Mutex;
use serde_json::{json, Value};
use std::{
    fs::File,
    path::{Path, PathBuf},
};

pub fn source(p: &Path) -> bool {
    cfg!(any(target_os = "android", test)) && p.to_str().is_some_and(|s| s.starts_with("ftsrc:"))
}

pub fn destination(p: &Path) -> bool {
    cfg!(any(target_os = "android", test))
        && p.to_str()
            .is_some_and(|s| s == "ftdownloads" || s.starts_with("fttree:"))
}

#[cfg(target_os = "android")]
pub mod jni {
    use super::*;
    use std::ffi::c_void;

    extern "C" {
        pub fn ft_bind(env: *mut c_void, instance: *mut c_void) -> i32;
        fn ft_call(data: *const u8, len: i32, out_len: *mut i32) -> *mut u8;
        fn ft_free(p: *mut u8);
    }

    pub fn call(request: Value) -> Result<Value> {
        let bytes = serde_json::to_vec(&request)?;
        let mut len = 0;
        // The JNI shim copies metadata into a malloc-owned buffer. Parse
        // into owned values before freeing it, including on malformed JSON.
        let reply: Value = unsafe {
            let p = ft_call(bytes.as_ptr(), bytes.len().try_into()?, &mut len);
            ensure!(!p.is_null(), "无法连接 Android 存储服务");
            let result = serde_json::from_slice(std::slice::from_raw_parts(p, len as usize));
            ft_free(p);
            result?
        };
        if let Some(message) = reply["error"].as_str() {
            anyhow::bail!("{message}");
        }
        Ok(reply)
    }
}

#[cfg(target_os = "android")]
use jni::call;

#[cfg(all(not(target_os = "android"), not(test)))]
fn call(_: Value) -> Result<Value> {
    anyhow::bail!("仅支持 Android")
}

#[cfg(all(not(target_os = "android"), test))]
thread_local! {
    pub(crate) static RESOLVER: std::cell::RefCell<Option<Box<dyn Fn(Value) -> Result<Value>>>> = Default::default();
}

#[cfg(all(not(target_os = "android"), test))]
fn call(v: Value) -> Result<Value> {
    RESOLVER.with(|r| r.borrow().as_ref().context("未连接测试存储")?(v))
}

#[cfg(all(windows, not(test)))]
fn descriptor(_: Value) -> Result<File> {
    anyhow::bail!("仅支持 Android")
}

#[cfg(any(unix, test))]
fn descriptor(reply: Value) -> Result<File> {
    #[cfg(unix)]
    use std::os::fd::FromRawFd;
    #[cfg(unix)]
    let fd = i32::try_from(reply["fd"].as_u64().context("未获得文件描述符")?)?;
    // The only producers are detachFd() in Storage.kt and the test resolver.
    // Ownership transfers exactly once and never comes from the network.
    #[cfg(unix)]
    let file = unsafe { File::from_raw_fd(fd) };
    #[cfg(all(test, windows))]
    let file = {
        use std::os::windows::io::FromRawHandle;
        let handle = reply["fd"].as_u64().context("missing test handle")?;
        unsafe { File::from_raw_handle(handle as *mut _) }
    };
    ensure!(file.metadata()?.is_file(), "请使用支持随机访问的本地文件");
    Ok(file)
}

#[cfg(all(not(target_os = "android"), test))]
pub(crate) fn test_handle(file: File) -> usize {
    #[cfg(unix)]
    { std::os::fd::IntoRawFd::into_raw_fd(file) as usize }
    #[cfg(windows)]
    { std::os::windows::io::IntoRawHandle::into_raw_handle(file) as usize }
}

pub fn read_source(p: &Path) -> Result<File> {
    descriptor(call(json!({"op":"read","source":p}))?)
}

pub fn children(p: &Path) -> Result<Vec<PathBuf>> {
    let mut paths: Vec<PathBuf> =
        serde_json::from_value(call(json!({"op":"list","source":p}))?["items"].take())?;
    ensure!(paths.iter().all(|p| source(p)), "无效的文档句柄");
    paths.sort_by(|a, b| a.file_name().cmp(&b.file_name()));
    Ok(paths)
}

// Reuse a bounded set of descriptors. Some providers finish a pending
// write asynchronously on close, so avoid closing and reopening between
// sizing the first files and writing the first blocks.
#[derive(Default)]
pub struct RecentFile(Mutex<std::collections::VecDeque<(PathBuf, File)>>);
impl RecentFile {
    const LIMIT: usize = 8;

    pub fn remember_first(&self, path: &Path, file: File) {
        let mut files = self.0.lock();
        if files.len() < Self::LIMIT {
            files.push_back((path.to_owned(), file));
        }
    }

    pub fn get(&self, path: &Path, open: impl FnOnce() -> Result<File>) -> Result<File> {
        let mut files = self.0.lock();
        if let Some((_, file)) = files.iter().find(|(key, _)| key == path) {
            return Ok(file.try_clone()?);
        }
        let file = open()?;
        if files.len() == Self::LIMIT { files.pop_front(); }
        files.push_back((path.to_owned(), file.try_clone()?));
        Ok(file)
    }
    pub fn close(&self) {
        self.0.lock().clear();
    }
}

pub struct Documents {
    id: String,
    root: Option<String>,
    pub recent: RecentFile,
}

impl Documents {
    pub fn begin(dest: &Path, id: &str, manifest: &crate::files::Manifest) -> Result<Self> {
        let first = &manifest.0[0];
        let single = manifest.0.iter().skip(1).all(|e| e.name.contains('/'));
        ensure!(
            dest != Path::new("ftdownloads") || (single && !first.dir),
            "多文件和文件夹需要选择接收目录"
        );
        let label = if single {
            first.name.clone()
        } else {
            format!("FileTrans-{}", &id[..8])
        };
        call(json!({"op":"begin","id":id,"dest":dest,"label":label,"dir":!single || first.dir}))?;
        Ok(Self {
            id: id.into(),
            root: single.then_some(label),
            recent: Default::default(),
        })
    }

    pub fn entry(&self, e: &crate::files::Entry, create: bool) -> Result<Option<File>> {
        let path = match &self.root {
            Some(root) if root == &e.name => "",
            Some(root) => e
                .name
                .strip_prefix(root)
                .and_then(|s| s.strip_prefix('/'))
                .context("目录结构不匹配")?,
            None => &e.name,
        };
        let reply =
            call(json!({"op":"entry","id":self.id,"path":path,"dir":e.dir,"create":create}))?;
        if e.dir {
            Ok(None)
        } else {
            Ok(Some(descriptor(reply)?))
        }
    }

    pub fn publish(&self) -> Result<PathBuf> {
        let value = call(json!({"op":"publish","id":self.id}))?;
        Ok(value["result"].as_str().context("未返回保存位置")?.into())
    }
}

pub fn discard(id: &str, dest: &Path) -> Result<()> {
    call(json!({"op":"discard","id":id,"dest":dest}))?;
    Ok(())
}

#[cfg(all(not(target_os = "android"), test))]
mod tests {
    use super::*;
    use crate::files::{Source, Stage, BLOCK};
    use std::{fs, fs::OpenOptions};
    use tokio_util::sync::CancellationToken;

    #[test]
    fn direct_documents_resume_without_importing_or_exposing_handles() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let root = temp.path().to_owned();
        fs::write(root.join("source"), vec![9u8; BLOCK + 17])?;
        let dir = root.clone();
        RESOLVER.with(|r| {
            *r.borrow_mut() = Some(Box::new(move |v| {
                let partial = dir.join("pending");
                Ok(match v["op"].as_str().unwrap() {
                    "list" if v["source"] == "ftsrc:d/private/资料" => {
                        json!({"items":["ftsrc:f/secret/file.bin","ftsrc:d/child/empty"]})
                    }
                    "list" => json!({"items":[]}),
                    "read" => json!({"fd":test_handle(File::open(dir.join("source"))?)}),
                    "begin" => {
                        assert_eq!(v["label"], "资料");
                        assert_eq!(v["dir"], true);
                        fs::create_dir_all(&partial)?;
                        json!({})
                    }
                    "entry" => {
                        let path = partial.join(v["path"].as_str().unwrap());
                        if v["dir"] == true {
                            if v["create"] == true {
                                fs::create_dir_all(&path)?;
                            }
                            ensure!(path.is_dir());
                            json!({})
                        } else {
                            let file = OpenOptions::new()
                                .read(true)
                                .write(true)
                                .create(v["create"] == true)
                                .truncate(false)
                                .open(path)?;
                            json!({"fd":test_handle(file)})
                        }
                    }
                    "publish" => {
                        fs::rename(partial, dir.join("资料"))?;
                        json!({"result":"ftopen:d/new-id/接收/资料"})
                    }
                    _ => anyhow::bail!("unexpected call"),
                })
            }))
        });
        let stop = CancellationToken::new();
        let scan = || Source::scan(vec!["ftsrc:d/private/资料".into()], &stop);
        let src = scan()?;
        let manifest = serde_json::to_string(&src.manifest)?;
        assert!(!manifest.contains("ftsrc") && !manifest.contains("secret"));
        assert_eq!(src.manifest.0[1].name, "资料/empty");
        let id = crate::state::nonce();
        assert!(Stage::open(Path::new("ftdownloads"), &id, scan()?.manifest).is_err());
        let dest = Path::new("fttree:authorized/接收");
        let stage = Stage::open(dest, &id, scan()?.manifest)?;
        let (parts, n) = stage.missing(&stop)?;
        assert_eq!(n, BLOCK as u64 + 17);
        stage.put(parts[0], &src.read(parts[0])?)?;
        assert!(stage.verify(&stop).is_err());
        drop(stage);
        assert!(!root.join("资料").exists());
        let stage = Stage::open(dest, &id, scan()?.manifest)?;
        let (left, n) = stage.missing(&stop)?;
        assert_eq!((left.len(), n), (1, 17));
        stage.put(left[0], &src.read(left[0])?)?;
        stage.verify(&stop)?;
        assert_eq!(stage.publish()?, Path::new("ftopen:d/new-id/接收/资料"));
        assert!(root.join("资料/empty").is_dir());
        assert_eq!(
            fs::read(root.join("资料/file.bin"))?,
            fs::read(root.join("source"))?
        );
        fs::write(root.join("source"), vec![1u8; BLOCK + 17])?;
        assert!(src.read(parts[0]).is_err());
        RESOLVER.with(|r| r.borrow_mut().take());
        Ok(())
    }

    #[test]
    fn downloads_use_the_same_file_from_first_block_to_publish() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let input = temp.path().join("演示.txt");
        let pending = temp.path().join("pending");
        let output = pending.clone();
        fs::write(&input, b"hello")?;
        RESOLVER.with(|r| *r.borrow_mut() = Some(Box::new(move |v| {
            Ok(match v["op"].as_str().unwrap() {
                "begin" => {
                    assert_eq!(v["label"],"演示.txt");
                    assert_eq!(v["dir"],false);
                    File::create_new(&pending)?;
                    json!({})
                }
                "entry" => {
                    assert_eq!(v["path"],"");
                    json!({"fd":test_handle(OpenOptions::new().read(true).write(true).open(&pending)?)})
                }
                "publish" => json!({"result":"ftopen:f/id/Download/FileTrans/演示.txt"}),
                _ => anyhow::bail!("unexpected call"),
            })
        })));
        let stop = CancellationToken::new();
        let src = Source::scan(vec![input], &stop)?;
        let stage = Stage::open(
            Path::new("ftdownloads"),
            &crate::state::nonce(),
            src.manifest,
        )?;
        let (parts, n) = stage.missing(&stop)?;
        assert_eq!(n, 5);
        assert!(stage.put(parts[0], b"wrong").is_err());
        stage.put(parts[0], b"hello")?;
        stage.verify(&stop)?;
        assert_eq!(
            stage.publish()?,
            Path::new("ftopen:f/id/Download/FileTrans/演示.txt")
        );
        assert_eq!(fs::read(output)?, b"hello");
        RESOLVER.with(|r| r.borrow_mut().take());
        Ok(())
    }
}
