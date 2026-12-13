//! Legacy invitation transport. Only sealed replies are exchanged on the LAN.
//! The receiver must verify the envelope and confirm the owner's fingerprint.
use base64::{engine::general_purpose::STANDARD, Engine};
use mdns_sd::{ServiceDaemon, ServiceEvent, ServiceInfo};
use std::{
    io::{Read, Write},
    net::{IpAddr, SocketAddr, TcpListener, TcpStream},
    sync::atomic::{AtomicUsize, Ordering},
    time::{Duration, Instant},
};
use tauri::ipc::Channel;

const SERVICE: &str = "_orbit-join._tcp.local.";
const LIMIT: usize = 180 * 1024;
static EPOCH: AtomicUsize = AtomicUsize::new(0);
fn instance(transport: &str) -> Result<String, String> {
    let bytes = STANDARD.decode(transport).map_err(|_| "无效的加入申请")?;
    if bytes.len() != 32 {
        return Err("无效的传输密钥".into());
    }
    Ok(format!(
        "Orbit-{}",
        bytes[..10]
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>()
    ))
}
#[tauri::command]
pub fn stop_transfer() {
    EPOCH.fetch_add(1, Ordering::Relaxed);
}

#[tauri::command]
pub fn listen_reply(transport: String, output: Channel<String>) -> Result<(), String> {
    let name = instance(&transport)?;
    let err = "局域网回传不可用，请粘贴确认链接";
    let listener = TcpListener::bind("0.0.0.0:0").map_err(|_| err)?;
    listener.set_nonblocking(true).map_err(|_| err)?;
    let port = listener.local_addr().map_err(|_| err)?.port();
    let service = ServiceInfo::new(
        SERVICE,
        &name,
        &format!("{name}.local."),
        "",
        port,
        &[("v", "1")][..],
    )
    .map_err(|_| err)?
    .enable_addr_auto();
    let fullname = service.get_fullname().to_string();
    let daemon = ServiceDaemon::new().map_err(|_| err)?;
    daemon.register(service).map_err(|_| err)?;
    let generation = EPOCH.fetch_add(1, Ordering::Relaxed) + 1;
    std::thread::spawn(move || {
        let until = Instant::now() + Duration::from_secs(120);
        while generation == EPOCH.load(Ordering::Relaxed) && Instant::now() < until {
            match listener.accept() {
                Ok((mut peer, addr)) if matches!(addr.ip(),IpAddr::V4(ip) if ip.is_private()) => {
                    let mut buf = Vec::new();
                    let end = Instant::now() + Duration::from_secs(8);
                    if peer.set_read_timeout(Some(Duration::from_secs(2))).is_err() {
                        continue;
                    }
                    let mut chunk = [0; 8192];
                    while buf.len() <= LIMIT
                        && Instant::now() < end
                        && generation == EPOCH.load(Ordering::Relaxed)
                    {
                        match peer.read(&mut chunk) {
                            Ok(0) => {
                                if buf.len() > 60 {
                                    let _ = output.send(STANDARD.encode(&buf));
                                }
                                break;
                            }
                            Ok(n) => buf.extend_from_slice(&chunk[..n]),
                            Err(_) => break,
                        }
                    }
                }
                _ => std::thread::sleep(Duration::from_millis(120)),
            }
        }
        let _ = daemon.unregister(&fullname);
        let _ = daemon.shutdown();
    });
    Ok(())
}

#[tauri::command]
pub async fn deliver_reply(transport: String, packet: String) -> Result<bool, String> {
    let expected = format!("{}.{SERVICE}", instance(&transport)?);
    let data = STANDARD.decode(packet).map_err(|_| "无效的回复")?;
    if !(61..=LIMIT).contains(&data.len()) {
        return Err("无效的回复".into());
    }
    tauri::async_runtime::spawn_blocking(move || {
        let Ok(daemon) = ServiceDaemon::new() else {
            return false;
        };
        let mut sent = false;
        if let Ok(events) = daemon.browse(SERVICE) {
            let end = Instant::now() + Duration::from_secs(4);
            'search: while let Some(left) = end.checked_duration_since(Instant::now()) {
                let Ok(event) = events.recv_timeout(left) else {
                    break;
                };
                let ServiceEvent::ServiceResolved(info) = event else {
                    continue;
                };
                if !info.get_fullname().eq_ignore_ascii_case(&expected) {
                    continue;
                }
                for ip in info
                    .get_addresses_v4()
                    .into_iter()
                    .filter(|ip| ip.is_private())
                    .take(4)
                {
                    let addr = SocketAddr::new(IpAddr::V4(*ip), info.get_port());
                    if let Ok(mut peer) =
                        TcpStream::connect_timeout(&addr, Duration::from_millis(750))
                    {
                        if peer.set_write_timeout(Some(Duration::from_secs(2))).is_ok()
                            && peer.write_all(&data).is_ok()
                        {
                            sent = true;
                            break 'search;
                        }
                    }
                }
            }
        }
        let _ = daemon.shutdown();
        sent
    })
    .await
    .map_err(|_| "回传失败".into())
}
