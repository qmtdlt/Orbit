//! System clipboard, native pickers and seekable data for one workspace item.
//! All paths originate in OS file references or native dialogs. No IPC method
//! accepts a source path, and a pasted string is never interpreted as a path.
mod files;
#[cfg(target_os = "linux")]
#[path = "clip_native/linux.rs"]
mod system;
#[cfg(target_os = "macos")]
#[path = "clip_native/macos.rs"]
mod system;
#[cfg(windows)]
#[path = "clip_native/windows.rs"]
mod system;

use image::{DynamicImage, ImageFormat, ImageReader};
use sha2::{Digest, Sha256};
use std::{
    fs::File,
    io::Cursor,
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Arc,
    },
    thread,
    time::{Duration, Instant},
};

const MAX_SIZE: u64 = 1 << 30;
const MARKER: &str = "com.qmtdlt.orbit.clipboard.local";
const TOO_LARGE: &str = "内容超过 1 GiB，无法跨设备复制";
const IMAGE_ERROR: &str = "图片过大或无法解析，请改用文件方式传输";
type Result<T> = std::result::Result<T, String>;

enum Content {
    // Do not invalidate an existing offer when Orbit copies it locally.
    Own,
    Empty,
    Text(String),
    Image(Vec<u8>),
    #[cfg(windows)]
    Dib(Vec<u8>),
    Paths(Vec<PathBuf>),
}

// Clipboard managers can re-announce one copy under several sequence numbers.
// Keep only the last digest. A file at the same path may already have changed.
#[derive(Clone, Copy, Default)]
struct RecentCopy(Option<([u8; 32], Instant)>);

impl RecentCopy {
    fn duplicate(&mut self, raw: &Result<Content>, now: Instant) -> bool {
        let (tag, bytes): (u8, &[u8]) = match raw {
            Ok(Content::Text(value)) => (0, value.as_bytes()),
            Ok(Content::Image(bytes)) => (1, bytes),
            #[cfg(windows)]
            Ok(Content::Dib(bytes)) => (2, bytes),
            _ => {
                self.0 = None;
                return false;
            }
        };
        let hash: [u8; 32] = Sha256::new()
            .chain_update([tag])
            .chain_update(bytes)
            .finalize()
            .into();
        if self.0.is_some_and(|(last, at)| {
            last == hash && now.duration_since(at) < Duration::from_secs(1)
        }) {
            return true;
        }
        self.0 = Some((hash, now));
        false
    }
}

enum Body {
    Bytes(Vec<u8>),
    File(files::Opened),
    TooLarge,
}

pub struct Source {
    kind: &'static str,
    name: String,
    size: u64,
    preview: Vec<u8>,
    body: Body,
}

impl Source {
    pub fn kind(&self) -> &str {
        self.kind
    }
    pub fn name(&self) -> &str {
        &self.name
    }
    pub fn size(&self) -> u64 {
        self.size
    }
    pub fn preview(&self) -> Result<Vec<u8>> {
        if self.size > MAX_SIZE {
            return Err(TOO_LARGE.into());
        }
        Ok(self.preview.clone())
    }
    pub fn read(&self, offset: u64, len: usize) -> Result<Vec<u8>> {
        if offset > self.size || len as u64 > self.size - offset {
            return Err("剪贴板读取范围无效".into());
        }
        match &self.body {
            Body::Bytes(bytes) => Ok(bytes[offset as usize..offset as usize + len].to_vec()),
            Body::File(file) => file.read(offset, len),
            Body::TooLarge => Err(TOO_LARGE.into()),
        }
    }

    fn bytes(kind: &'static str, name: &str, bytes: Vec<u8>, preview: Vec<u8>) -> Self {
        let size = bytes.len() as u64;
        Self {
            kind,
            name: name.into(),
            size,
            preview,
            body: if size > MAX_SIZE {
                Body::TooLarge
            } else {
                Body::Bytes(bytes)
            },
        }
    }
}

fn text_source(text: String) -> Option<Source> {
    // The URLs themselves contain authority to join a workspace or pair.
    if text.is_empty() || text.contains('\0') {
        return None;
    }
    let lower = text.to_ascii_lowercase();
    if lower.contains("orbit://")
        || lower.contains("#pair=")
        || lower.contains("easycopy1:")
        || lower.trim_start().starts_with("file://")
        || lower.contains("otpauth://")
        || lower.contains("private key-----")
    {
        return None;
    }
    let preview = text.chars().take(160).collect::<String>().into_bytes();
    Some(Source::bytes("text", "", text.into_bytes(), preview))
}

fn png(image: &DynamicImage) -> Result<Vec<u8>> {
    let mut out = Cursor::new(Vec::new());
    image
        .write_to(&mut out, ImageFormat::Png)
        .map_err(|_| IMAGE_ERROR)?;
    Ok(out.into_inner())
}

fn image_source(bytes: Vec<u8>, dib: bool) -> Result<Source> {
    let mut limits = image::Limits::default();
    limits.max_alloc = Some(256 << 20);
    limits.max_image_width = Some(32768);
    limits.max_image_height = Some(32768);
    let (image, format) = if dib {
        use image::ImageDecoder;
        let mut decoder =
            image::codecs::bmp::BmpDecoder::new_without_file_header(Cursor::new(&bytes))
                .map_err(|_| IMAGE_ERROR)?;
        if decoder.total_bytes() > limits.max_alloc.unwrap() {
            return Err(IMAGE_ERROR.into());
        }
        decoder.set_limits(limits).map_err(|_| IMAGE_ERROR)?;
        (
            DynamicImage::from_decoder(decoder).map_err(|_| IMAGE_ERROR)?,
            Some(ImageFormat::Bmp),
        )
    } else {
        let mut reader = ImageReader::new(Cursor::new(&bytes))
            .with_guessed_format()
            .map_err(|_| IMAGE_ERROR)?;
        let format = reader.format();
        reader.limits(limits);
        (reader.decode().map_err(|_| IMAGE_ERROR)?, format)
    };
    let thumb = DynamicImage::ImageRgba8(image.thumbnail(144, 144).into_rgba8());
    let preview = png(&thumb)?;
    if preview.len() > 96 << 10 {
        return Err(IMAGE_ERROR.into());
    }
    let (name, data) = match format {
        Some(ImageFormat::Png) => ("图片.png", bytes),
        Some(ImageFormat::Jpeg) => ("图片.jpg", bytes),
        Some(ImageFormat::Gif) => ("图片.gif", bytes),
        _ => ("图片.png", png(&image)?),
    };
    Ok(Source::bytes("image", name, data, preview))
}

// Defer all decoding and file handling until the owner has reserved a version.
// Manual reads share the monitor's sequence, so the next poll does not publish
// the same system copy again with a later timestamp.
pub struct Capture {
    clipboard: Option<(Arc<system::Watcher>, u64)>,
    pub observed_at: Option<u64>,
    // Automatic captures reuse the exact bytes checked for duplicates.
    // The manual clipboard command defers its read to the blocking worker.
    sample: Option<Result<Content>>,
}

impl Capture {
    pub fn stale(&self) -> bool {
        self.clipboard
            .as_ref()
            .is_some_and(|(watcher, seq)| watcher.sequence() != *seq)
    }

    pub fn own_copy(&self) -> bool {
        self.sample.is_none() && system::own_copy()
    }

    pub fn prepare(&mut self, superseded: impl Fn() -> bool) -> Result<Source> {
        let sample = self.sample.take();
        let stale = || superseded() || self.stale();
        if stale() {
            return Err("剪贴板已更新，请重新确认".into());
        }
        let raw = sample.unwrap_or_else(|| system::read(false))?;
        if stale() {
            return Err("剪贴板已更新，请重新确认".into());
        }
        match raw {
            Content::Text(text) => {
                text_source(text).ok_or_else(|| "未共享空文本、本地路径或敏感信息".into())
            }
            Content::Image(bytes) => image_source(bytes, false),
            #[cfg(windows)]
            Content::Dib(bytes) => image_source(bytes, true),
            Content::Paths(paths) => files::source(paths, stale),
            Content::Own => Err("未重复共享来自 Orbit 的内容".into()),
            Content::Empty => Err("剪贴板为空、受保护或格式不支持，请重新复制或选择文件".into()),
        }
    }
}

pub struct Monitor {
    stopped: Arc<AtomicBool>,
    watcher: Arc<system::Watcher>,
    seen: Arc<AtomicU64>,
}

impl Monitor {
    pub fn discard_pending(&self) -> u64 {
        let seq = self.watcher.sequence();
        self.seen.store(seq, Ordering::Release);
        seq
    }

    pub fn current(&self) -> Capture {
        let seq = self.discard_pending();
        Capture {
            clipboard: Some((self.watcher.clone(), seq)),
            observed_at: None,
            sample: None,
        }
    }
}

impl Drop for Monitor {
    fn drop(&mut self) {
        self.stopped.store(true, Ordering::Release);
    }
}

pub fn start_monitor(
    should_read: impl Fn(u64) -> bool + Send + 'static,
    on_change: impl Fn(Capture) -> bool + Send + 'static,
) -> Result<Monitor> {
    let watcher = Arc::new(system::Watcher::new()?);
    // Establish the baseline synchronously, without reading the current item.
    let seen = Arc::new(AtomicU64::new(watcher.sequence()));
    let stop = Arc::new(AtomicBool::new(false));
    let monitor = Monitor {
        watcher: watcher.clone(),
        stopped: stop.clone(),
        seen: seen.clone(),
    };
    thread::Builder::new()
        .name("orbit-clipboard".into())
        .spawn(move || {
            let mut recent = RecentCopy::default();
            while !stop.load(Ordering::Acquire) {
                thread::sleep(Duration::from_millis(240));
                let previous = seen.load(Ordering::Acquire);
                let next = watcher.sequence();
                if next == previous || stop.load(Ordering::Acquire) || (cfg!(windows) && next == 0)
                {
                    continue;
                }
                // Wait for the writer to finish advertising all formats. A manual
                // command during this interval consumes the pending sequence.
                let observed_at = crate::clipboard::now();
                thread::sleep(Duration::from_millis(160));
                if watcher.sequence() != next
                    || stop.load(Ordering::Acquire)
                    || seen
                        .compare_exchange(previous, next, Ordering::AcqRel, Ordering::Acquire)
                        .is_err()
                {
                    continue;
                }
                // Don't read the payload when a newer offer has already won.
                // On Windows a zero baseline means the sequence was unavailable.
                if (cfg!(windows) && previous == 0) || !should_read(observed_at) {
                    continue;
                }
                let sample = system::read(true);
                if watcher.sequence() != next || stop.load(Ordering::Acquire) {
                    continue;
                }
                if matches!(&sample, Ok(Content::Own)) {
                    recent = RecentCopy::default();
                    continue;
                }
                let mut candidate = recent;
                if candidate.duplicate(&sample, Instant::now()) {
                    continue;
                }
                if on_change(Capture {
                    clipboard: Some((watcher.clone(), next)),
                    observed_at: Some(observed_at),
                    sample: Some(sample),
                }) {
                    // A superseded read must not suppress the next real copy.
                    recent = candidate;
                } else {
                    recent = RecentCopy::default();
                }
            }
        })
        .map_err(|_| "无法启动系统剪贴板同步")?;
    Ok(monitor)
}

#[cfg(target_os = "macos")]
#[tauri::command]
pub fn clip_copy_local(text: String, private_link: bool) -> Result<()> {
    if text.contains('\0') {
        return Err("文本包含系统剪贴板不支持的字符".into());
    }
    system::write_local(&text, private_link)
}

pub fn copy_text(text: &str) -> Result<()> {
    if text.contains('\0') {
        return Err("文本包含系统剪贴板不支持的字符".into());
    }
    system::write_text(text)
}

pub fn pick_file() -> Result<Option<Capture>> {
    #[cfg(target_os = "linux")]
    let picked = system::pick_files()?;
    #[cfg(not(target_os = "linux"))]
    let picked = rfd::FileDialog::new()
        .set_title("选择要跨设备复制的文件")
        .pick_files();
    Ok(picked.map(|paths| Capture {
        clipboard: None,
        observed_at: None,
        sample: Some(Ok(Content::Paths(paths))),
    }))
}

pub fn save_file(name: &str, write: impl FnOnce(&mut File) -> Result<()>) -> Result<bool> {
    let name = files::suggested_name(name);
    #[cfg(target_os = "linux")]
    let path = system::destination(name)?;
    #[cfg(not(target_os = "linux"))]
    let path = rfd::FileDialog::new()
        .set_title("另存为")
        .set_file_name(name)
        .save_file();
    let Some(path) = path else { return Ok(false) };
    let parent = path.parent().ok_or("保存位置无效")?;
    let previous = files::destination_stamp(&path)?;
    let mut tmp =
        tempfile::NamedTempFile::new_in(parent).map_err(|_| "无法在所选目录创建临时文件")?;
    write(tmp.as_file_mut())?;
    tmp.as_file_mut()
        .sync_all()
        .map_err(|_| "写入失败，请检查剩余空间")?;
    if previous.is_some() {
        if files::destination_stamp(&path)? != previous {
            return Err("目标文件已更改，请重新选择保存位置".into());
        }
        tmp.persist(&path).map_err(|_| "无法替换目标文件")?;
    } else {
        tmp.persist_noclobber(&path)
            .map_err(|_| "无法保存文件，目标可能已存在")?;
    }
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn merge_brief_repeats_but_allow_recopy_and_format_changes() {
        let mut recent = RecentCopy::default();
        let start = Instant::now();
        let text = Ok(Content::Text("abc".into()));
        assert!(!recent.duplicate(&text, start));
        assert!(recent.duplicate(&text, start + Duration::from_millis(800)));
        let later = start + Duration::from_secs(1);
        assert!(!recent.duplicate(&text, later));
        assert!(!recent.duplicate(&Ok(Content::Image(b"abc".to_vec())), later));
        assert!(!recent.duplicate(&text, later));
        let files = Ok(Content::Paths(vec![PathBuf::from("abc")]));
        assert!(!recent.duplicate(&files, later));
        assert!(!recent.duplicate(&files, later));
    }
}
