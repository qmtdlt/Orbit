//! Single-item app clipboard. Remote notices never modify the local clipboard.
mod network;
mod wire;
use crate::clip_native::{self, Source};
use base64::{engine::general_purpose::STANDARD, Engine};
use network::Target;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    io::Write,
    net::{Shutdown, TcpStream},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc, Mutex,
    },
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use tauri::{Emitter, State};
use uuid::Uuid;

const MAX_BYTES: u64 = 1 << 30;
const CHUNK: u64 = 262144;
const MAX_PREVIEW: usize = 96 << 10;
const CHANGED: &str = "剪贴板已更新，请重新确认";
const OFFLINE: &str = "来源设备离线，请在对方设备上打开 Orbit";
const TOO_LARGE: &str = "超过共享剪贴板 1 GiB 上限";

pub(crate) fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

#[derive(Serialize, Deserialize, Clone, PartialEq)]
struct Offer {
    id: String,
    at: u64,
    kind: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    size: u64,
}
impl Offer {
    fn newer_than(&self, other: &Self) -> bool {
        self.id != other.id && (self.at, &self.id) > (other.at, &other.id)
    }
    fn valid(&self) -> bool {
        Uuid::parse_str(&self.id).is_ok_and(|v| v.to_string() == self.id)
            && self.at > 0
            && self.at <= now() + 300_000
            && matches!(self.kind.as_str(), "text" | "file" | "image" | "clear")
            && self.name.len() <= 255
            && (self.name.is_empty() && self.kind != "file"
                || !self.name.trim().is_empty() && !matches!(self.name.as_str(), "." | ".."))
            && (self.kind != "clear" || self.size == 0)
            && !self.name.chars().any(|c| {
                c.is_control()
                    || matches!(c,'/'|'\\'|'\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}')
            })
    }
    fn message(&self) -> Value {
        let mut m = json!(self);
        m["op"] = json!("offer");
        m
    }
}

struct Peer {
    session: String,
    socket: TcpStream,
    send: mpsc::SyncSender<Value>,
    lan: bool,
    preferred: bool,
    pending: Mutex<HashMap<String, mpsc::Sender<Value>>>,
}
impl Peer {
    fn close(&self) {
        let _ = self.socket.shutdown(Shutdown::Both);
        self.pending.lock().unwrap().clear();
    }
    fn enqueue(&self, m: Value) {
        if self.send.try_send(m).is_err() {
            self.close()
        }
    }
    fn request(&self, offer: &Offer, preview: bool, offset: u64) -> Result<Vec<u8>, String> {
        let request = Uuid::new_v4().to_string();
        let (tx, rx) = mpsc::channel();
        self.pending.lock().unwrap().insert(request.clone(), tx);
        self.enqueue(json!({"op":if preview{"preview"}else{"get"},"id":offer.id,"request":request,"offset":offset}));
        let response = rx.recv_timeout(Duration::from_secs(25));
        self.pending.lock().unwrap().remove(&request);
        let response = response.map_err(|e| match e {
            mpsc::RecvTimeoutError::Disconnected => OFFLINE,
            _ => "等待来源设备超时，请重试",
        })?;
        if response["op"] != "data"
            || response["id"] != offer.id
            || response["offset"].as_u64() != Some(offset)
        {
            return Err("来源内容已变更或无法读取，请重新复制".into());
        }
        let bytes = STANDARD
            .decode(response["data"].as_str().ok_or("接收内容无效")?)
            .map_err(|_| "接收数据无效")?;
        if (preview && bytes.len() > MAX_PREVIEW)
            || (!preview && bytes.len() as u64 != CHUNK.min(offer.size - offset))
        {
            return Err("接收数据大小不匹配".into());
        }
        Ok(bytes)
    }
}

struct Item {
    key: String,
    offer: Offer,
    source: Option<Arc<Source>>,
}
#[derive(Default)]
struct Board {
    latest: Option<Item>,
    preparing: Option<Offer>,
    links: HashMap<String, Arc<Peer>>,
    dialing: HashSet<(String, bool)>,
    notice: Option<String>,
}
impl Board {
    fn publication_time(&self, observed_at: Option<u64>) -> Option<u64> {
        let last = self.version().map_or(0, |v| v.at);
        // A newer remote offer or explicit command may have arrived during
        // debounce. Never re-date the pending system event to overtake it.
        match observed_at {
            Some(at) => (at > last).then_some(at),
            None => Some(now().max(last + 1)),
        }
    }

    fn version(&self) -> Option<&Offer> {
        self.preparing
            .as_ref()
            .or_else(|| self.latest.as_ref().map(|item| &item.offer))
    }

    fn accept_remote(&mut self, key: &str, offer: Offer) -> bool {
        if !offer.valid()
            || self
                .latest
                .as_ref()
                .is_some_and(|item| !offer.newer_than(&item.offer))
        {
            return false;
        }
        // An in-progress read might fail. Keep a valid incoming offer until
        // the read succeeds, and cancel the read if the remote copy is newer.
        if let Some(pending) = &self.preparing {
            if pending.id == offer.id {
                return false;
            }
            if offer.newer_than(pending) {
                self.preparing = None;
            }
        }
        self.latest = Some(Item {
            key: key.into(),
            offer,
            source: None,
        });
        self.notice = None;
        true
    }

    fn active(&self, key: &str, peer: &Arc<Peer>) -> bool {
        self.links.get(key).is_some_and(|p| Arc::ptr_eq(peer, p))
    }
    fn visible(&self) -> Option<&Item> {
        self.latest
            .as_ref()
            .filter(|item| !item.key.is_empty() && item.offer.kind != "clear")
    }
    fn current(&self, id: &str) -> Option<&Item> {
        self.visible().filter(|item| item.offer.id == id)
    }
}
struct Node {
    app: tauri::AppHandle,
    identity: wire::Credentials,
    targets: HashMap<String, Target>,
    state: Mutex<Board>,
    stopped: AtomicBool,
    canceled: AtomicBool,
    receiving: Mutex<()>,
}
impl Node {
    fn running(&self) -> bool {
        !self.stopped.load(Ordering::Acquire)
    }
    fn changed(&self) {
        let _ = self.app.emit("clip-changed", ());
    }
    fn snapshot(&self) -> Value {
        let board = self.state.lock().unwrap();
        let links = board
            .links
            .iter()
            .map(|(key, p)| (key, if p.lan { "局域网" } else { "Tailscale" }))
            .collect::<HashMap<_, _>>();
        let item = board.visible().map(|i| {
            let mut data = json!(i.offer);
            data["key"] = json!(i.key);
            if let Some(link) = board.links.get(&i.key) {
                data["session"] = json!(link.session);
            }
            data
        });
        json!({"item":item,"links":links,"notice":board.notice})
    }
    fn publish(&self, mut capture: Option<clip_native::Capture>) -> Result<bool, String> {
        if !self.running() {
            return Err("共享设置已变更，请重试".into());
        }
        if let Some(input) = &capture {
            if input.own_copy() {
                return Err("未重复共享来自 Orbit 的内容".into());
            }
            if input.stale() {
                return Err(CHANGED.into());
            }
        }
        // Retire our previous source immediately. Keep a remote item usable
        // until we actually have a replacement, even if the OS denies a read.
        let (mut offer, retired_local) = {
            let mut state = self.state.lock().unwrap();
            if !self.running() {
                return Err("共享设置已变更，请重试".into());
            }
            let Some(at) = state.publication_time(capture.as_ref().and_then(|c| c.observed_at))
            else {
                return Ok(false);
            };
            let offer = Offer {
                id: Uuid::new_v4().to_string(),
                at,
                name: String::new(),
                kind: "clear".into(),
                size: 0,
            };
            let retired = state.latest.as_mut().is_some_and(|item| {
                if item.source.take().is_none() {
                    return false;
                }
                // Keep the old version as a lower bound against replays, but
                // drop its owner so it cannot be displayed or re-advertised.
                item.key.clear();
                true
            });
            state.preparing = Some(offer.clone());
            state.notice = None;
            (offer, retired)
        };
        let reserved = |state: &Board| self.running() && state.preparing.as_ref() == Some(&offer);
        let result = if let Some(input) = &mut capture {
            if retired_local {
                self.changed();
            }
            let prepared = input.prepare(|| !reserved(&self.state.lock().unwrap()));
            if input.stale() {
                // A new OS item is pending on the monitor. Do not broadcast
                // the stale offer or an error caused by canceling its ZIP.
                let mut state = self.state.lock().unwrap();
                if reserved(&state) {
                    state.preparing = None;
                }
                return Err(CHANGED.into());
            }
            prepared.map(Some)
        } else {
            Ok(None)
        };
        let mut state = self.state.lock().unwrap();
        if !reserved(&state) {
            return Err(CHANGED.into());
        }
        state.preparing = None;
        let (mut source, mut error) = match result {
            Ok(value) => (value, None),
            Err(e) => (None, Some(e)),
        };
        if let Some(value) = &source {
            offer.name = value.name().into();
            offer.kind = value.kind().into();
            offer.size = value.size();
        }
        if !offer.valid() {
            error = Some("文件名或设备时间无效，无法共享".into());
            offer.kind = "clear".into();
            offer.name.clear();
            offer.size = 0;
            source = None;
        }
        state.notice = error
            .clone()
            .or_else(|| (offer.size > MAX_BYTES).then(|| TOO_LARGE.into()));
        if error.is_none()
            || state
                .latest
                .as_ref()
                .is_some_and(|item| item.key.is_empty())
        {
            for link in state.links.values() {
                link.enqueue(offer.message())
            }
            state.latest = Some(Item {
                key: self.identity.key.clone(),
                offer,
                source: source.map(Arc::new),
            });
        }
        drop(state);
        self.changed();
        error.map_or(Ok(true), Err)
    }

    fn dispatch(&self, key: &str, peer: &Arc<Peer>, msg: Value) -> Option<()> {
        let mut state = self.state.lock().unwrap();
        if !state.active(key, peer) || !self.running() {
            return None;
        }
        match msg.get("op")?.as_str()? {
            "ping" => {}
            "offer" => {
                let Ok(offer) = serde_json::from_value::<Offer>(msg) else {
                    return Some(());
                };
                if !state.accept_remote(key, offer) {
                    return Some(());
                }
                drop(state);
                self.changed()
            }
            "get" | "preview" => {
                let id = msg["id"].as_str()?;
                let request = msg["request"].as_str()?;
                if id.len() > 64 || request.len() > 64 {
                    return None;
                }
                let offset = msg["offset"].as_u64()?;
                let preview = msg["op"] == "preview";
                let source = state.current(id).and_then(|item| item.source.clone());
                drop(state);
                // Never accept a peer-supplied file path. Recheck after disk IO.
                let data = source.and_then(|src| {
                    if src.size() > MAX_BYTES || offset > src.size() {
                        return None;
                    }
                    if preview {
                        if offset != 0 || src.kind() == "file" {
                            return None;
                        }
                        src.preview().ok().filter(|b| b.len() <= MAX_PREVIEW)
                    } else {
                        src.read(offset, CHUNK.min(src.size() - offset) as usize)
                            .ok()
                    }
                });
                let mut response = json!({"id":id,"request":request,"offset":offset});
                let state = self.state.lock().unwrap();
                if !state.active(key, peer) || !self.running() {
                    return None;
                }
                if let Some(bytes) = data.filter(|_| state.current(id).is_some()) {
                    response["op"] = json!("data");
                    response["data"] = json!(STANDARD.encode(bytes));
                } else {
                    response["op"] = json!("error");
                    response["message"] = json!(CHANGED);
                }
                peer.enqueue(response);
            }
            "data" | "error" => {
                if let Some(tx) = peer
                    .pending
                    .lock()
                    .unwrap()
                    .remove(msg["request"].as_str()?)
                {
                    let _ = tx.send(msg);
                }
            }
            _ => return None,
        }
        Some(())
    }
    fn remote(&self, id: &str) -> Result<(Offer, Arc<Peer>), String> {
        let state = self.state.lock().unwrap();
        let item = state.current(id).ok_or(CHANGED)?;
        if !self.running() {
            return Err(OFFLINE.into());
        }
        if item.offer.size > MAX_BYTES {
            return Err(TOO_LARGE.into());
        }
        Ok((
            item.offer.clone(),
            state.links.get(&item.key).cloned().ok_or(OFFLINE)?,
        ))
    }

    fn check_transfer(&self, offer: &Offer, peer: &Arc<Peer>) -> Result<(), String> {
        let (current, channel) = self.remote(&offer.id)?;
        if current != *offer || !Arc::ptr_eq(&channel, peer) {
            return Err(CHANGED.into());
        }
        Ok(())
    }
    fn receive(
        &self,
        offer: &Offer,
        peer: &Arc<Peer>,
        output: &mut impl Write,
    ) -> Result<(), String> {
        let _lock = self
            .receiving
            .try_lock()
            .map_err(|_| "另一个文件正在接收")?;
        self.canceled.store(false, Ordering::Release);
        let mut offset = 0;
        let mut last = Instant::now();
        loop {
            self.check_transfer(offer, peer)?;
            let data = peer.request(offer, false, offset)?;
            if self.canceled.load(Ordering::Acquire) {
                return Err("已取消接收".into());
            }
            self.check_transfer(offer, peer)?;
            output
                .write_all(&data)
                .map_err(|_| "写入失败，请检查磁盘剩余空间")?;
            offset += data.len() as u64;
            if offset == offer.size {
                return Ok(());
            }
            if last.elapsed() >= Duration::from_millis(180) {
                let _ = self
                    .app
                    .emit("clip-progress", json!({"id":offer.id,"bytes":offset}));
                last = Instant::now();
            }
        }
    }
    fn pull(&self, id: String, action: String) -> Result<Value, String> {
        let (offer, peer) = self.remote(&id)?;
        match action.as_str() {
            "preview" => {
                if !matches!(offer.kind.as_str(), "text" | "image") {
                    return Err("该类型无需预览".into());
                }
                let bytes = peer.request(&offer, true, 0)?;
                self.check_transfer(&offer, &peer)?;
                if offer.kind == "text" {
                    let s = String::from_utf8(bytes).map_err(|_| "无效文字")?;
                    return Ok(json!(s.chars().take(160).collect::<String>()));
                }
                let mime = image_mime(&bytes, true)?;
                Ok(json!(format!(
                    "data:{mime};base64,{}",
                    STANDARD.encode(bytes)
                )))
            }
            "save" => {
                let name = if offer.name.is_empty() {
                    "文字.txt"
                } else {
                    &offer.name
                };
                clip_native::save_file(name, |f| self.receive(&offer, &peer, f)).map(Value::Bool)
            }

            "attach" | "copy" => {
                let limit = match (action.as_str(), offer.kind.as_str()) {
                    ("attach", "text") => 32 << 10,
                    ("attach", "image") => 8 << 20,
                    ("attach", "file") => 20 << 20,
                    ("copy", "text") => 20 << 20,
                    _ => return Err("请使用另存为".into()),
                };
                if offer.size > limit {
                    return Err("内容过大，请使用另存为".into());
                }
                let mut bytes = Vec::with_capacity(offer.size as usize);
                self.receive(&offer, &peer, &mut bytes)?;
                if offer.kind == "text" {
                    let text = String::from_utf8(bytes).map_err(|_| "接收的文字无效")?;
                    if action == "copy" {
                        clip_native::copy_text(&text)?;
                        return Ok(Value::Bool(true));
                    }
                    return Ok(json!({"text":text}));
                }
                let mime = if offer.kind == "image" {
                    image_mime(&bytes, false)?
                } else {
                    "application/octet-stream"
                };
                Ok(json!({"mime":mime,"data":STANDARD.encode(bytes)}))
            }
            _ => Err("无法识别的剪贴板操作".into()),
        }
    }
}

fn image_mime(bytes: &[u8], preview: bool) -> Result<&'static str, String> {
    use image::ImageFormat;
    let format = image::guess_format(bytes).map_err(|_| "无法识别图片")?;
    let mime = match format {
        ImageFormat::Png => "image/png",
        ImageFormat::Jpeg => "image/jpeg",
        ImageFormat::Gif if !preview => "image/gif",
        _ => return Err("仅支持 PNG、JPEG、GIF 图片".into()),
    };
    let (w, h) = image::ImageReader::with_format(std::io::Cursor::new(bytes), format)
        .into_dimensions()
        .map_err(|_| "无法读取图片尺寸")?;
    if preview && u64::from(w) * u64::from(h) > 1_000_000 {
        return Err("图片预览过大".into());
    }
    if w == 0 || h == 0 || u64::from(w) * u64::from(h) > 40_000_000 {
        return Err("图片超过 4000 万像素或尺寸无效".into());
    }
    Ok(mime)
}

#[derive(Deserialize)]
pub struct Setup {
    identity: wire::Identity,
    targets: HashMap<String, Target>,
}
struct Runtime {
    node: Arc<Node>,
    _monitor: clip_native::Monitor,
    listener: Option<thread::JoinHandle<()>>,
}
impl Drop for Runtime {
    fn drop(&mut self) {
        self.node.stopped.store(true, Ordering::Release);
        for link in self.node.state.lock().unwrap().links.values() {
            link.close()
        }
        if let Some(thread) = self.listener.take() {
            let _ = thread.join();
        }
    }
}
#[derive(Default)]
pub struct Clipboard(Mutex<Option<Runtime>>, std::sync::atomic::AtomicU64);
impl Clipboard {
    fn current(&self) -> Result<Arc<Node>, String> {
        self.0
            .lock()
            .unwrap()
            .as_ref()
            .map(|r| r.node.clone())
            .ok_or("共享剪贴板未启用".into())
    }
    pub fn stop(&self) -> u64 {
        let mut slot = self.0.lock().unwrap();
        let epoch = self.1.fetch_add(1, Ordering::AcqRel) + 1;
        slot.take();
        epoch
    }
}

#[tauri::command]
pub async fn clip_configure(
    app: tauri::AppHandle,
    state: State<'_, Clipboard>,
    setup: Option<Setup>,
) -> Result<(), String> {
    // GTK clipboard initialization may wait for the UI thread. Let that
    // thread invalidate this configuration without waiting for initialization.
    let epoch = state.stop();
    let Some(setup) = setup else { return Ok(()) };
    if setup.targets.is_empty() {
        return Ok(());
    }
    let identity = setup
        .identity
        .credentials(&setup.targets)
        .ok_or("请重新核对工作空间身份和共享设备")?;
    let node = Arc::new(Node {
        app,
        identity,
        targets: setup.targets,
        stopped: AtomicBool::new(false),
        state: Default::default(),
        canceled: AtomicBool::new(false),
        receiving: Mutex::new(()),
    });
    let check = node.clone();
    let capture = node.clone();
    let monitor = clip_native::start_monitor(
        move |at| {
            check.running()
                && check
                    .state
                    .lock()
                    .unwrap()
                    .publication_time(Some(at))
                    .is_some()
        },
        // Capture failures are exposed through the board notice.
        move |input| capture.publish(Some(input)).unwrap_or(false),
    )?;
    let mut slot = state.inner().0.lock().unwrap();
    if epoch != state.inner().1.load(Ordering::Acquire) {
        return Ok(());
    }
    let listener = node.listen()?;
    let discover = node.clone();
    thread::spawn(move || discover.discover());
    *slot = Some(Runtime {
        node,
        _monitor: monitor,
        listener: Some(listener),
    });
    Ok(())
}

#[tauri::command]
pub async fn clip_status(state: State<'_, Clipboard>) -> Result<Value, String> {
    Ok(state.current()?.snapshot())
}

#[tauri::command]
pub async fn clip_pull(
    state: State<'_, Clipboard>,
    id: String,
    action: String,
) -> Result<Value, String> {
    let node = state.current()?;
    tauri::async_runtime::spawn_blocking(move || node.pull(id, action))
        .await
        .map_err(|_| "接收失败")?
}

#[tauri::command]
pub async fn clip_publish_file(state: State<'_, Clipboard>) -> Result<bool, String> {
    let node = state.current()?;
    let picked = tauri::async_runtime::spawn_blocking(clip_native::pick_file)
        .await
        .map_err(|_| "文件选择失败")??;
    let Some(selection) = picked else {
        return Ok(false);
    };
    {
        let slot = state.inner().0.lock().unwrap();
        let active = slot.as_ref().ok_or("共享剪贴板未启用")?;
        if !Arc::ptr_eq(&node, &active.node) {
            return Err("共享设置已变更，请重试".into());
        }
        active._monitor.discard_pending();
    }
    tauri::async_runtime::spawn_blocking(move || node.publish(Some(selection)))
        .await
        .map_err(|_| "文件读取失败")?
}

#[tauri::command]
pub async fn clip_publish_current(state: State<'_, Clipboard>) -> Result<bool, String> {
    let (node, capture) = {
        let slot = state.inner().0.lock().unwrap();
        let active = slot.as_ref().ok_or("共享剪贴板未启用")?;
        (active.node.clone(), active._monitor.current())
    };
    tauri::async_runtime::spawn_blocking(move || node.publish(Some(capture)))
        .await
        .map_err(|_| "读取本机剪贴板失败")?
}

#[tauri::command]
pub fn clip_clear(state: State<'_, Clipboard>) -> Result<(), String> {
    let node = {
        let slot = state.inner().0.lock().unwrap();
        let active = slot.as_ref().ok_or("共享剪贴板未启用")?;
        active._monitor.discard_pending();
        active.node.clone()
    };
    node.publish(None).map(|_| ())
}

#[tauri::command]
pub fn clip_cancel(state: State<'_, Clipboard>) {
    if let Ok(node) = state.current() {
        node.canceled.store(true, Ordering::Release)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(at: u64) -> Offer {
        Offer {
            id: Uuid::new_v4().to_string(),
            at,
            kind: "text".into(),
            name: String::new(),
            size: 1,
        }
    }

    #[test]
    fn delayed_monitor_event_cannot_replace_a_newer_offer() {
        let mut board = Board::default();
        assert!(board.accept_remote("phone", text(20)));
        assert_eq!(board.publication_time(Some(10)), None);
        assert_eq!(board.publication_time(Some(20)), None);
        assert_eq!(board.publication_time(Some(21)), Some(21));
        board.preparing = Some(text(30));
        assert_eq!(board.publication_time(Some(25)), None);
        assert!(board.publication_time(None).unwrap() > 30);
    }

    #[test]
    fn remote_copy_survives_an_unreadable_local_clipboard() {
        let mut board = Board::default();
        let phone = text(10);
        board.preparing = Some(text(11));
        assert!(board.accept_remote("phone", phone.clone()));
        assert_eq!(board.version().unwrap().at, 11);
        board.preparing = None;
        assert!(board.current(&phone.id).is_some());
        assert!(!board.accept_remote("phone", Offer { at: 12, ..phone }));
        assert!(!board.accept_remote("tablet", text(9)));
    }

    #[test]
    fn newer_remote_copy_supersedes_an_unfinished_local_capture() {
        let mut board = Board {
            preparing: Some(text(10)),
            ..Board::default()
        };
        assert!(!board.accept_remote("phone", text(0)));
        assert!(board.preparing.is_some());
        assert!(board.accept_remote("phone", text(11)));
        assert!(board.preparing.is_none());
        assert_eq!(board.visible().unwrap().key, "phone");
    }
}
