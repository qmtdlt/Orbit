use base64::{engine::general_purpose::STANDARD, Engine};
use reqwest::{
    header::{CONTENT_TYPE, COOKIE, ORIGIN},
    Client, Url,
};
use rustls::{
    client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
    crypto::{self, ring},
    pki_types::{CertificateDer, ServerName, UnixTime},
    DigitallySignedStruct, SignatureScheme,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    net::Ipv4Addr,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use tauri::State;
use tokio::{sync::OnceCell, task::JoinSet};
use uuid::Uuid;
use x509_parser::parse_x509_certificate;

pub const ADMIN: &str = "http://127.0.0.1:47822";
const LOCAL: &str = "http://127.0.0.1:47821";
const VAULT_ERROR: &str = "无法读写系统凭据，请检查钥匙串或凭据管理器";
type Result<T> = std::result::Result<T, String>;

#[derive(Clone, PartialEq, Serialize, Deserialize)]
struct Credential {
    origin: String,
    ticket: String,
    local: bool,
    pin: String,
    port: u16,
    addresses: Vec<Ipv4Addr>,
    #[serde(default)]
    manual: Option<Ipv4Addr>,
}
impl Credential {
    fn update(&mut self, info: &Value) {
        let Some(pin) = info["lanKey"].as_str().filter(|s| s.len() == 64) else {
            return;
        };
        let Some(port) = info["lanPort"]
            .as_str()
            .and_then(|s| s.parse::<u16>().ok())
            .filter(|n| *n > 0)
        else {
            return;
        };
        self.pin = pin.into();
        self.port = port;
        self.addresses = info["lanAddresses"]
            .as_str()
            .unwrap_or_default()
            .split(',')
            .filter_map(|s| s.parse::<Ipv4Addr>().ok())
            .filter(Ipv4Addr::is_private)
            .take(8)
            .collect();
    }
    fn save(&self, id: &str) -> Result<()> {
        entry(id)?
            .set_password(&serde_json::to_string(self).map_err(|_| VAULT_ERROR)?)
            .map_err(|_| VAULT_ERROR.into())
    }
}
fn entry(id: &str) -> Result<keyring::Entry> {
    Uuid::parse_str(id).map_err(|_| "无效的设备 ID")?;
    keyring::Entry::new("com.qmtdlt.orbit.desktop", id).map_err(|_| VAULT_ERROR.into())
}

// Replacing the cell invalidates both an in-flight discovery and its cached result.
type RouteCell = Arc<OnceCell<(Instant, Result<Arc<Route>>)>>;

#[derive(Default)]
pub struct Bridge {
    pending: Mutex<HashMap<String, (Instant, Credential)>>,
    renewals: Mutex<HashMap<String, (Instant, String, Credential)>>,
    credentials: Mutex<HashMap<String, Credential>>,
    routes: Mutex<HashMap<String, HashMap<Policy, RouteCell>>>,
}
#[derive(Clone, Copy, PartialEq, Eq, Hash, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Policy {
    Automatic,
    LanOnly,
    TailscaleOnly,
}
#[derive(Clone)]
pub struct Route {
    client: Client,
    base: String,
    pub label: &'static str,
    pub host: String,
    pub alias: String,
}
fn client() -> reqwest::ClientBuilder {
    Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(6))
        .timeout(Duration::from_secs(115))
}
fn network(e: reqwest::Error) -> String {
    if e.is_timeout() {
        "连接超时，请检查电脑和通讯方式".into()
    } else {
        "无法连接 Orbit Core，请检查服务及网络".into()
    }
}
async fn read(mut response: reqwest::Response, max: usize) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(network)? {
        if bytes.len() + chunk.len() > max {
            return Err("响应过大".into());
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes)
}
async fn post(base: &str, origin: &str, path: &str, body: Value) -> Result<Value> {
    let res = client()
        .build()
        .map_err(network)?
        .post(format!("{base}{path}"))
        .header(ORIGIN, origin)
        .json(&body)
        .send()
        .await
        .map_err(network)?;
    let status = res.status();
    let v: Value =
        serde_json::from_slice(&read(res, 1 << 20).await?).map_err(|_| "配对响应格式错误")?;
    if !status.is_success() {
        return Err(v["error"].as_str().unwrap_or("配对失败").into());
    }
    Ok(v)
}
fn field<'a>(v: &'a Value, key: &str) -> Result<&'a str> {
    v[key]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "配对缺少必要字段".into())
}

#[tauri::command]
pub async fn pair(state: State<'_, Bridge>, link: Option<String>, name: String) -> Result<Value> {
    let local = link.is_none();
    let link = match link {
        Some(value) => value,
        None => field(&post(ADMIN, ADMIN, "/invite", json!({})).await?, "link")?.to_owned(),
    };
    let invalid = "请粘贴电脑管理页生成的完整 HTTPS 配对链接";
    let url = Url::parse(link.trim()).map_err(|_| invalid)?;
    if url.scheme() != "https"
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.path() != "/"
    {
        return Err(invalid.into());
    }
    let token = url
        .fragment()
        .and_then(|s| s.strip_prefix("pair="))
        .filter(|s| !s.is_empty() && s.bytes().all(valid_char))
        .ok_or(invalid)?;
    let origin = url.origin().ascii_serialization();
    let data = post(
        if local { LOCAL } else { &origin },
        &origin,
        "/pair/request",
        json!({"invite":token,"name":name}),
    )
    .await?;
    let id = Uuid::new_v4().to_string();
    let secret = Credential {
        origin,
        ticket: field(&data, "ticket")?.into(),
        local,
        pin: String::new(),
        port: 0,
        addresses: vec![],
        manual: None,
    };
    let mut pending = state.pending.lock().unwrap();
    pending.retain(|_, (t, _)| t.elapsed().as_secs() < 300);
    pending.insert(id.clone(), (Instant::now(), secret));
    Ok(json!({"id":id,"code":field(&data,"code")?}))
}
#[tauri::command]
pub async fn poll_pair(state: State<'_, Bridge>, id: String) -> Result<Value> {
    let (created, mut secret) = state
        .pending
        .lock()
        .unwrap()
        .get(&id)
        .cloned()
        .ok_or("配对已取消")?;
    if created.elapsed().as_secs() > 300 {
        return Err("配对已过期".into());
    }
    let info = post(
        if secret.local { LOCAL } else { &secret.origin },
        &secret.origin,
        "/pair/status",
        json!({"ticket":secret.ticket}),
    )
    .await?;
    if info["status"] == "waiting" {
        return Ok(Value::Null);
    }
    if info["status"] != "paired" {
        return Err("配对未通过".into());
    }
    secret.update(&info);
    let mut pending = state.pending.lock().unwrap();
    if pending.remove(&id).is_none() {
        return Err("配对已取消".into());
    }
    secret.save(&id)?;
    Ok(
        json!({"id":id,"name":info["name"],"os":info["os"],"local":secret.local,"origin":secret.origin}),
    )
}
#[tauri::command]
pub fn forget(state: State<'_, Bridge>, id: String) -> Result<()> {
    state.pending.lock().unwrap().remove(&id);
    state.renewals.lock().unwrap().remove(&id);
    let mut credentials = state.credentials.lock().unwrap();
    match entry(&id)?.delete_credential() {
        Ok(()) | Err(keyring::Error::NoEntry) => {}
        Err(_) => return Err(VAULT_ERROR.into()),
    }
    credentials.remove(&id);
    state.routes.lock().unwrap().remove(&id);
    Ok(())
}

// The paired Core pins SHA-256 of the uncompressed P-256 point, not the
// short-lived LAN certificate. rustls still verifies proof of the private key.
#[derive(Debug)]
struct LanPin(String);
impl ServerCertVerifier for LanPin {
    fn verify_server_cert(
        &self,
        end: &CertificateDer<'_>,
        _: &[CertificateDer<'_>],
        _: &ServerName<'_>,
        _: &[u8],
        _: UnixTime,
    ) -> std::result::Result<ServerCertVerified, rustls::Error> {
        let (_, cert) = parse_x509_certificate(end.as_ref())
            .map_err(|_| rustls::Error::General("LAN certificate".into()))?;
        let key = cert.public_key().subject_public_key.data.as_ref();
        if key.len() != 65
            || key[0] != 4
            || !cert.validity().is_valid()
            || format!("{:x}", Sha256::digest(key)) != self.0
        {
            return Err(rustls::Error::General("LAN identity mismatch".into()));
        }
        Ok(ServerCertVerified::assertion())
    }
    fn verify_tls12_signature(
        &self,
        m: &[u8],
        c: &CertificateDer<'_>,
        s: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        crypto::verify_tls12_signature(
            m,
            c,
            s,
            &ring::default_provider().signature_verification_algorithms,
        )
    }
    fn verify_tls13_signature(
        &self,
        m: &[u8],
        c: &CertificateDer<'_>,
        s: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        crypto::verify_tls13_signature(
            m,
            c,
            s,
            &ring::default_provider().signature_verification_algorithms,
        )
    }
    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        vec![SignatureScheme::ECDSA_NISTP256_SHA256]
    }
}
async fn probe_lan(lan: &Client, targets: Vec<(Ipv4Addr, u16)>) -> Option<(Ipv4Addr, u16)> {
    let mut seen = std::collections::HashSet::new();
    let mut candidates = targets.into_iter().filter(|t| seen.insert(*t)).take(12);
    let mut probes = JoinSet::new();
    loop {
        while probes.len() < 4 {
            let Some((addr, port)) = candidates.next() else {
                break;
            };
            // Only probe readiness without credentials. Dropping the set cancels
            // outstanding probes, and the caller submits the actual request once.
            let client = lan.clone();
            probes.spawn(async move {
                client
                    .get(format!("https://{addr}:{port}/orbit/ready"))
                    .timeout(Duration::from_millis(850))
                    .send()
                    .await
                    .is_ok_and(|r| r.status() == 204)
                    .then_some((addr, port))
            });
        }
        if let Ok(Some(endpoint)) = probes.join_next().await? {
            return Some(endpoint);
        }
    }
}

async fn choose(secret: &Credential, policy: Policy) -> Result<Route> {
    let mut route = Route {
        client: client().build().map_err(network)?,
        base: secret.origin.clone(),
        label: "Tailscale",
        host: Url::parse(&secret.origin)
            .map_err(|_| "电脑地址无效")?
            .host_str()
            .ok_or("电脑地址无效")?
            .into(),
        alias: format!("orbit-{:x}", Sha256::digest(secret.origin.as_bytes())),
    };
    if secret.local && policy == Policy::Automatic {
        route.base = LOCAL.into();
        route.label = "本机";
        return Ok(route);
    }
    if policy != Policy::TailscaleOnly && !secret.pin.is_empty() {
        let tls = rustls::ClientConfig::builder_with_provider(Arc::new(ring::default_provider()))
            .with_safe_default_protocol_versions()
            .map_err(|e| e.to_string())?
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(LanPin(secret.pin.clone())))
            .with_no_client_auth();
        let lan = client()
            .use_preconfigured_tls(tls)
            .build()
            .map_err(network)?;
        let mut targets = vec![];
        targets.extend(secret.manual.map(|ip| (ip, secret.port)));
        targets.extend(discover(&secret.pin));
        targets.extend(secret.addresses.iter().map(|ip| (*ip, secret.port)));
        // Twelve candidates fit into three 850ms waves. Bound the whole search
        // even if connection setup is slow or tasks are delayed.
        if let Ok(Some((addr, port))) =
            tokio::time::timeout(Duration::from_millis(2700), probe_lan(&lan, targets)).await
        {
            return Ok(Route {
                client: lan,
                base: format!("https://{addr}:{port}"),
                label: "局域网",
                host: addr.to_string(),
                alias: route.alias,
            });
        }
    }
    if policy == Policy::LanOnly {
        return Err("局域网不可用。请检查同一网络下的 Core 地址和证书。".into());
    }
    Ok(route)
}
impl Bridge {
    fn credential(&self, id: &str) -> Result<Credential> {
        let mut cache = self.credentials.lock().unwrap();
        if let Some(c) = cache.get(id) {
            return Ok(c.clone());
        }
        let raw = entry(id)?.get_password().map_err(|_| VAULT_ERROR)?;
        let c: Credential = serde_json::from_str(&raw).map_err(|_| VAULT_ERROR)?;
        cache.insert(id.into(), c.clone());
        Ok(c)
    }
    async fn route(&self, id: &str, c: &Credential, policy: Policy) -> Result<Arc<Route>> {
        let cell = {
            // Credential edits and forget() take these locks in the same order.
            let credentials = self.credentials.lock().unwrap();
            if credentials.get(id) != Some(c) {
                return Err("电脑配置已改变，请重试".into());
            }
            let mut cache = self.routes.lock().unwrap();
            let routes = cache.entry(id.to_owned()).or_default();
            let slot = routes.entry(policy).or_default();
            if slot.get().is_some_and(|(at, result)| {
                result.is_err() || at.elapsed() >= Duration::from_secs(20)
            }) {
                *slot = RouteCell::default();
            }
            slot.clone()
        };
        let (_, result) = cell
            .get_or_init(|| async {
                let result = choose(c, policy).await.map(Arc::new);
                (Instant::now(), result)
            })
            .await;
        // A slow probe must not use an old pin or submit a request after removal.
        if self.credentials.lock().unwrap().get(id) != Some(c) {
            return Err("电脑配置已改变，请重试".into());
        }
        result.clone()
    }
    fn failed_route(&self, id: &str, policy: Policy, route: &Arc<Route>) {
        // A delayed failure must not evict a newer discovery or a different policy.
        let mut cache = self.routes.lock().unwrap();
        if let Some(routes) = cache.get_mut(id) {
            if let Some((_, Ok(current))) = routes.get(&policy).and_then(|slot| slot.get()) {
                if Arc::ptr_eq(current, route) {
                    routes.remove(&policy);
                }
            }
        }
    }
    pub async fn ssh_route(&self, id: &str, policy: Policy, port: u16) -> Result<Route> {
        let c = self.credential(id)?;
        if c.local {
            return Err("请从右上角打开本地终端".into());
        }
        // Probe only TCP reachability. OpenSSH handles the one authenticated
        // connection, so key mismatches and auth failures never trigger retries.
        if policy != Policy::TailscaleOnly {
            if let Some(ip) = c.manual {
                if policy == Policy::LanOnly || ssh_reachable(ip, port).await? {
                    if self.credentials.lock().unwrap().get(id) != Some(&c) {
                        return Err("电脑配置已改变，请重试".into());
                    }
                    return Ok(Route {
                        client: client().build().map_err(network)?,
                        base: c.origin.clone(),
                        label: "局域网",
                        host: ip.to_string(),
                        alias: format!("orbit-{:x}", Sha256::digest(c.origin.as_bytes())),
                    });
                }
            }
        }
        let route = self.route(id, &c, policy).await?;
        if policy == Policy::Automatic && route.label == "局域网" {
            let ip = route.host.parse::<Ipv4Addr>().map_err(|_| "SSH 地址无效")?;
            if Some(ip) == c.manual || !ssh_reachable(ip, port).await? {
                return self
                    .route(id, &c, Policy::TailscaleOnly)
                    .await
                    .map(|r| (*r).clone());
            }
        }
        if self.credentials.lock().unwrap().get(id) != Some(&c) {
            return Err("电脑配置已改变，请重试".into());
        }
        Ok((*route).clone())
    }
}

async fn ssh_reachable(ip: Ipv4Addr, port: u16) -> Result<bool> {
    use std::io::ErrorKind;
    match tokio::time::timeout(
        Duration::from_millis(1500),
        tokio::net::TcpStream::connect((ip, port)),
    )
    .await
    {
        Err(_) => Ok(false),
        Ok(Ok(_)) => Ok(true),
        Ok(Err(e))
            if matches!(
                e.kind(),
                ErrorKind::ConnectionRefused
                    | ErrorKind::TimedOut
                    | ErrorKind::HostUnreachable
                    | ErrorKind::NetworkUnreachable
                    | ErrorKind::NetworkDown
                    | ErrorKind::AddrNotAvailable
            ) =>
        {
            Ok(false)
        }
        Ok(Err(e)) => Err(format!("无法探测 SSH 连接，{e}")),
    }
}

fn valid_char(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_' || b == b'-'
}
fn allowed(path: &str, post: bool) -> bool {
    let parts: Vec<_> = path.split('/').collect();
    if parts
        .iter()
        .any(|s| s.is_empty() || !s.bytes().all(valid_char))
    {
        return false;
    }
    matches!(
        (post, parts.as_slice()),
        (false, ["host" | "conversations" | "workspace" | "access"])
            | (false, ["access", "policy"])
            | (false, ["usage", "codex" | "antigravity" | "openai"])
            | (true, ["usage", "codex", "reset"])
            | (true, ["workspace", "invite" | "quick-prompts"])
            | (true, ["sessions", _, "outbox", "file"])
            | (true, ["folders" | "workspace" | "access"])
            | (
                false,
                ["sessions", _, "images", _] | ["sessions", _, "writer"]
            )
            | (true, ["projects" | "transcriptions"])
            | (
                true,
                [
                    "projects",
                    _,
                    "sessions" | "html-preview" | "git-changes" | "remove"
                ]
            )
            | (
                true,
                [
                    "sessions",
                    _,
                    "updates"
                        | "live"
                        | "takeover"
                        | "prompts"
                        | "stop"
                        | "goal"
                        | "side"
                        | "release"
                        | "config"
                        | "permission"
                        | "outbox"
                        | "archive"
                        | "plugins"
                ]
            )
    )
}

#[tauri::command]
pub async fn request(
    state: State<'_, Bridge>,
    id: String,
    policy: Policy,
    path: String,
    body: Option<Value>,
) -> Result<Value> {
    if !allowed(&path, body.is_some()) {
        return Err("不支持的 Orbit 接口".into());
    }
    let mut cred = state.credential(&id)?;
    let route = state.route(&id, &cred, policy).await?;
    let url = format!("{}/v1/{path}", route.base);
    let req = match body {
        Some(v) if path == "transcriptions" => route
            .client
            .post(url)
            .header(CONTENT_TYPE, "audio/mp4")
            .body(
                STANDARD
                    .decode(v.as_str().ok_or("录音无效")?)
                    .map_err(|_| "录音无效")?,
            ),
        // These requests return immediately. A dead route must not consume
        // the entire user confirmation window before another Core can reply.
        Some(v) if path == "workspace/quick-prompts" => route
            .client
            .post(url)
            .timeout(Duration::from_secs(10))
            .json(&v),
        Some(v) => route.client.post(url).json(&v),
        None => route.client.get(url),
    };
    let res = req
        .header("X-Orbit-Permissions", "1")
        .header(ORIGIN, &cred.origin)
        .header(COOKIE, format!("__Host-orbit-device={}", cred.ticket))
        .send()
        .await
        .map_err(|e| {
            state.failed_route(&id, policy, &route);
            network(e)
        })?;
    let status = res.status();
    let bytes = read(res, 64 << 20).await?;
    let data = if status.is_success() && path.ends_with("/html-preview") {
        Value::String(String::from_utf8_lossy(&bytes).into_owned())
    } else if status.is_success() && (path.contains("/images/") || path.ends_with("/outbox/file")) {
        Value::String(STANDARD.encode(bytes))
    } else {
        serde_json::from_slice::<Value>(&bytes)
            .map_err(|_| format!("Core 响应格式错误（{status}）"))?
    };
    {
        let mut cache = state.credentials.lock().unwrap();
        let old = cache
            .get_mut(&id)
            .filter(|old| old.ticket == cred.ticket)
            .ok_or("电脑凭据已更新，请重新同步")?;
        if status.is_success() && path == "host" {
            cred.manual = old.manual;
            cred.update(&data);
            if old.pin != cred.pin || old.port != cred.port || old.addresses != cred.addresses {
                cred.save(&id)?;
                *old = cred;
                state.routes.lock().unwrap().remove(&id);
            }
        }
    }
    Ok(json!({"status":status.as_u16(),"route":route.label,"data":data}))
}

// Bonjour is a hint only. Every candidate still has to pass the pinned TLS probe.
fn discover(pin: &str) -> Vec<(Ipv4Addr, u16)> {
    use mdns_sd::{ServiceDaemon, ServiceEvent};
    use std::sync::OnceLock;
    type Registry = Mutex<HashMap<String, (Instant, Vec<(Ipv4Addr, u16)>)>>;
    static FOUND: OnceLock<Registry> = OnceLock::new();
    let Some(prefix) = pin.get(..16) else {
        return vec![];
    };
    let found = FOUND.get_or_init(|| {
        std::thread::spawn(|| {
            let Ok(daemon) = ServiceDaemon::new() else {
                return;
            };
            let Ok(events) = daemon.browse("_orbit-core._tcp.local.") else {
                return;
            };
            while let Ok(event) = events.recv() {
                let Some(registry) = FOUND.get() else {
                    continue;
                };
                let mut map = registry.lock().unwrap();
                match event {
                    ServiceEvent::ServiceResolved(info) => {
                        let name = info.get_fullname().to_ascii_lowercase();
                        if name.starts_with("orbit-") && map.len() < 512 {
                            let ips = info
                                .get_addresses_v4()
                                .into_iter()
                                .filter(|ip| ip.is_private())
                                .take(8)
                                .map(|ip| (*ip, info.get_port()))
                                .collect();
                            map.insert(name, (Instant::now(), ips));
                        }
                    }
                    ServiceEvent::ServiceRemoved(_, name) => {
                        map.remove(&name.to_ascii_lowercase());
                    }
                    _ => {}
                }
            }
        });
        Mutex::default()
    });
    let mut entries = found.lock().unwrap();
    entries.retain(|_, (at, _)| at.elapsed().as_secs() < 300);
    entries
        .get(&format!("orbit-{prefix}._orbit-core._tcp.local."))
        .map(|v| v.1.clone())
        .unwrap_or_default()
}

#[tauri::command]
pub fn manual_lan(state: State<'_, Bridge>, id: String, address: String) -> Result<()> {
    let manual = if address.trim().is_empty() {
        None
    } else {
        Some(
            address
                .trim()
                .parse::<Ipv4Addr>()
                .ok()
                .filter(Ipv4Addr::is_private)
                .ok_or("请输入局域网 IPv4 地址")?,
        )
    };
    state.credential(&id)?;
    let mut cache = state.credentials.lock().unwrap();
    let secret = cache.get_mut(&id).ok_or("设备已移除")?;
    let mut next = secret.clone();
    next.manual = manual;
    next.save(&id)?;
    *secret = next;
    state.routes.lock().unwrap().remove(&id);
    Ok(())
}

#[tauri::command]
pub fn binding(state: State<'_, Bridge>, id: String) -> Result<String> {
    Ok(format!(
        "{:x}",
        Sha256::digest(state.credential(&id)?.ticket.as_bytes())
    ))
}

// Called only after the client has verified the signed roster. The replacement
// ticket must also have been issued for this exact expired ticket by Core.
#[tauri::command]
pub fn renew(state: State<'_, Bridge>, id: String, replacement: String) -> Result<()> {
    let (issued, digest, mut next) = state
        .renewals
        .lock()
        .unwrap()
        .remove(&replacement)
        .ok_or("续期凭据无效")?;
    state.credential(&id)?;
    let mut cache = state.credentials.lock().unwrap();
    let old = cache.get(&id).ok_or("电脑已移除")?;
    if issued.elapsed() > Duration::from_secs(300)
        || old.origin != next.origin
        || digest != format!("{:x}", Sha256::digest(old.ticket.as_bytes()))
    {
        return Err("原电脑授权已改变，无法续期".into());
    }
    next.manual = old.manual;
    next.save(&id)?;
    cache.insert(id.clone(), next);
    state.routes.lock().unwrap().remove(&id);
    Ok(())
}

async fn on_this_machine(origin: &str) -> bool {
    let Ok(c) = client().build() else {
        return false;
    };
    let Ok(res) = c
        .get(format!("{ADMIN}/state"))
        .timeout(Duration::from_millis(600))
        .send()
        .await
    else {
        return false;
    };
    let Ok(bytes) = read(res, 1 << 20).await else {
        return false;
    };
    serde_json::from_slice::<Value>(&bytes).is_ok_and(|v| v["public"] == origin)
}

// These two endpoints carry no device cookie. Never pass an issued ticket to the WebView.
#[tauri::command]
pub async fn exchange(
    state: State<'_, Bridge>,
    origin: String,
    policy: Policy,
    lan: Option<Value>,
    action: String,
    body: Value,
) -> Result<Value> {
    let url = Url::parse(&origin).map_err(|_| "无效的电脑地址")?;
    if url.scheme() != "https"
        || url.origin().ascii_serialization() != origin
        || !matches!(action.as_str(), "claim" | "invite")
    {
        return Err("无效的邀请地址".into());
    }
    let mut cred = Credential {
        local: policy == Policy::Automatic && on_this_machine(&origin).await,
        origin,
        ticket: String::new(),
        pin: String::new(),
        port: 0,
        addresses: vec![],
        manual: None,
    };
    if let Some(lan) = lan {
        let ips = lan["addresses"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .collect::<Vec<_>>()
            .join(",");
        cred.update(
            &json!({"lanKey":lan["key"],"lanPort":lan["port"].to_string(),"lanAddresses":ips}),
        );
    }
    let route = choose(&cred, policy).await?;
    let res = route
        .client
        .post(format!("{}/workspace/{action}", route.base))
        .header(ORIGIN, &cred.origin)
        .timeout(Duration::from_secs(10))
        .json(&body)
        .send()
        .await
        .map_err(network)?;
    let status = res.status();
    let v: Value =
        serde_json::from_slice(&read(res, 1 << 20).await?).map_err(|_| "请检查 Orbit Core 版本")?;
    if !status.is_success() {
        return Err(v["error"].as_str().unwrap_or("无法连接工作空间").into());
    }
    if action == "claim" && body.get("proof").is_some() {
        cred.ticket = field(&v, "ticket")?.into();
        let id = Uuid::new_v4().to_string();
        let renewal = v["renewedFrom"]
            .as_str()
            .filter(|s| s.len() == 64 && Some(*s) == body["previousBinding"].as_str());
        let local = cred.local;
        if let Some(binding) = renewal {
            let mut renewals = state.renewals.lock().unwrap();
            renewals.retain(|_, (t, _, _)| t.elapsed().as_secs() < 300);
            renewals.insert(id.clone(), (Instant::now(), binding.into(), cred));
        } else {
            cred.save(&id)?;
        }
        return Ok(
            json!({"id":id,"local":local,"renewedFrom":renewal,"envelope":v["envelope"],"computerName":v["computerName"],"hostOrder":v["hostOrder"]}),
        );
    }
    Ok(json!({"nonce":v["nonce"],"host":v["host"],"renewal":v["renewal"],"reply":v["reply"]}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writer_status_is_read_only() {
        assert!(allowed("sessions/one/writer", false));
        assert!(!allowed("sessions/one/writer", true));
    }

    #[test]
    fn chat_controls_require_post_for_one_session() {
        for action in ["goal", "side"] {
            assert!(allowed(&format!("sessions/agy-one/{action}"), true));
            assert!(!allowed(&format!("sessions/one/{action}"), false));
            assert!(!allowed(&format!("sessions/one/{action}/ask"), true));
        }
    }

    #[test]
    fn quick_prompt_transfer_only_accepts_authenticated_post_path() {
        assert!(allowed("workspace/quick-prompts", true));
        assert!(!allowed("workspace/quick-prompts", false));
        assert!(!allowed("workspace/quick-prompts/reply", true));
    }

    #[test]
    fn git_changes_only_accepts_post_for_one_project() {
        assert!(allowed("projects/agy-one/git-changes", true));
        assert!(!allowed("projects/one/git-changes", false));
        assert!(!allowed("projects/../git-changes", true));
        assert!(!allowed("projects/one/git-changes/path", true));
    }

    #[test]
    fn automatic_ssh_uses_the_selected_port_and_fixed_routes_never_switch() {
        let bridge = Bridge::default();
        let id = "manual";
        let listener = std::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        let cred = Credential {
            origin: "https://host.example".into(),
            ticket: String::new(),
            local: false,
            pin: String::new(),
            port: 0,
            addresses: vec![],
            manual: Some(Ipv4Addr::LOCALHOST),
        };
        bridge.credentials.lock().unwrap().insert(id.into(), cred);
        tauri::async_runtime::block_on(async {
            let lan = bridge.ssh_route(id, Policy::Automatic, port).await.unwrap();
            assert_eq!(lan.host, "127.0.0.1");
            let remote = bridge
                .ssh_route(id, Policy::TailscaleOnly, port)
                .await
                .unwrap();
            assert_eq!(remote.host, "host.example");
            drop(listener);
            let fallback = bridge.ssh_route(id, Policy::Automatic, port).await.unwrap();
            assert_eq!(fallback.host, remote.host);
            assert_eq!(fallback.alias, lan.alias);
            let fixed = bridge.ssh_route(id, Policy::LanOnly, port).await.unwrap();
            assert_eq!(fixed.host, lan.host);
        });
    }

    #[test]
    fn route_cache_respects_policy_credentials_and_late_failures() {
        // Local automatic mode and an empty LAN pin require no network or keychain.
        let bridge = Bridge::default();
        let id = "host";
        let cred = Credential {
            origin: "https://host.example".into(),
            ticket: String::new(),
            local: true,
            pin: String::new(),
            port: 0,
            addresses: vec![],
            manual: None,
        };
        bridge
            .credentials
            .lock()
            .unwrap()
            .insert(id.into(), cred.clone());
        tauri::async_runtime::block_on(async {
            let old = bridge.route(id, &cred, Policy::Automatic).await.unwrap();
            assert_eq!(old.base, LOCAL);
            assert!(bridge.route(id, &cred, Policy::LanOnly).await.is_err());
            let remote = bridge
                .route(id, &cred, Policy::TailscaleOnly)
                .await
                .unwrap();
            assert_eq!(remote.base, cred.origin);
            let cached = bridge.route(id, &cred, Policy::Automatic).await.unwrap();
            assert!(Arc::ptr_eq(&old, &cached));
            bridge.failed_route(id, Policy::Automatic, &old);
            let fresh = bridge.route(id, &cred, Policy::Automatic).await.unwrap();
            assert!(!Arc::ptr_eq(&old, &fresh));
            bridge.failed_route(id, Policy::Automatic, &old);
            let still_fresh = bridge.route(id, &cred, Policy::Automatic).await.unwrap();
            assert!(Arc::ptr_eq(&fresh, &still_fresh));
            bridge.credentials.lock().unwrap().remove(id);
            assert!(bridge.route(id, &cred, Policy::Automatic).await.is_err());
        });
    }
}
