//! Persist one authenticated snapshot per entry. Keep only the wrapping key in the OS keychain.
use base64::{engine::general_purpose::STANDARD, Engine};
use ring::{
    aead::{Aad, LessSafeKey, Nonce, UnboundKey, AES_256_GCM},
    rand::{SecureRandom, SystemRandom},
};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::{ErrorKind, Write},
    path::Path,
    sync::{Arc, Mutex},
};
use tauri::Manager;

static KEY: Mutex<Option<Arc<LessSafeKey>>> = Mutex::new(None);
// Keep purge and manifest commits mutually exclusive without holding the
// keychain lock across file I/O for unrelated computers.
static SCOPES: [Mutex<()>; 64] = [const { Mutex::new(()) }; 64];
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

fn read_entry(k: &LessSafeKey, path: &Path, aad: &str) -> Result<Option<String>, &'static str> {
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
            Aad::from(aad.as_bytes()),
            cipher,
        )
        .map_err(|_| ERROR)?;
    Ok(Some(String::from_utf8(plain.to_vec()).map_err(|_| ERROR)?))
}

fn write_entry(k: &LessSafeKey, path: &Path, aad: &str, data: String) -> Result<(), &'static str> {
    let mut bytes = data.into_bytes();
    let mut nonce = [0; 12];
    SystemRandom::new().fill(&mut nonce).map_err(|_| ERROR)?;
    k.seal_in_place_append_tag(
        Nonce::assume_unique_for_key(nonce),
        Aad::from(aad.as_bytes()),
        &mut bytes,
    )
    .map_err(|_| ERROR)?;
    let dir = path.parent().ok_or(ERROR)?;
    fs::create_dir_all(dir).map_err(|_| ERROR)?;
    let mut tmp = tempfile::NamedTempFile::new_in(dir).map_err(|_| ERROR)?;
    tmp.write_all(&nonce)
        .and_then(|_| tmp.write_all(&bytes))
        .and_then(|_| tmp.as_file().sync_all())
        .map_err(|_| ERROR)?;
    tmp.persist(path).map_err(|_| ERROR)?;
    Ok(())
}

// The outer draft and all pending sends share a single atomic manifest.
// Older snapshots keep their inline data until the first successful edit.
fn visit_files(
    value: &mut Value,
    mut visit: impl FnMut(&mut Value) -> Result<(), &'static str>,
) -> Result<(), &'static str> {
    if let Some(files) = value.get_mut("files").and_then(Value::as_array_mut) {
        for file in files {
            visit(file)?;
        }
    }
    if let Some(items) = value.get_mut("outgoing").and_then(Value::as_array_mut) {
        for item in items {
            for file in item
                .get_mut("files")
                .and_then(Value::as_array_mut)
                .ok_or(ERROR)?
            {
                visit(file)?;
            }
        }
    }
    Ok(())
}

fn blob_id(value: &Value) -> Result<&str, &'static str> {
    value
        .as_str()
        .filter(|s| s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit()))
        .ok_or(ERROR)
}

fn read_draft(k: &LessSafeKey, path: &Path, aad: &str, data: &str) -> Result<String, &'static str> {
    let mut snapshot: Value = serde_json::from_str(data).map_err(|_| ERROR)?;
    visit_files(&mut snapshot, |file| {
        if file.get("blob").is_some() {
            let id = blob_id(&file["blob"])?;
            let bytes = read_entry(
                k,
                &path.with_extension("files").join(id),
                &format!("blob:{aad}:{id}"),
            )?
            .ok_or(ERROR)?;
            file["data"] = Value::String(bytes);
        } else if !file["data"].is_string() {
            return Err(ERROR);
        }
        Ok(())
    })?;
    serde_json::to_string(&snapshot).map_err(|_| ERROR)
}

fn write_draft(
    k: &LessSafeKey,
    path: &Path,
    aad: &str,
    data: &str,
) -> Result<Option<String>, &'static str> {
    let mut snapshot: Value = serde_json::from_str(data).map_err(|_| ERROR)?;
    let dir = path.with_extension("files");
    let mut ids = Vec::new();
    let mut missing = false;
    let mut changed = false;
    visit_files(&mut snapshot, |file| {
        let id = if let Some(raw) = file.as_object_mut().ok_or(ERROR)?.remove("data") {
            let Value::String(bytes) = raw else {
                return Err(ERROR);
            };
            // Scope the digest so identical files in unrelated drafts don't
            // leave identical names. Authentication also binds it to this draft.
            let hash = Sha256::new()
                .chain_update(aad.as_bytes())
                .chain_update([0])
                .chain_update(bytes.as_bytes())
                .finalize();
            let id = format!("{hash:x}");
            if !ids.contains(&id) {
                write_entry(k, &dir.join(&id), &format!("blob:{aad}:{id}"), bytes)?;
            }
            file["blob"] = Value::String(id.clone());
            changed = true;
            id
        } else {
            let id = blob_id(&file["blob"])?;
            if !dir.join(id).is_file() {
                missing = true;
            }
            id.to_owned()
        };
        ids.push(id);
        Ok(())
    })?;
    if missing {
        return Ok(Some("missing-blob".into()));
    }
    // Never unlink the previous snapshot's files on a failed write. A crash
    // before the rename can only leave extra blobs for the next commit to prune.
    write_entry(
        k,
        path,
        aad,
        serde_json::to_string(&snapshot).map_err(|_| ERROR)?,
    )?;
    if let Ok(entries) = fs::read_dir(&dir) {
        for entry in entries.flatten() {
            let name = entry.file_name();
            if !ids.iter().any(|id| name.to_str() == Some(id.as_str())) {
                let _ = fs::remove_file(entry.path());
            }
        }
    }
    if changed {
        return Ok(Some(serde_json::to_string(&ids).map_err(|_| ERROR)?));
    }
    Ok(None)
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
        let scope_hash = Sha256::digest(scope.as_bytes());
        let _guard = SCOPES[usize::from(scope_hash[0]) % SCOPES.len()]
            .lock()
            .map_err(|_| ERROR)?;
        let dir = app
            .path()
            .app_local_data_dir()
            .map_err(|_| ERROR)?
            .join("vault-v1")
            .join(format!("{scope_hash:x}"));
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
        let draft = name.starts_with("draft/");
        if action == "clear" || action == "delete" {
            let result = if action == "clear" {
                fs::remove_dir_all(dir)
            } else {
                fs::remove_file(&path)
            };
            if result.is_err_and(|e| e.kind() != ErrorKind::NotFound) {
                return Err(ERROR);
            }
            if action == "delete"
                && draft
                && fs::remove_dir_all(path.with_extension("files"))
                    .is_err_and(|e| e.kind() != ErrorKind::NotFound)
            {
                return Err(ERROR);
            }
            return Ok(None);
        }
        let k = {
            let mut lock = KEY.lock().map_err(|_| ERROR)?;
            if lock.is_none() {
                *lock = Some(Arc::new(key()?));
            }
            lock.as_ref().ok_or(ERROR)?.clone()
        };
        if action == "read" {
            let data = read_entry(&k, &path, &aad)?;
            return if draft {
                data.map(|v| read_draft(&k, &path, &aad, &v)).transpose()
            } else {
                Ok(data)
            };
        }
        if action != "write" {
            return Err(ERROR);
        }
        let data = data.ok_or(ERROR)?;
        if draft {
            return write_draft(&k, &path, &aad, &data);
        }
        write_entry(&k, &path, &aad, data)?;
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

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const AAD: &str = "4:hostdraft/session";

    fn test_key() -> LessSafeKey {
        LessSafeKey::new(UnboundKey::new(&AES_256_GCM, &[7; 32]).unwrap())
    }

    #[test]
    fn legacy_draft_is_readable_and_edit_reuses_encrypted_pending_attachments() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("manifest");
        let k = test_key();
        let before = json!({
            "text":"draft",
            "files":[{"name":"a","data":"YQ=="}],
            "outgoing":[{"requestId":"x","files":[{"name":"b","data":"Yg=="},{"name":"again","data":"YQ=="}]}]
        });
        let legacy = read_draft(&k, &path, AAD, &before.to_string()).unwrap();
        assert_eq!(serde_json::from_str::<Value>(&legacy).unwrap(), before);
        let result = write_draft(&k, &path, AAD, &legacy).unwrap().unwrap();
        let ids: Vec<String> = serde_json::from_str(&result).unwrap();
        assert_eq!(ids.len(), 3);
        assert_eq!(ids[0], ids[2]);
        let dir = path.with_extension("files");
        let a = dir.join(&ids[0]);
        let b = dir.join(&ids[1]);
        let cipher = fs::read(&a).unwrap();
        let data = read_entry(&k, &path, AAD).unwrap().unwrap();
        let mut snapshot: Value = serde_json::from_str(&data).unwrap();
        assert!(snapshot["files"][0].get("data").is_none());
        assert_eq!(snapshot["files"][0]["blob"], ids[0]);
        assert_eq!(snapshot["outgoing"][0]["files"][0]["blob"], ids[1]);
        snapshot["text"] = json!("new draft");
        snapshot["files"] = json!([]);
        assert!(write_draft(&k, &path, AAD, &snapshot.to_string())
            .unwrap()
            .is_none());
        // A fresh AES-GCM nonce would have changed the ciphertext on a rewrite.
        assert_eq!(fs::read(&a).unwrap(), cipher);
        let data = read_entry(&k, &path, AAD).unwrap().unwrap();
        let restored: Value =
            serde_json::from_str(&read_draft(&k, &path, AAD, &data).unwrap()).unwrap();
        assert_eq!(restored["text"], "new draft");
        assert_eq!(restored["outgoing"][0]["files"][0]["data"], "Yg==");
        assert_eq!(restored["outgoing"][0]["files"][1]["data"], "YQ==");
        assert!(read_draft(&k, &path, "another-draft", &data).is_err());
        snapshot["outgoing"] = json!([]);
        write_draft(&k, &path, AAD, &snapshot.to_string()).unwrap();
        assert!(!a.exists() && !b.exists());
    }

    #[test]
    fn failed_or_missing_attachment_does_not_replace_previous_snapshot() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("manifest");
        let k = test_key();
        let before = json!({"text":"old", "files":[{"data":"YQ=="}]}).to_string();
        write_draft(&k, &path, AAD, &before).unwrap();
        let manifest = fs::read(&path).unwrap();
        let missing = json!({"files":[{"data":"Yg=="},{"blob":"0".repeat(64)}]});
        assert_eq!(
            write_draft(&k, &path, AAD, &missing.to_string())
                .unwrap()
                .as_deref(),
            Some("missing-blob")
        );
        let invalid = json!({"files":[{"blob":"../bad"}]});
        assert!(write_draft(&k, &path, AAD, &invalid.to_string()).is_err());
        assert_eq!(fs::read(&path).unwrap(), manifest);
        let data = read_entry(&k, &path, AAD).unwrap().unwrap();
        let original = read_draft(&k, &path, AAD, &data).unwrap();
        assert_eq!(
            serde_json::from_str::<Value>(&original).unwrap()["files"][0]["data"],
            "YQ=="
        );
        let id = serde_json::from_str::<Value>(&data).unwrap()["files"][0]["blob"]
            .as_str()
            .unwrap()
            .to_owned();
        fs::remove_file(path.with_extension("files").join(id)).unwrap();
        assert!(read_draft(&k, &path, AAD, &data).is_err());
        assert_eq!(
            write_draft(&k, &path, AAD, &data).unwrap().as_deref(),
            Some("missing-blob")
        );
        write_draft(&k, &path, AAD, &before).unwrap();
        assert_eq!(read_draft(&k, &path, AAD, &data).unwrap(), original);
    }
}
