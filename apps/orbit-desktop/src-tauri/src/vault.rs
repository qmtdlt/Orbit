//! Persist one authenticated snapshot per entry. Keep only the wrapping key in the OS keychain.
use base64::{engine::general_purpose::STANDARD, Engine};
use ring::{
    aead::{Aad, LessSafeKey, Nonce, UnboundKey, AES_256_GCM},
    rand::{SecureRandom, SystemRandom},
};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::{ErrorKind, Write},
    sync::Mutex,
};
use tauri::Manager;

static KEY: Mutex<Option<LessSafeKey>> = Mutex::new(None);
const ERROR: &str = "无法访问本机加密存储，请检查系统凭据和磁盘空间";

fn key() -> Result<LessSafeKey, &'static str> {
    let entry = keyring::Entry::new("com.qmtdlt.orbit.desktop", "cache-v1").map_err(|_| ERROR)?;
    let bytes = match entry.get_password() {
        Ok(s) => STANDARD.decode(s).map_err(|_| ERROR)?,
        Err(keyring::Error::NoEntry) => {
            let mut bytes = vec![0; 32];
            SystemRandom::new().fill(&mut bytes).map_err(|_| ERROR)?;
            entry
                .set_password(&STANDARD.encode(&bytes))
                .map_err(|_| ERROR)?;
            bytes
        }
        Err(_) => return Err(ERROR),
    };
    Ok(LessSafeKey::new(
        UnboundKey::new(&AES_256_GCM, &bytes).map_err(|_| ERROR)?,
    ))
}

#[tauri::command]
pub async fn vault(
    app: tauri::AppHandle,
    scope: String,
    name: String,
    action: String,
    data: Option<String>,
) -> Result<Option<String>, String> {
    tauri::async_runtime::spawn_blocking(move || -> Result<Option<String>, &'static str> {
        let mut lock = KEY.lock().unwrap();
        let dir = app
            .path()
            .app_local_data_dir()
            .map_err(|_| ERROR)?
            .join("vault-v1")
            .join(format!("{:x}", Sha256::digest(scope.as_bytes())));
        // Evict only expendable transcripts and images, never drafts or identity records.
        let (dir, limit) = if name.starts_with("history/") {
            (dir.join("history"), 16)
        } else if name.starts_with("image/") {
            (dir.join("images"), 32)
        } else {
            (dir, 0)
        };
        let path = dir.join(format!("{:x}", Sha256::digest(name.as_bytes())));
        let aad = format!("{}:{scope}{name}", scope.len());
        let aad = Aad::from(aad.as_bytes());
        if action == "clear" || action == "delete" {
            let result = if action == "clear" {
                fs::remove_dir_all(dir)
            } else {
                fs::remove_file(path)
            };
            return match result {
                Err(e) if e.kind() != ErrorKind::NotFound => Err(ERROR),
                _ => Ok(None),
            };
        }
        if lock.is_none() {
            *lock = Some(key()?);
        }
        let k = lock.as_ref().unwrap();
        if action == "read" {
            let mut bytes = match fs::read(path) {
                Ok(bytes) => bytes,
                Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
                Err(_) => return Err(ERROR),
            };
            if bytes.len() < 28 {
                return Err(ERROR);
            }
            let (nonce, cipher) = bytes.split_at_mut(12);
            let plain = k
                .open_in_place(
                    Nonce::try_assume_unique_for_key(nonce).map_err(|_| ERROR)?,
                    aad,
                    cipher,
                )
                .map_err(|_| ERROR)?;
            return Ok(Some(String::from_utf8(plain.to_vec()).map_err(|_| ERROR)?));
        }
        if action != "write" {
            return Err(ERROR);
        }
        let mut bytes = data.ok_or(ERROR)?.into_bytes();
        let mut nonce = [0; 12];
        SystemRandom::new().fill(&mut nonce).map_err(|_| ERROR)?;
        k.seal_in_place_append_tag(Nonce::assume_unique_for_key(nonce), aad, &mut bytes)
            .map_err(|_| ERROR)?;
        fs::create_dir_all(&dir).map_err(|_| ERROR)?;
        let mut tmp = tempfile::NamedTempFile::new_in(&dir).map_err(|_| ERROR)?;
        tmp.write_all(&nonce)
            .and_then(|_| tmp.write_all(&bytes))
            .and_then(|_| tmp.as_file().sync_all())
            .map_err(|_| ERROR)?;
        tmp.persist(path).map_err(|_| ERROR)?;
        if limit != 0 {
            if let Ok(entries) = fs::read_dir(dir) {
                let mut files = entries
                    .flatten()
                    .filter_map(|e| Some((e.metadata().ok()?.modified().ok()?, e.path())))
                    .collect::<Vec<_>>();
                files.sort_unstable_by(|a, b| b.0.cmp(&a.0));
                for (_, p) in files.into_iter().skip(limit) {
                    let _ = fs::remove_file(p);
                }
            }
        }
        Ok(None)
    })
    .await
    .map_err(|_| ERROR)?
    .map_err(String::from)
}
