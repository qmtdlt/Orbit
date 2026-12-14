use super::{Body, Result, Source, MAX_SIZE};
use same_file::Handle;
use std::{
    collections::HashSet,
    fs::{self, File, Metadata, OpenOptions},
    io::{ErrorKind, Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
    sync::Mutex,
    time::SystemTime,
};
use walkdir::WalkDir;
use zip::{write::SimpleFileOptions, CompressionMethod, ZipWriter};

const CHANGED: &str = "文件已被更改、移动或删除，请重新复制";
const INVALID: &str = "请选择本机的普通文件或文件夹，暂不支持链接和特殊文件";
const PACK_ERROR: &str = "打包失败，请检查文件权限和临时磁盘空间";
const MAX_ENTRIES: usize = 10_000;

fn is_link(meta: &Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        use windows_sys::Win32::Storage::FileSystem::FILE_ATTRIBUTE_REPARSE_POINT;
        if meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            return true;
        }
    }
    meta.is_symlink()
}

fn regular(path: &Path) -> Result<Metadata> {
    if !path.is_absolute() || path.file_name().is_none() {
        return Err(INVALID.into());
    }
    #[cfg(windows)]
    {
        use std::path::{Component, Prefix};
        // Never trigger network authentication to a remote share from a paste.
        if !matches!(path.components().next(), Some(Component::Prefix(p)) if matches!(p.kind(), Prefix::Disk(_) | Prefix::VerbatimDisk(_)))
        {
            return Err(INVALID.into());
        }
    }
    let meta = path.symlink_metadata().map_err(|_| CHANGED)?;
    if is_link(&meta) || !(meta.is_file() || meta.is_dir()) {
        return Err(INVALID.into());
    }
    Ok(meta)
}

fn open_file(path: &Path) -> Result<Handle> {
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        options.custom_flags(windows_sys::Win32::Storage::FileSystem::FILE_FLAG_OPEN_REPARSE_POINT);
    }
    let file = options.open(path).map_err(|_| CHANGED)?;
    let meta = file.metadata().map_err(|_| CHANGED)?;
    if !meta.is_file() || is_link(&meta) {
        return Err(INVALID.into());
    }
    Handle::from_file(file).map_err(|_| CHANGED.into())
}

fn stamp(meta: &Metadata) -> Result<(u64, SystemTime)> {
    Ok((meta.len(), meta.modified().map_err(|_| CHANGED)?))
}

pub(super) fn destination_stamp(path: &Path) -> Result<Option<(Handle, u64, SystemTime)>> {
    match fs::symlink_metadata(path) {
        Ok(meta) if meta.is_file() && !is_link(&meta) => {
            let (size, modified) = stamp(&meta)?;
            Ok(Some((open_file(path)?, size, modified)))
        }
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(None),
        _ => Err("请选择普通文件作为保存位置".into()),
    }
}

pub(super) struct Opened {
    handle: Mutex<Handle>,
    origin: Option<(PathBuf, (u64, SystemTime))>,
}

impl Opened {
    // Network requests can only seek in the descriptor captured at copy time.
    // Reopening by name here is solely an identity check, never a source of data.
    fn verify(&self, current: &Handle) -> Result<()> {
        if let Some((path, original)) = &self.origin {
            if stamp(&regular(path)?)? != *original || &open_file(path)? != current {
                return Err(CHANGED.into());
            }
        }
        Ok(())
    }

    pub(super) fn read(&self, offset: u64, len: usize) -> Result<Vec<u8>> {
        let mut current = self.handle.lock().map_err(|_| CHANGED)?;
        self.verify(&current)?;
        let mut buf = vec![0; len];
        let file = current.as_file_mut();
        file.seek(SeekFrom::Start(offset)).map_err(|_| CHANGED)?;
        file.read_exact(&mut buf).map_err(|_| CHANGED)?;
        self.verify(&current)?;
        Ok(buf)
    }
}

pub(super) fn suggested_name(name: &str) -> String {
    let name = name.rsplit(['/', '\\']).next().unwrap_or("");
    let name: String = name
        .chars()
        .filter(|c| {
            !c.is_control() && !matches!(*c, '\u{061c}' | '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
        })
        .map(|c| if ":*?\"<>|".contains(c) { '_' } else { c })
        .collect();
    let name = name.trim().trim_end_matches(['.', ' ']);
    let stem = name
        .split('.')
        .next()
        .unwrap_or("")
        .trim_end()
        .to_ascii_uppercase();
    if name.is_empty()
        || name.len() > 255
        || matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
        || (stem.len() == 4
            && (stem.starts_with("COM") || stem.starts_with("LPT"))
            && stem.as_bytes()[3].is_ascii_digit())
    {
        "Orbit 文件".into()
    } else {
        name.to_owned()
    }
}

fn basename(path: &Path) -> Result<String> {
    let raw = path
        .file_name()
        .and_then(|s| s.to_str())
        .ok_or("无法读取文件名")?;
    Ok(suggested_name(raw))
}

fn as_source(name: String, size: u64, body: Body) -> Source {
    Source {
        kind: "file",
        name,
        size,
        body,
        preview: Vec::new(),
    }
}

pub(super) fn source(paths: Vec<PathBuf>, stale: impl Fn() -> bool) -> Result<Source> {
    let first = paths.first().ok_or(INVALID)?;
    let meta = regular(first)?;
    if paths.len() == 1 && meta.is_file() {
        let name = basename(first)?;
        if meta.len() > MAX_SIZE {
            return Ok(as_source(name, meta.len(), Body::TooLarge));
        }
        let file = open_file(first)?;
        let opened = Opened {
            handle: Mutex::new(file),
            origin: Some((first.clone(), stamp(&meta)?)),
        };
        {
            let current = opened.handle.lock().map_err(|_| CHANGED)?;
            opened.verify(&current)?;
        }
        return Ok(as_source(name, meta.len(), Body::File(opened)));
    }
    let label = if paths.len() == 1 {
        let name = basename(first)?;
        if name.len() > 251 {
            "文件夹.zip".to_owned()
        } else {
            format!("{name}.zip")
        }
    } else {
        format!("{} 个项目.zip", paths.len())
    };
    archive(&paths, label, stale)
}

fn archive(paths: &[PathBuf], label: String, stale: impl Fn() -> bool) -> Result<Source> {
    // Preflight every item before copying. Never follow a symlink, flatten
    // duplicate filenames, silently truncate a tree or expose an absolute path.
    let mut entries = Vec::new();
    let mut names = HashSet::new();
    let mut size = 0u64;
    for root in paths {
        regular(root)?;
        let root = root.canonicalize().map_err(|_| CHANGED)?;
        let parent = root.parent().ok_or(INVALID)?;
        for item in WalkDir::new(&root)
            .follow_root_links(false)
            .follow_links(false)
        {
            if stale() {
                return Err(CHANGED.into());
            }
            if entries.len() >= MAX_ENTRIES {
                return Err("一次最多打包一万个文件和目录".into());
            }
            let item = item.map_err(|_| CHANGED)?;
            let path = item.into_path();
            let meta = regular(&path)?;
            let relative = path.strip_prefix(parent).map_err(|_| INVALID)?;
            let name = relative
                .iter()
                .map(|part| {
                    let text = part.to_str().ok_or(INVALID)?;
                    if text.contains(['\\', ':']) || text.chars().any(char::is_control) {
                        return Err(INVALID);
                    }
                    Ok(text)
                })
                .collect::<std::result::Result<Vec<_>, _>>()?
                .join("/");
            if name.len() > 4096 || !names.insert(name.to_lowercase()) {
                return Err("打包路径过长或存在同名项目，请分开复制".into());
            }
            let identity = if meta.is_file() {
                size = size.saturating_add(meta.len());
                if size > MAX_SIZE {
                    return Ok(as_source(label, size, Body::TooLarge));
                }
                Some(stamp(&meta)?)
            } else {
                None
            };
            entries.push((path, name, identity));
        }
    }
    // An unnamed temporary file stays private and is deleted with its final
    // handle, including on cancellation, transfer failure and process exit.
    let tmp = tempfile::tempfile().map_err(|_| PACK_ERROR)?;
    let mut zip = ZipWriter::new(tmp);
    let options = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
    let mut buffer = vec![0u8; 256 << 10];
    for (path, name, identity) in entries {
        if stale() {
            return Err(CHANGED.into());
        }
        let Some(identity) = identity else {
            zip.add_directory(name, options).map_err(|_| PACK_ERROR)?;
            continue;
        };
        if path.canonicalize().map_err(|_| CHANGED)? != path {
            return Err(CHANGED.into());
        }
        let mut handle = open_file(&path)?;
        if stamp(&handle.as_file().metadata().map_err(|_| CHANGED)?)? != identity {
            return Err(CHANGED.into());
        }
        zip.start_file(name, options).map_err(|_| PACK_ERROR)?;
        let mut left = identity.0;
        while left > 0 {
            if stale() {
                return Err(CHANGED.into());
            }
            let n = buffer.len().min(left as usize);
            handle
                .as_file_mut()
                .read_exact(&mut buffer[..n])
                .map_err(|_| CHANGED)?;
            zip.write_all(&buffer[..n]).map_err(|_| PACK_ERROR)?;
            left -= n as u64;
        }
        if stamp(&regular(&path)?)? != identity || open_file(&path)? != handle {
            return Err(CHANGED.into());
        }
    }
    let file: File = zip.finish().map_err(|_| PACK_ERROR)?;
    let size = file.metadata().map_err(|_| PACK_ERROR)?.len();
    if size > MAX_SIZE {
        return Ok(as_source(label, size, Body::TooLarge));
    }
    let handle = Handle::from_file(file).map_err(|_| PACK_ERROR)?;
    Ok(as_source(
        label,
        size,
        Body::File(Opened {
            handle: Mutex::new(handle),
            origin: None,
        }),
    ))
}
