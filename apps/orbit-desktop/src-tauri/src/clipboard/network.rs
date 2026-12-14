//! IPv4 discovery is a hint only. Peers authenticate again on every reconnect.
use super::*;
use mdns_sd::{ServiceDaemon, ServiceEvent, ServiceInfo};
use sha2::{Digest, Sha256};
use std::{
    collections::HashSet,
    net::{IpAddr, Ipv4Addr, TcpListener},
    sync::atomic::AtomicUsize,
    time::Instant,
};

const SERVICE: &str = "_orbit-clip._tcp.local.";
const PORT: u16 = 47824;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Policy {
    Automatic,
    LanOnly,
    TailscaleOnly,
}

#[derive(Deserialize)]
pub(super) struct Target {
    policy: Policy,
    #[serde(default)]
    addresses: Vec<Ipv4Addr>,
}
impl Target {
    pub fn permits(&self, lan: bool) -> bool {
        match self.policy {
            Policy::Automatic => true,
            Policy::LanOnly => lan,
            Policy::TailscaleOnly => !lan,
        }
    }
}

fn lan_ips() -> Vec<(Ipv4Addr, Ipv4Addr)> {
    if_addrs::get_if_addrs()
        .unwrap_or_default()
        .into_iter()
        .filter_map(|iface| {
            if let if_addrs::IfAddr::V4(a) = iface.addr {
                if a.ip.is_private() && a.netmask != Ipv4Addr::UNSPECIFIED {
                    return Some((a.ip, a.netmask));
                }
            }
            None
        })
        .collect()
}
fn route(ip: IpAddr) -> Option<bool> {
    let IpAddr::V4(ip) = ip else { return None };
    let bytes = ip.octets();
    if bytes[0] == 100 && (64..=127).contains(&bytes[1]) {
        return Some(false);
    }
    if ip.is_private()
        && lan_ips().iter().any(|&(local, mask)| {
            let mask = u32::from(mask);
            (u32::from(ip) ^ u32::from(local)) & mask == 0
                && ip != local
                && (u32::from(ip) | mask) != u32::MAX
        })
    {
        return Some(true);
    }
    None
}

fn instance(key: &str) -> String {
    format!(
        "OC-{}",
        &format!("{:x}", Sha256::digest(key.as_bytes()))[..16]
    )
}

impl Node {
    fn session(self: &Arc<Self>, mut stream: TcpStream, expected: Option<&str>, lan: bool) {
        let Some((key, mut tx, mut rx)) = wire::handshake(&mut stream, self, expected, lan) else {
            return;
        };
        let Ok(socket) = stream.try_clone() else {
            return;
        };
        let Ok(mut writer) = stream.try_clone() else {
            return;
        };
        let (send, queue) = mpsc::sync_channel(16);
        let peer = Arc::new(Peer {
            socket,
            send,
            lan,
            preferred: (self.identity.key < key) == expected.is_some(),
            pending: Mutex::new(HashMap::new()),
        });
        {
            let mut state = self.state.lock().unwrap();
            if !self.running() {
                return;
            }
            if let Some(previous) = state.links.get(&key) {
                if (previous.lan, previous.preferred) >= (peer.lan, peer.preferred) {
                    return;
                }
                previous.close();
            }
            state.links.insert(key.clone(), peer.clone());
            if let Some(item) = &state.latest {
                if item.key == self.identity.key {
                    peer.enqueue(item.offer.message());
                }
            }
        }
        self.changed();
        // The sender owns the only write cipher. Do not hold a Peer reference
        // here: dropping the last sender must wake a blocked writer.
        thread::spawn(move || {
            loop {
                let msg = match queue.recv_timeout(Duration::from_secs(15)) {
                    Ok(m) => m,
                    Err(mpsc::RecvTimeoutError::Timeout) => json!({"op":"ping"}),
                    Err(_) => break,
                };
                if tx.write(&mut writer, msg).is_none() {
                    break;
                }
            }
            let _ = writer.shutdown(Shutdown::Both);
        });
        while self.running() {
            let Some(msg) = rx.read(&mut stream) else {
                break;
            };
            if self.dispatch(&key, &peer, msg).is_none() {
                break;
            }
        }
        peer.close();
        let mut state = self.state.lock().unwrap();
        if state.active(&key, &peer) {
            state.links.remove(&key);
            drop(state);
            self.changed();
        }
    }

    pub(super) fn listen(self: &Arc<Self>) -> Result<thread::JoinHandle<()>, String> {
        let socket = TcpListener::bind((Ipv4Addr::UNSPECIFIED, PORT))
            .map_err(|_| "无法监听共享剪贴板端口 47824，请检查端口占用")?;
        socket
            .set_nonblocking(true)
            .map_err(|_| "无法启动剪贴板服务")?;
        let node = self.clone();
        // Bound the number of incoming connections before authentication.
        let count = Arc::new(AtomicUsize::new(0));
        Ok(thread::spawn(move || {
            while node.running() {
                match socket.accept() {
                    Ok((stream, addr)) => {
                        if count.load(Ordering::Relaxed) >= node.targets.len() + 8 {
                            continue;
                        }
                        let Some(lan) = route(addr.ip()) else {
                            continue;
                        };
                        if !node.targets.values().any(|p| p.permits(lan)) {
                            continue;
                        }
                        let (node, count) = (node.clone(), count.clone());
                        count.fetch_add(1, Ordering::Relaxed);
                        thread::spawn(move || {
                            node.session(stream, None, lan);
                            count.fetch_sub(1, Ordering::Relaxed);
                        });
                    }
                    Err(_) => thread::sleep(Duration::from_millis(80)),
                }
            }
        }))
    }

    fn dial(self: &Arc<Self>, key: &str, addresses: Vec<Ipv4Addr>, lan: bool) {
        if addresses.is_empty() || !self.targets[key].permits(lan) {
            return;
        }
        let target = (key.to_owned(), lan);
        {
            let mut state = self.state.lock().unwrap();
            if state.links.get(key).is_some_and(|p| p.lan || !lan)
                || !state.dialing.insert(target.clone())
            {
                return;
            }
        }
        let node = self.clone();
        thread::spawn(move || {
            for ip in addresses {
                if !node.running() || route(IpAddr::V4(ip)) != Some(lan) {
                    continue;
                }
                if let Ok(socket) =
                    TcpStream::connect_timeout(&(ip, PORT).into(), Duration::from_millis(1600))
                {
                    node.session(socket, Some(&target.0), lan);
                    break;
                }
            }
            node.state.lock().unwrap().dialing.remove(&target);
        });
    }

    pub(super) fn discover(self: Arc<Self>) {
        let try_lan = self.targets.values().any(|p| p.permits(true));
        let daemon = try_lan.then(ServiceDaemon::new).and_then(Result::ok);
        let events = daemon.as_ref().and_then(|mdns| {
            let name = instance(&self.identity.key);
            let service = ServiceInfo::new(
                SERVICE,
                &name,
                &format!("{name}.local."),
                "",
                PORT,
                &[("v", "1")][..],
            )
            .ok()?;
            mdns.register(service.enable_addr_auto()).ok()?;
            mdns.browse(SERVICE).ok()
        });
        if try_lan && events.is_none() {
            self.state.lock().unwrap().notice = Some("局域网发现不可用，请手动填写对端 IP".into());
            self.changed();
        }
        let mut found: HashMap<String, Vec<Ipv4Addr>> = HashMap::new();
        let mut next = Instant::now();
        while self.running() {
            if let Some(rx) = &events {
                for event in rx.try_iter().take(32) {
                    if let ServiceEvent::ServiceResolved(info) = event {
                        let name = info.get_fullname().to_ascii_lowercase();
                        if info.get_port() != PORT {
                            continue;
                        }
                        if let Some(key) = self
                            .targets
                            .keys()
                            .find(|key| name.starts_with(&instance(key).to_ascii_lowercase()))
                        {
                            let ips = info
                                .get_addresses_v4()
                                .into_iter()
                                .copied()
                                .filter(Ipv4Addr::is_private)
                                .take(4)
                                .collect::<Vec<_>>();
                            if found.get(key) != Some(&ips) {
                                found.insert(key.clone(), ips);
                                next = Instant::now();
                            }
                        }
                    } else if let ServiceEvent::ServiceRemoved(_, name) = event {
                        found.retain(|key, _| {
                            !name
                                .to_ascii_lowercase()
                                .starts_with(&instance(key).to_ascii_lowercase())
                        });
                    }
                }
            }
            if Instant::now() >= next {
                for (key, target) in &self.targets {
                    let mut ips = target.addresses.clone();
                    if let Some(more) = found.get(key) {
                        ips.extend(more);
                    }
                    let mut seen = HashSet::new();
                    ips.retain(|ip| seen.insert(*ip));
                    let (lan, tail) = ips.into_iter().partition(Ipv4Addr::is_private);
                    self.dial(key, lan, true);
                    self.dial(key, tail, false);
                }
                next = Instant::now() + Duration::from_secs(5);
            }
            thread::sleep(Duration::from_millis(250));
        }
        if let Some(d) = daemon {
            let _ = d.shutdown();
        }
    }
}
