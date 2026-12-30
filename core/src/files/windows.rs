use anyhow::{ensure, Result};
use std::{
    fs::{File, Metadata, OpenOptions},
    io::{self, Read, Seek, SeekFrom, Write},
    mem::{size_of, size_of_val},
    os::windows::{
        fs::{MetadataExt, OpenOptionsExt},
        io::{AsRawHandle, FromRawHandle},
    },
    path::Path,
    ptr,
};
use windows_sys::{
    Wdk::{
        Foundation::OBJECT_ATTRIBUTES,
        Storage::FileSystem::{
            FileRenameInformation, NtCreateFile, NtSetInformationFile, FILE_DIRECTORY_FILE,
            FILE_NON_DIRECTORY_FILE, FILE_OPEN, FILE_OPEN_IF, FILE_OPEN_REPARSE_POINT,
            FILE_RENAME_INFORMATION, FILE_SYNCHRONOUS_IO_NONALERT,
        },
    },
    Win32::{
        Foundation::{RtlNtStatusToDosError, OBJ_CASE_INSENSITIVE, UNICODE_STRING},
        Storage::FileSystem::*,
        System::IO::IO_STATUS_BLOCK,
    },
};

// Each local read/write opens its own synchronous file. No cached Android
// descriptors are shared between workers on Windows.
pub(super) trait FileExt {
    fn read_exact_at(&self, data: &mut [u8], offset: u64) -> io::Result<()>;
    fn write_all_at(&self, data: &[u8], offset: u64) -> io::Result<()>;
}

impl FileExt for File {
    fn read_exact_at(mut self: &File, data: &mut [u8], offset: u64) -> io::Result<()> {
        self.seek(SeekFrom::Start(offset))?;
        self.read_exact(data)
    }
    fn write_all_at(mut self: &File, data: &[u8], offset: u64) -> io::Result<()> {
        self.seek(SeekFrom::Start(offset))?;
        self.write_all(data)
    }
}

pub(super) fn valid_name(path: &str) -> bool {
    path.split('/').all(|name| {
        if name.ends_with([' ', '.']) || name.contains(['<', '>', '"', '|', '?', '*']) {
            return false;
        }
        let stem = name
            .split('.')
            .next()
            .unwrap()
            .trim_end_matches(' ')
            .to_ascii_uppercase();
        if matches!(
            stem.as_str(),
            "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$"
        ) {
            return false;
        }
        !stem
            .strip_prefix("COM")
            .or_else(|| stem.strip_prefix("LPT"))
            .is_some_and(|n| {
                matches!(
                    n,
                    "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
                )
            })
    })
}

pub(super) fn reparse_point(meta: &Metadata) -> bool {
    meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
}

pub(super) fn directory(path: &Path) -> Result<File> {
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)?;
    let meta = file.metadata()?;
    ensure!(meta.is_dir() && !reparse_point(&meta), "保存位置不可用");
    Ok(file)
}

pub(super) fn source_file(path: &Path) -> Result<File> {
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)?;
    let meta = file.metadata()?;
    ensure!(meta.is_file() && !reparse_point(&meta), "源文件不可用");
    Ok(file)
}

fn check(status: i32) -> io::Result<()> {
    if status < 0 {
        return Err(io::Error::from_raw_os_error(
            unsafe { RtlNtStatusToDosError(status) } as i32,
        ));
    }
    Ok(())
}

pub(super) fn stage(parent: &File, name: &str) -> Result<File> {
    open_at(
        parent,
        name,
        FILE_DIRECTORY_FILE,
        FILE_GENERIC_READ | DELETE,
        true,
    )
}

pub(super) fn child(parent: &File, name: &str, directory: bool, create: bool) -> Result<File> {
    if directory {
        open_at(parent, name, FILE_DIRECTORY_FILE, FILE_GENERIC_READ, create)
    } else {
        open_at(
            parent,
            name,
            FILE_NON_DIRECTORY_FILE,
            FILE_GENERIC_READ | FILE_GENERIC_WRITE,
            create,
        )
    }
}

// Resolve exactly one validated component relative to a live directory
// handle. Never follow junctions, even when resuming a pre-existing stage.
fn open_at(parent: &File, name: &str, kind: u32, access: u32, create: bool) -> Result<File> {
    let mut wide: Vec<_> = name.encode_utf16().collect();
    let bytes = (wide.len() * 2).try_into()?;
    let component = UNICODE_STRING {
        Length: bytes,
        MaximumLength: bytes,
        Buffer: wide.as_mut_ptr(),
    };
    let attributes = OBJECT_ATTRIBUTES {
        Length: size_of::<OBJECT_ATTRIBUTES>() as u32,
        RootDirectory: parent.as_raw_handle(),
        ObjectName: &component,
        Attributes: OBJ_CASE_INSENSITIVE,
        ..Default::default()
    };
    let mut raw = ptr::null_mut();
    let mut status = IO_STATUS_BLOCK::default();
    // All pointers remain valid for this synchronous call. A successful
    // call transfers ownership of the newly opened handle to File.
    let file = unsafe {
        check(NtCreateFile(
            &mut raw,
            access,
            &attributes,
            &mut status,
            ptr::null(),
            FILE_ATTRIBUTE_NORMAL,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            if create { FILE_OPEN_IF } else { FILE_OPEN },
            kind | FILE_OPEN_REPARSE_POINT | FILE_SYNCHRONOUS_IO_NONALERT,
            ptr::null(),
            0,
        ))?;
        File::from_raw_handle(raw)
    };
    let mut info = BY_HANDLE_FILE_INFORMATION::default();
    if unsafe { GetFileInformationByHandle(raw, &mut info) } == 0 {
        return Err(io::Error::last_os_error().into());
    }
    ensure!(
        info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT == 0,
        "临时目录中存在重解析点"
    );
    ensure!(
        kind == FILE_DIRECTORY_FILE || info.nNumberOfLinks == 1,
        "临时文件异常"
    );
    // An existing file can also be addressed by its DOS short name. Check
    // the normalized leaf before allowing writes through an alternate name.
    if name.contains('~') {
        let mut path = [0u16; 512];
        let n = unsafe { GetFinalPathNameByHandleW(raw, path.as_mut_ptr(), path.len() as u32, 0) }
            as usize;
        ensure!(
            n > 0 && n < path.len() && path[..n].rsplit(|c| *c == 92).next() == Some(&wide[..]),
            "临时文件名称冲突"
        );
    }
    Ok(file)
}

pub(super) fn publish(parent: &File, root: &File, _name: &str, target: &str) -> io::Result<()> {
    // The rename has a variable-length UTF-16 tail. Keep it aligned and
    // leave ReplaceIfExists false, so collisions are retried by Stage.
    let name: Vec<_> = target.encode_utf16().collect();
    // Reserve the full header plus the name. Address the flexible field
    // directly: Rust 1.101 expands offset_of! to syntax FRB 2.11 cannot parse.
    let name_bytes = size_of_val(name.as_slice());
    let bytes = size_of::<FILE_RENAME_INFORMATION>() + name_bytes;
    let mut buffer = vec![0usize; bytes.div_ceil(size_of::<usize>())];
    let raw = buffer.as_mut_ptr().cast::<FILE_RENAME_INFORMATION>();
    unsafe {
        (*raw).RootDirectory = parent.as_raw_handle();
        (*raw).FileNameLength = name_bytes as u32;
        let destination = (&raw mut (*raw).FileName).cast::<u16>();
        ptr::copy_nonoverlapping(name.as_ptr(), destination, name.len());
        check(NtSetInformationFile(
            root.as_raw_handle(),
            &mut IO_STATUS_BLOCK::default(),
            raw.cast(),
            bytes as u32,
            FileRenameInformation,
        ))
    }
}
