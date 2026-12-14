//! Clipboard formats adapted from EasyCopy, © 2026 qmtdlt (EasyCopy-LICENSE.txt).
use super::{Content, Result, MARKER, MAX_SIZE, TOO_LARGE};
use std::{
    ffi::OsString, os::windows::ffi::OsStringExt, path::PathBuf, ptr, thread, time::Duration,
};
use windows_sys::{
    core::w,
    Win32::{
        Foundation::{GlobalFree, HGLOBAL, HWND},
        System::{
            DataExchange::{
                CloseClipboard, EmptyClipboard, GetClipboardData, GetClipboardSequenceNumber,
                IsClipboardFormatAvailable, OpenClipboard, RegisterClipboardFormatW,
                SetClipboardData,
            },
            Memory::{GlobalAlloc, GlobalLock, GlobalSize, GlobalUnlock, GMEM_MOVEABLE},
            Ole::{CF_DIB, CF_DIBV5, CF_HDROP, CF_UNICODETEXT},
        },
        UI::{
            Shell::DragQueryFileW,
            WindowsAndMessaging::{CreateWindowExW, DestroyWindow, HWND_MESSAGE},
        },
    },
};

pub(super) struct Watcher;

const BUSY: &str = "系统剪贴板正被占用";
const READ_FAILED: &str = "无法读取系统剪贴板";
const FILES_UNAVAILABLE: &str = "无法读取文件列表";

impl Watcher {
    pub(super) fn new() -> Result<Self> {
        Ok(Self)
    }
    pub(super) fn sequence(&self) -> u64 {
        unsafe { GetClipboardSequenceNumber() as u64 }
    }
}

fn format(name: &str) -> u32 {
    let value: Vec<u16> = name.encode_utf16().chain([0]).collect();
    unsafe { RegisterClipboardFormatW(value.as_ptr()) }
}

fn available(id: u32) -> bool {
    id != 0 && unsafe { IsClipboardFormatAvailable(id) != 0 }
}

struct Clipboard(HWND);

impl Clipboard {
    fn open(write: bool) -> Result<Self> {
        // EmptyClipboard requires a real owner. A message-only STATIC window
        // lives on this thread for the duration of the synchronous write.
        let owner = if write {
            let window = unsafe {
                CreateWindowExW(
                    0,
                    w!("STATIC"),
                    ptr::null(),
                    0,
                    0,
                    0,
                    0,
                    0,
                    HWND_MESSAGE,
                    ptr::null_mut(),
                    ptr::null_mut(),
                    ptr::null(),
                )
            };
            if window.is_null() {
                return Err("无法创建剪贴板窗口".into());
            }
            window
        } else {
            ptr::null_mut()
        };
        for _ in 0..20 {
            if unsafe { OpenClipboard(owner) } != 0 {
                return Ok(Self(owner));
            }
            thread::sleep(Duration::from_millis(10));
        }
        if !owner.is_null() {
            unsafe {
                DestroyWindow(owner);
            }
        }
        Err(BUSY.into())
    }

    fn bytes(&self, id: u32) -> Result<Vec<u8>> {
        unsafe {
            let handle = GetClipboardData(id);
            if handle.is_null() {
                return Err(READ_FAILED.into());
            }
            let size = GlobalSize(handle);
            if size as u64 > MAX_SIZE {
                return Err(TOO_LARGE.into());
            }
            let data = GlobalLock(handle);
            if data.is_null() {
                return Err(READ_FAILED.into());
            }
            let bytes = std::slice::from_raw_parts(data.cast::<u8>(), size).to_vec();
            GlobalUnlock(handle);
            Ok(bytes)
        }
    }

    fn files(&self) -> Result<Content> {
        unsafe {
            let drop = GetClipboardData(CF_HDROP as u32);
            if drop.is_null() {
                return Err(FILES_UNAVAILABLE.into());
            }
            let count = DragQueryFileW(drop, u32::MAX, ptr::null_mut(), 0);
            if count == 0 || count > 10_000 {
                return Err("文件数量超出范围".into());
            }
            let mut paths = Vec::new();
            for index in 0..count {
                let len = DragQueryFileW(drop, index, ptr::null_mut(), 0);
                if len == 0 || len > 32767 {
                    return Err("文件路径无效".into());
                }
                let mut value = vec![0u16; len as usize + 1];
                if DragQueryFileW(drop, index, value.as_mut_ptr(), len + 1) != len {
                    return Err("无法读取完整的文件路径".into());
                }
                paths.push(PathBuf::from(OsString::from_wide(&value[..len as usize])));
            }
            Ok(Content::Paths(paths))
        }
    }
}

impl Drop for Clipboard {
    fn drop(&mut self) {
        unsafe {
            CloseClipboard();
            if !self.0.is_null() {
                DestroyWindow(self.0);
            }
        }
    }
}

pub(super) fn own_copy() -> bool {
    available(format(MARKER))
}

pub(super) fn read(_automatic: bool) -> Result<Content> {
    // A producer or clipboard manager can still own the clipboard when
    // the monitor sees the new sequence. Retry that sequence only, with
    // the clipboard closed between attempts. Never retry excluded formats.
    let sequence = Watcher.sequence();
    for delay in [60, 150, 350] {
        match read_once() {
            Err(e) if matches!(e.as_str(), BUSY | READ_FAILED | FILES_UNAVAILABLE) => {
                thread::sleep(Duration::from_millis(delay));
                if Watcher.sequence() != sequence {
                    return Err(e);
                }
            }
            result => return result,
        }
    }
    read_once()
}

fn read_once() -> Result<Content> {
    let board = Clipboard::open(false)?;
    if available(format(MARKER)) {
        return Ok(Content::Own);
    }
    if available(format("ExcludeClipboardContentFromMonitorProcessing")) {
        return Ok(Content::Empty);
    }
    for key in ["CanIncludeInClipboardHistory", "CanUploadToCloudClipboard"] {
        let id = format(key);
        if available(id) && !board.bytes(id)?.starts_with(&1u32.to_le_bytes()) {
            return Ok(Content::Empty);
        }
    }
    if available(CF_HDROP as u32) {
        return board.files();
    }
    let png = format("PNG");
    if available(png) {
        return Ok(Content::Image(board.bytes(png)?));
    }
    for id in [CF_DIBV5, CF_DIB] {
        if available(id as u32) {
            return Ok(Content::Dib(board.bytes(id as u32)?));
        }
    }
    if available(CF_UNICODETEXT as u32) {
        let bytes = board.bytes(CF_UNICODETEXT as u32)?;
        let utf16: Vec<u16> = bytes
            .chunks_exact(2)
            .map(|p| u16::from_le_bytes([p[0], p[1]]))
            .take_while(|&c| c != 0)
            .collect();
        return Ok(Content::Text(
            String::from_utf16(&utf16).map_err(|_| "文本编码无效")?,
        ));
    }
    Ok(Content::Empty)
}

struct Block(HGLOBAL);

impl Block {
    fn new(bytes: &[u8]) -> Result<Self> {
        unsafe {
            let handle = GlobalAlloc(GMEM_MOVEABLE, bytes.len());
            if handle.is_null() {
                return Err("剪贴板内存不足".into());
            }
            let block = Self(handle);
            let data = GlobalLock(handle);
            if data.is_null() {
                return Err("无法写入剪贴板内存".into());
            }
            ptr::copy_nonoverlapping(bytes.as_ptr(), data.cast::<u8>(), bytes.len());
            GlobalUnlock(handle);
            Ok(block)
        }
    }
    fn publish(self, id: u32) -> Result<()> {
        if unsafe { SetClipboardData(id, self.0) }.is_null() {
            return Err("无法写入系统剪贴板".into());
        }
        // Ownership transferred to Windows.
        std::mem::forget(self);
        Ok(())
    }
}

impl Drop for Block {
    fn drop(&mut self) {
        unsafe {
            GlobalFree(self.0);
        }
    }
}

pub(super) fn write_text(text: &str) -> Result<()> {
    let marker_id = format(MARKER);
    let marker = Block::new(&[1])?;
    let bytes: Vec<u8> = text
        .encode_utf16()
        .chain([0])
        .flat_map(u16::to_le_bytes)
        .collect();
    let value = Block::new(&bytes)?;
    let _board = Clipboard::open(true)?;
    if marker_id == 0 || unsafe { EmptyClipboard() } == 0 {
        return Err("无法更新系统剪贴板".into());
    }
    marker.publish(marker_id)?;
    value.publish(CF_UNICODETEXT as u32)
}
