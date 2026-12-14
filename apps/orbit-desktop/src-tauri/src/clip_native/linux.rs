//! Use the GTK session owned by Tauri. Under Wayland the compositor can
//! withhold clipboard changes until Orbit regains keyboard focus.
use super::{Content, Result, MARKER, MAX_SIZE, TOO_LARGE};
use gtk::{
    gdk, glib, prelude::*, Clipboard, FileChooserAction, FileChooserNative, ResponseType,
    TargetEntry, TargetFlags,
};
use std::{
    path::PathBuf,
    sync::{
        atomic::{AtomicU64, Ordering},
        mpsc, Arc,
    },
};

fn on_main<T: Send + 'static>(task: impl FnOnce() -> Result<T> + Send + 'static) -> Result<T> {
    if gtk::is_initialized_main_thread() {
        return task();
    }
    let (sender, receiver) = mpsc::sync_channel(1);
    glib::idle_add_once(move || {
        let _ = sender.send(task());
    });
    receiver.recv().map_err(|_| "无法连接图形桌面")?
}

fn clipboard() -> Clipboard {
    Clipboard::get(&gdk::SELECTION_CLIPBOARD)
}

pub(super) struct Watcher {
    version: Arc<AtomicU64>,
    signal: Option<glib::SignalHandlerId>,
}

impl Watcher {
    pub(super) fn new() -> Result<Self> {
        on_main(|| {
            let version = Arc::new(AtomicU64::new(0));
            let changes = version.clone();
            let id = clipboard().connect_local("owner-change", false, move |_| {
                changes.fetch_add(1, Ordering::Release);
                None
            });
            Ok(Self {
                version,
                signal: Some(id),
            })
        })
    }

    pub(super) fn sequence(&self) -> u64 {
        self.version.load(Ordering::Acquire)
    }
}

impl Drop for Watcher {
    fn drop(&mut self) {
        if let Some(id) = self.signal.take() {
            glib::idle_add_once(move || clipboard().disconnect(id));
        }
    }
}

fn file_path(uri: &str) -> Result<PathBuf> {
    reqwest::Url::parse(uri)
        .ok()
        .filter(|url| url.scheme() == "file")
        .and_then(|url| url.to_file_path().ok())
        .ok_or_else(|| "无法读取本机文件引用".into())
}

pub(super) fn own_copy() -> bool {
    on_main(|| Ok(clipboard().wait_is_target_available(&gdk::Atom::intern(MARKER))))
        .unwrap_or(false)
}

pub(super) fn read(_automatic: bool) -> Result<Content> {
    on_main(|| {
        let board = clipboard();
        let targets = board.wait_for_targets().unwrap_or_default();
        let has = |name| targets.contains(&gdk::Atom::intern(name));
        if has(MARKER) {
            return Ok(Content::Own);
        }
        if has("x-kde-passwordManagerHint") {
            return Ok(Content::Empty);
        }
        if has("x-special/gnome-copied-files") {
            let data = board
                .wait_for_contents(&gdk::Atom::intern("x-special/gnome-copied-files"))
                .ok_or("文件列表不可用")?;
            let bytes = data.data();
            let mut lines = std::str::from_utf8(&bytes)
                .map_err(|_| "文件路径编码无效")?
                .trim_end_matches('\0')
                .lines();
            if matches!(lines.next(), Some("copy" | "cut")) {
                return Ok(Content::Paths(lines.map(file_path).collect::<Result<_>>()?));
            }
        }
        if has("text/uri-list") {
            let uris = board.wait_for_uris();
            if !uris.is_empty() && uris.iter().all(|u| u.starts_with("file:")) {
                return Ok(Content::Paths(
                    uris.iter()
                        .map(|u| file_path(u.as_str()))
                        .collect::<Result<_>>()?,
                ));
            }
        }
        for mime in [
            "image/png",
            "image/jpeg",
            "image/gif",
            "image/tiff",
            "image/bmp",
        ] {
            if has(mime) {
                if let Some(data) = board.wait_for_contents(&gdk::Atom::intern(mime)) {
                    if data.length() as u64 > MAX_SIZE {
                        return Err(TOO_LARGE.into());
                    }
                    return Ok(Content::Image(data.data()));
                }
            }
        }
        Ok(board
            .wait_for_text()
            .map_or(Content::Empty, |s| Content::Text(s.to_string())))
    })
}

pub(super) fn write_text(text: &str) -> Result<()> {
    let text = text.to_string();
    on_main(move || {
        let entries = [
            "UTF8_STRING",
            "text/plain;charset=utf-8",
            "text/plain",
            MARKER,
        ]
        .map(|name| TargetEntry::new(name, TargetFlags::empty(), u32::from(name == MARKER)));
        if !clipboard().set_with_data(&entries, move |_, data, info| {
            if info == 1 {
                data.set(&data.target(), 8, b"1");
            } else {
                data.set_text(&text);
            }
        }) {
            return Err("无法写入系统剪贴板".into());
        }
        Ok(())
    })
}

pub(super) fn pick_files() -> Result<Option<Vec<PathBuf>>> {
    on_main(|| {
        let panel = FileChooserNative::new(
            Some("选择要跨设备复制的文件"),
            None::<&gtk::Window>,
            FileChooserAction::Open,
            Some("选择"),
            Some("取消"),
        );
        panel.set_select_multiple(true);
        Ok((panel.run() == ResponseType::Accept).then(|| panel.filenames()))
    })
}

pub(super) fn destination(name: String) -> Result<Option<PathBuf>> {
    on_main(move || {
        let panel = FileChooserNative::new(
            Some("另存为"),
            None::<&gtk::Window>,
            FileChooserAction::Save,
            Some("保存"),
            Some("取消"),
        );
        panel.set_do_overwrite_confirmation(true);
        panel.set_current_name(&name);
        Ok(if panel.run() == ResponseType::Accept {
            panel.filename()
        } else {
            None
        })
    })
}
