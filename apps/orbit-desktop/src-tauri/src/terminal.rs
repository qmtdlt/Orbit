use crate::core_api::{Bridge, Policy};
use portable_pty::{native_pty_system, ChildKiller, CommandBuilder, MasterPty, PtySize};
use std::{
    collections::HashMap,
    io::{Read, Write},
    path::PathBuf,
    sync::{mpsc, Arc, Mutex},
    thread,
};
use tauri::{
    ipc::{Channel, Response},
    State,
};
use uuid::Uuid;

struct Session {
    master: Box<dyn MasterPty + Send>,
    input: mpsc::SyncSender<String>,
    killer: Box<dyn ChildKiller + Send + Sync>,
}
impl Drop for Session {
    fn drop(&mut self) {
        let _ = self.killer.kill();
    }
}
#[derive(Default)]
pub struct Sessions {
    entries: Arc<Mutex<HashMap<String, Session>>>,
}
impl Sessions {
    pub fn shutdown(&self) {
        self.entries.lock().unwrap().clear()
    }
}
#[derive(serde::Deserialize)]
pub struct Remote {
    id: String,
    policy: Policy,
    user: String,
    port: u16,
}

fn size(cols: u16, rows: u16) -> PtySize {
    PtySize {
        cols: cols.clamp(2, 1000),
        rows: rows.clamp(2, 500),
        pixel_width: 0,
        pixel_height: 0,
    }
}

fn program(ssh: bool) -> CommandBuilder {
    #[cfg(windows)]
    {
        let root = std::env::var_os("SystemRoot").unwrap_or_else(|| "C:\\Windows".into());
        let bin = std::path::PathBuf::from(root).join("System32");
        CommandBuilder::new(bin.join(if ssh {
            "OpenSSH/ssh.exe"
        } else {
            "WindowsPowerShell/v1.0/powershell.exe"
        }))
    }
    #[cfg(not(windows))]
    {
        if ssh {
            return CommandBuilder::new("/usr/bin/ssh");
        }
        let mut cmd =
            CommandBuilder::new(std::env::var_os("SHELL").unwrap_or_else(|| "/bin/zsh".into()));
        cmd.arg("-l");
        cmd
    }
}

#[tauri::command]
pub async fn start(
    bridge: State<'_, Bridge>,
    sessions: State<'_, Sessions>,
    remote: Option<Remote>,
    cwd: Option<PathBuf>,
    cols: u16,
    rows: u16,
    output: Channel<Response>,
) -> Result<(String, String), String> {
    let mut cmd = program(remote.is_some());
    let mut route = "本机";
    if let Some(home) = std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" }) {
        cmd.cwd(home);
    }
    if let Some(target) = remote {
        if target.user.is_empty()
            || target.user.len() > 128
            || target.user.starts_with('-')
            || target
                .user
                .chars()
                .any(|c| c.is_control() || c.is_whitespace())
            || target.port == 0
        {
            return Err("请填写 SSH 用户名和端口".into());
        }
        let endpoint = bridge
            .ssh_route(&target.id, target.policy, target.port)
            .await?;
        route = endpoint.label;
        if endpoint.host.starts_with('-')
            || !endpoint
                .host
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b".-".contains(&b))
        {
            return Err("SSH 地址无效".into());
        }
        // Keep host key verification tied to the same Core across IP changes.
        // Let OpenSSH handle the first-use prompt and authentication in the PTY.
        cmd.args([
            "-F",
            "none",
            "-tt",
            "-o",
            "StrictHostKeyChecking=ask",
            "-o",
            "ForwardAgent=no",
            "-o",
            "ClearAllForwardings=yes",
            "-o",
        ]);
        cmd.arg(format!("HostKeyAlias={}", endpoint.alias));
        cmd.arg("-p");
        cmd.arg(target.port.to_string());
        cmd.arg("-l");
        cmd.arg(target.user);
        cmd.arg(endpoint.host);
    } else if let Some(dir) = cwd {
        if dir.is_absolute() && dir.is_dir() {
            cmd.cwd(dir);
        } else {
            route = "本机 · 项目目录不可用，已打开主目录";
        }
    }
    cmd.env("TERM", "xterm-256color");
    let pair = native_pty_system()
        .openpty(size(cols, rows))
        .map_err(|e| e.to_string())?;
    let mut read = pair.master.try_clone_reader().map_err(|e| e.to_string())?;
    let mut write = pair.master.take_writer().map_err(|e| e.to_string())?;
    let mut child = pair
        .slave
        .spawn_command(cmd)
        .map_err(|e| format!("无法启动系统终端，请检查 Shell 或 OpenSSH。{e}"))?;
    drop(pair.slave);
    let id = Uuid::new_v4().to_string();
    let (input, rx) = mpsc::sync_channel::<String>(256);
    let all = sessions.entries.clone();
    all.lock().unwrap().insert(
        id.clone(),
        Session {
            input,
            master: pair.master,
            killer: child.clone_killer(),
        },
    );
    thread::spawn(move || {
        for data in rx {
            if write
                .write_all(data.as_bytes())
                .and_then(|_| write.flush())
                .is_err()
            {
                break;
            }
        }
    });
    let key = id.clone();
    thread::spawn(move || {
        let mut buf = [0; 16384];
        while let Ok(n) = read.read(&mut buf) {
            if n == 0 || output.send(Response::new(buf[..n].to_vec())).is_err() {
                break;
            }
        }
        all.lock().unwrap().remove(&key);
        let _ = child.wait();
        let _ = output.send(Response::new(Vec::<u8>::new()));
    });
    Ok((id, route.into()))
}
#[tauri::command]
pub fn write(sessions: State<'_, Sessions>, id: String, data: String) -> Result<(), String> {
    sessions
        .entries
        .lock()
        .unwrap()
        .get(&id)
        .ok_or("终端已退出")?
        .input
        .try_send(data)
        .map_err(|_| "终端繁忙，输入未送达".into())
}
#[tauri::command]
pub fn resize(
    sessions: State<'_, Sessions>,
    id: String,
    cols: u16,
    rows: u16,
) -> Result<(), String> {
    if let Some(session) = sessions.entries.lock().unwrap().get(&id) {
        session
            .master
            .resize(size(cols, rows))
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}
#[tauri::command]
pub fn close(sessions: State<'_, Sessions>, id: String) {
    sessions.entries.lock().unwrap().remove(&id);
}
