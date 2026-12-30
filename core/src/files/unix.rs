use anyhow::{ensure, Result};
use rustix::fs::{mkdirat, openat, renameat_with, Mode, OFlags, RenameFlags, CWD};
pub use std::os::unix::fs::FileExt;
use std::{fs::File, os::unix::fs::MetadataExt, path::Path};

pub(super) fn directory(p: &Path) -> Result<File> {
    Ok(openat(
        CWD,
        p,
        OFlags::DIRECTORY | OFlags::CLOEXEC | OFlags::NOFOLLOW,
        Mode::empty(),
    )?
    .into())
}

pub(super) fn source_file(p: &Path) -> Result<File> {
    let f: File = openat(
        CWD,
        p,
        OFlags::RDONLY | OFlags::CLOEXEC | OFlags::NOFOLLOW | OFlags::NONBLOCK,
        Mode::empty(),
    )?
    .into();
    ensure!(f.metadata()?.is_file(), "源文件不可用");
    Ok(f)
}

fn subdir(parent: &File, name: &str, create: bool) -> Result<File> {
    if create {
        match mkdirat(parent, name, Mode::from_bits_truncate(0o700)) {
            Ok(()) | Err(rustix::io::Errno::EXIST) => {}
            Err(err) => return Err(err.into()),
        }
    }
    Ok(openat(
        parent,
        name,
        OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    )?
    .into())
}

pub(super) fn stage(parent: &File, name: &str) -> Result<File> {
    subdir(parent, name, true)
}

pub(super) fn child(parent: &File, component: &str, directory: bool, create: bool) -> Result<File> {
    if directory {
        return subdir(parent, component, create);
    }
    let mut flags = OFlags::RDWR | OFlags::CLOEXEC | OFlags::NOFOLLOW | OFlags::NONBLOCK;
    if create {
        flags |= OFlags::CREATE;
    }
    let file: File = openat(parent, component, flags, Mode::from_bits_truncate(0o600))?.into();
    let meta = file.metadata()?;
    ensure!(meta.is_file() && meta.nlink() == 1, "临时文件异常");
    Ok(file)
}

pub(super) fn publish(
    parent: &File,
    _root: &File,
    name: &str,
    target: &str,
) -> std::io::Result<()> {
    Ok(renameat_with(
        parent,
        name,
        parent,
        target,
        RenameFlags::NOREPLACE,
    )?)
}
