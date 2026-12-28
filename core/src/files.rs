use crate::documents::{self, Documents, RecentFile};
use anyhow::{bail, ensure, Context, Result};
use rustix::fs::{mkdirat, openat, renameat_with, Mode, OFlags, RenameFlags, CWD};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashSet, fs::{self, File}, os::unix::fs::{FileExt, MetadataExt},
    path::{Path, PathBuf},
};
use tokio_util::sync::CancellationToken;

pub const BLOCK: usize = 4 * 1024 * 1024;
pub const MAX_META: usize = 32 * 1024 * 1024;
type Digest = [u8; 32];

#[derive(Clone, Serialize, Deserialize, Debug)]
#[serde(deny_unknown_fields)]
pub struct Entry {
    pub name: String,
    pub dir: bool,
    pub size: u64,
    pub hashes: Vec<String>,
    pub whole: String,
}

#[derive(Serialize, Deserialize, Debug)]
pub struct Manifest(pub Vec<Entry>);

pub struct Source {
    pub manifest: Manifest,
    pub paths: Vec<PathBuf>,
    recent: RecentFile,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct Part(pub u32, pub u32);

impl Manifest {
    pub fn validate(&self) -> Result<u64> {
        ensure!(!self.0.is_empty() && self.0.len() <= 100_000, "文件数量超出范围");
        let mut names = HashSet::new();
        let mut dirs = HashSet::new();
        let mut total = 0u64;
        for e in &self.0 {
            ensure!(safe(&e.name) && names.insert(e.name.as_str()), "无效或重复的路径");
            if let Some((parent, _)) = e.name.rsplit_once('/') {
                ensure!(dirs.contains(parent), "缺少上层目录");
            }
            if e.dir {
                ensure!(e.size == 0 && e.whole.is_empty(), "目录元数据异常");
                dirs.insert(e.name.as_str());
            } else {
                hex::decode_to_slice(&e.whole, &mut [0; 32])?;
            }
            ensure!(e.hashes.len() as u64 == e.size.div_ceil(BLOCK as u64), "分块数量不符");
            for h in &e.hashes { hex::decode_to_slice(h, &mut [0; 32])?; }
            total = total.checked_add(e.size).context("任务过大")?;
        }
        ensure!(serde_json::to_vec(self)?.len() <= MAX_META, "文件清单过大，请分批发送");
        Ok(total)
    }

    pub fn fingerprint(&self) -> Result<String> {
        Ok(blake3::hash(&serde_json::to_vec(self)?).to_hex().to_string())
    }

    pub fn part(&self, Part(i, j): Part) -> Result<(&Entry, u64, usize, Digest)> {
        let e = self.0.get(i as usize).context("未知文件")?;
        let hash = e.hashes.get(j as usize).context("未知分块")?;
        let offset = j as u64 * BLOCK as u64;
        let mut digest = [0; 32];
        hex::decode_to_slice(hash, &mut digest)?;
        Ok((e, offset, (e.size - offset).min(BLOCK as u64) as usize, digest))
    }
}

fn safe(name: &str) -> bool {
    !name.is_empty() && name.len() <= 4096 && name.split('/').count() <= 64 &&
    name.split('/').all(|s| !matches!(s, "" | "." | "..") && s.len() <= 255 &&
        !s.contains(['\\', ':']) && !s.chars().any(|c| c.is_control() ||
            matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')))
}

fn directory(p: &Path) -> Result<File> {
    Ok(openat(CWD, p, OFlags::DIRECTORY | OFlags::CLOEXEC | OFlags::NOFOLLOW, Mode::empty())?.into())
}

fn source_file(p: &Path) -> Result<File> {
    let f: File = openat(CWD, p, OFlags::RDONLY | OFlags::CLOEXEC | OFlags::NOFOLLOW |
        OFlags::NONBLOCK, Mode::empty())?.into();
    ensure!(f.metadata()?.is_file(), "源文件不可用");
    Ok(f)
}

fn digest(f: &File, cancel: &CancellationToken, chunks: bool) -> Result<(String, Vec<String>)> {
    let size = f.metadata()?.len();
    let mut whole = blake3::Hasher::new();
    let mut hashes = Vec::new();
    let mut data = vec![0; size.min(BLOCK as u64) as usize];
    for offset in (0..size).step_by(BLOCK) {
        ensure!(!cancel.is_cancelled(), "已中断");
        let b = &mut data[..(size - offset).min(BLOCK as u64) as usize];
        f.read_exact_at(b, offset)?;
        whole.update(b);
        if chunks { hashes.push(blake3::hash(b).to_hex().to_string()); }
    }
    ensure!(size == f.metadata()?.len(), "文件大小已改变");
    Ok((whole.finalize().to_hex().to_string(), hashes))
}

impl Source {
    pub fn scan(roots: Vec<PathBuf>, cancel: &CancellationToken) -> Result<Self> {
        let mut out = Self { manifest: Manifest(vec![]), paths: vec![], recent: RecentFile::default() };
        for p in roots {
            let name = basename(&p)?;
            out.visit(p, name, cancel)?;
        }
        out.manifest.validate()?;
        Ok(out)
    }

    fn visit(&mut self, p: PathBuf, name: String, cancel: &CancellationToken) -> Result<()> {
        ensure!(!cancel.is_cancelled(), "已中断");
        ensure!(safe(&name) && self.paths.len() < 100_000, "文件名或数量超出限制");
        let remote = documents::source(&p);
        let is_dir = if remote {
            p.to_string_lossy().starts_with("ftsrc:d/")
        } else {
            let meta = p.symlink_metadata()?;
            if !meta.is_dir() && !meta.is_file() { return Ok(()); }
            meta.is_dir()
        };
        self.paths.push(p.clone());
        if is_dir {
            self.manifest.0.push(Entry { name: name.clone(), dir:true, hashes:vec![], whole:String::new(), size:0 });
            let children = if remote {
                documents::children(&p)?
            } else {
                let mut paths = fs::read_dir(&p)?.map(|v| v.map(|d| d.path())).collect::<std::io::Result<Vec<_>>>()?;
                paths.sort();
                paths
            };
            for child in children {
                let rel = format!("{name}/{}", basename(&child)?);
                self.visit(child, rel, cancel)?;
            }
        } else {
            let file = if remote { documents::read_source(&p)? } else { source_file(&p)? };
            let size = file.metadata()?.len();
            let (whole, hashes) = digest(&file, cancel, true)?;
            ensure!(file.metadata()?.len() == size, "源文件发生变化");
            self.manifest.0.push(Entry { name, dir:false, hashes, whole, size });
        }
        Ok(())
    }

    pub fn read(&self, part: Part) -> Result<Vec<u8>> {
        let (e, offset, n, expected) = self.manifest.part(part)?;
        let p = &self.paths[part.0 as usize];
        let f = if documents::source(p) {
            self.recent.get(p, || documents::read_source(p))?
        } else { source_file(p)? };
        ensure!(f.metadata()?.len() == e.size, "源文件发生变化");
        let mut b = vec![0; n];
        f.read_exact_at(&mut b, offset)?;
        ensure!(*blake3::hash(&b).as_bytes() == expected, "源文件发生变化");
        Ok(b)
    }
}

fn basename(p: &Path) -> Result<String> {
    Ok(p.file_name().and_then(|v| v.to_str()).context("文件名必须为 UTF-8")?.to_owned())
}

// All remote paths are resolved below an open directory descriptor. Never follow
// links in a partially received tree, even when recovering after a restart.
enum Output {
    Local { parent: File, root: File, name: String },
    Shared(Documents),
}

pub struct Stage {
    output: Output,
    dest: PathBuf,
    pub manifest: std::sync::Arc<Manifest>,
}

impl Stage {
    #[cfg(test)]
    pub fn open(dest: &Path, id: &str, manifest: Manifest) -> Result<Self> {
        Self::open_shared(dest, id, std::sync::Arc::new(manifest))
    }

    pub fn open_shared(dest: &Path, id: &str, manifest: std::sync::Arc<Manifest>) -> Result<Self> {
        manifest.validate()?;
        ensure!(id.len() == 32 && id.bytes().all(|c| c.is_ascii_hexdigit()), "任务标识无效");
        let output = if documents::destination(dest) {
            Output::Shared(Documents::begin(dest, id, &manifest)?)
        } else {
            let name = format!(".filetrans-{id}.part");
            let parent = directory(dest)?;
            let root = subdir(&parent, &name, true)?;
            Output::Local { parent, root, name }
        };
        Ok(Self { output, dest:dest.into(), manifest })
    }

    fn file(&self, e: &Entry, create: bool) -> Result<Option<File>> {
        let mut dir = match &self.output {
            Output::Shared(docs) => return docs.entry(e, create),
            Output::Local { root, .. } => root.try_clone()?,
        };
        let mut iter = e.name.split('/').peekable();
        while let Some(component) = iter.next() {
            if !e.dir && iter.peek().is_none() {
                let mut flags = OFlags::RDWR | OFlags::CLOEXEC | OFlags::NOFOLLOW | OFlags::NONBLOCK;
                if create { flags |= OFlags::CREATE; }
                let file: File = openat(&dir, component, flags, Mode::from_bits_truncate(0o600))?.into();
                let meta = file.metadata()?;
                ensure!(meta.is_file() && meta.nlink() == 1, "临时文件异常");
                return Ok(Some(file));
            }
            dir = subdir(&dir, component, create)?;
        }
        Ok(None)
    }

    pub fn missing(&self, cancel: &CancellationToken) -> Result<(Vec<Part>, u64)> {
        let mut missing = vec![];
        let mut bytes = 0;
        let mut buf = vec![0; BLOCK];
        let mut available = None;
        for (i,e) in self.manifest.0.iter().enumerate() {
            ensure!(!cancel.is_cancelled(), "已中断");
            let Some(f) = self.file(e, true)? else { continue };
            if available.is_none() && matches!(self.output, Output::Shared(_)) {
                if let Ok(stat) = rustix::fs::fstatvfs(&f) {
                    available = Some(stat.f_bavail.saturating_mul(stat.f_frsize));
                }
            }
            let previous = missing.len();
            let old = f.metadata()?.len();
            if old != e.size { f.set_len(e.size)?; }
            for j in 0..e.hashes.len() {
                ensure!(!cancel.is_cancelled(), "已中断");
                let part = Part(i as u32, j as u32);
                let (_, off, len, hash) = self.manifest.part(part)?;
                if old >= off + len as u64 {
                    f.read_exact_at(&mut buf[..len], off)?;
                    if *blake3::hash(&buf[..len]).as_bytes() == hash { continue; }
                }
                missing.push(part);
                bytes += len as u64;
            }
            if let Output::Shared(docs) = &self.output {
                if missing.len() > previous {
                    docs.recent.remember_first(Path::new(&e.name), f);
                }
            }
        }
        if matches!(self.output, Output::Local { .. }) {
            available = Some(fs2::available_space(&self.dest)?);
        }
        ensure!(available.is_none_or(|space| space >= bytes), "目标磁盘空间不足");
        Ok((missing, bytes))
    }

    pub fn put(&self, part: Part, data: &[u8]) -> Result<()> {
        let (e, offset, n, hash) = self.manifest.part(part)?;
        ensure!(data.len() == n && *blake3::hash(data).as_bytes() == hash, "分块校验失败");
        let open = || self.file(e, false)?.context("目标文件不可用");
        let f = match &self.output {
            Output::Shared(docs) => docs.recent.get(Path::new(&e.name), open)?,
            Output::Local { .. } => open()?,
        };
        f.write_all_at(data, offset)?;
        Ok(())
    }

    pub fn verify(&self, cancel: &CancellationToken) -> Result<()> {
        if let Output::Shared(docs) = &self.output { docs.recent.close(); }
        for e in &self.manifest.0 {
            ensure!(!cancel.is_cancelled(), "已中断");
            if let Some(f) = self.file(e, false)? {
                ensure!(f.metadata()?.len() == e.size && digest(&f, cancel, false)?.0 == e.whole,
                    "文件校验失败，请重新连接");
                f.sync_all()?;
            }
        }
        Ok(())
    }

    pub fn publish(&self) -> Result<PathBuf> {
        let (parent, name) = match &self.output {
            Output::Shared(docs) => return docs.publish(),
            Output::Local { parent, name, .. } => (parent, name),
        };
        let label = format!("FileTrans-{}", &name[11..19]);
        for i in 0..1000 {
            let target = if i == 0 { label.clone() } else { format!("{label} ({i})") };
            match renameat_with(parent, name.as_str(), parent, target.as_str(), RenameFlags::NOREPLACE) {
                Ok(()) => return Ok(self.dest.join(target)),
                Err(rustix::io::Errno::EXIST) => continue,
                Err(err) => return Err(err.into()),
            }
        }
        bail!("目标目录重名过多")
    }
}

fn subdir(parent: &File, name: &str, create: bool) -> Result<File> {
    if create {
        match mkdirat(parent, name, Mode::from_bits_truncate(0o700)) {
            Ok(()) | Err(rustix::io::Errno::EXIST) => {}
            Err(err) => return Err(err.into()),
        }
    }
    Ok(openat(parent, name, OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC, Mode::empty())?.into())
}
