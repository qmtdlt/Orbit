#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod clip_native;
mod clipboard;
mod core_api;
mod terminal;
mod transfer;
mod vault;
use tauri::Manager;
use tauri_plugin_opener::OpenerExt;

#[tauri::command]
fn open_admin(app: tauri::AppHandle) -> Result<(), String> {
    app.opener()
        .open_url(core_api::ADMIN, None::<&str>)
        .map_err(|e| e.to_string())
}

#[tauri::command]
fn open_approval_help(app: tauri::AppHandle, agent: String) -> Result<(), String> {
    let url = match agent.as_str() {
        "Codex" => "https://developers.openai.com/codex/agent-approvals-security",
        "Antigravity" => "https://antigravity.google/docs/ide/extensions/acp/#permissions",
        _ => return Err("未找到该助手的权限说明".into()),
    };
    app.opener()
        .open_url(url, None::<&str>)
        .map_err(|e| e.to_string())
}

#[tauri::command]
fn open_api_report(app: tauri::AppHandle, credits: bool) -> Result<(), String> {
    let url = if credits {
        "https://platform.openai.com/settings/organization/billing/credit-grants"
    } else {
        "https://platform.openai.com/usage"
    };
    app.opener()
        .open_url(url, None::<&str>)
        .map_err(|e| e.to_string())
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _, _| {
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.unminimize();
                let _ = w.show();
                let _ = w.set_focus();
            }
        }))
        .plugin(tauri_plugin_deep_link::init())
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_opener::init())
        .manage(core_api::Bridge::default())
        .manage(clipboard::Clipboard::default())
        .manage(terminal::Sessions::default())
        .on_page_load(|webview, payload| {
            if webview.label() == "main"
                && matches!(payload.event(), tauri::webview::PageLoadEvent::Started)
            {
                transfer::stop_transfer();
                webview.state::<clipboard::Clipboard>().stop();
                webview.state::<terminal::Sessions>().shutdown();
            }
        })
        .on_window_event(|window, event| {
            if matches!(event, tauri::WindowEvent::Destroyed) {
                window.state::<clipboard::Clipboard>().stop();
                window.state::<terminal::Sessions>().shutdown();
            }
        })
        .invoke_handler(tauri::generate_handler![
            clipboard::clip_configure,
            #[cfg(target_os = "macos")]
            clip_native::clip_copy_local,
            clipboard::clip_status,
            clipboard::clip_pull,
            clipboard::clip_publish_file,
            clipboard::clip_publish_current,
            clipboard::clip_cancel,
            clipboard::clip_clear,
            transfer::stop_transfer,
            transfer::listen_reply,
            transfer::deliver_reply,
            authenticate,
            transcribe_local,
            open_admin,
            open_approval_help,
            open_api_report,
            vault::vault,
            core_api::exchange,
            core_api::renew,
            core_api::binding,
            core_api::manual_lan,
            core_api::pair,
            core_api::poll_pair,
            core_api::forget,
            core_api::request,
            terminal::start,
            terminal::write,
            terminal::resize,
            terminal::close
        ])
        .run(tauri::generate_context!())
        .expect("Orbit 启动失败");
}

#[tauri::command]
async fn authenticate(window: tauri::WebviewWindow) -> Result<(), String> {
    let verified = tauri::async_runtime::spawn_blocking(move || verify_owner(window))
        .await
        .map_err(|_| "系统验证失败")?;
    if verified {
        Ok(())
    } else {
        Err("已取消或未能验证本机身份，请检查系统登录设置".into())
    }
}

#[cfg(target_os = "macos")]
fn verify_owner(_: tauri::WebviewWindow) -> bool {
    use objc2::runtime::Bool;
    use objc2_foundation::{NSError, NSString};
    use objc2_local_authentication::{LAContext, LAPolicy};
    let (tx, rx) = std::sync::mpsc::channel();
    let reply = block2::RcBlock::new(move |ok: Bool, _: *mut NSError| {
        let _ = tx.send(ok.as_bool());
    });
    // The callback owns its sender and only passes a bool across threads.
    unsafe {
        let context = LAContext::new();
        context.evaluatePolicy_localizedReason_reply(
            LAPolicy::DeviceOwnerAuthentication,
            &NSString::from_str("管理 Orbit 设备访问权限"),
            &reply,
        );
        rx.recv_timeout(std::time::Duration::from_secs(90))
            .unwrap_or(false)
    }
}
#[cfg(windows)]
fn verify_owner(window: tauri::WebviewWindow) -> bool {
    use windows::{
        core::{factory, HSTRING},
        Security::Credentials::UI::{UserConsentVerificationResult, UserConsentVerifier},
        Win32::{Foundation::HWND, System::WinRT::IUserConsentVerifierInterop},
    };
    let Ok(hwnd) = window.hwnd() else {
        return false;
    };
    let Ok(api) = factory::<UserConsentVerifier, IUserConsentVerifierInterop>() else {
        return false;
    };
    let op: windows::core::Result<windows_future::IAsyncOperation<UserConsentVerificationResult>> = unsafe {
        api.RequestVerificationForWindowAsync(
            HWND(hwnd.0),
            &HSTRING::from("管理 Orbit 设备访问权限"),
        )
    };
    op.and_then(|v| v.get())
        .is_ok_and(|v| v == UserConsentVerificationResult::Verified)
}
#[cfg(not(any(windows, target_os = "macos")))]
fn verify_owner(_: tauri::WebviewWindow) -> bool {
    false
}

#[tauri::command]
async fn transcribe_local(data: String) -> Result<String, String> {
    #[cfg(target_os = "macos")]
    {
        use base64::{engine::general_purpose::STANDARD, Engine};
        use std::{
            ffi::{CStr, CString},
            io::Write,
        };
        extern "C" {
            fn orbit_recognize(
                path: *const std::ffi::c_char,
                output: *mut std::ffi::c_char,
                capacity: usize,
            ) -> i32;
        }
        tauri::async_runtime::spawn_blocking(move || -> Result<String, String> {
            let audio = STANDARD.decode(data).map_err(|_| "录音格式错误")?;
            if audio.len() > 20 << 20 {
                return Err("录音过大".into());
            }
            let mut clip = tempfile::Builder::new()
                .suffix(".m4a")
                .tempfile()
                .map_err(|_| "无法创建临时录音")?;
            clip.write_all(&audio).map_err(|_| "无法写入临时录音")?;
            let path = CString::new(clip.path().to_str().ok_or("录音路径无效")?)
                .map_err(|_| "路径无效")?;
            let mut buf = vec![0u8; 65536];
            // The native method copies UTF-8 into this buffer only before returning.
            match unsafe { orbit_recognize(path.as_ptr(), buf.as_mut_ptr().cast(), buf.len()) } {
                0 => Ok(CStr::from_bytes_until_nul(&buf)
                    .map_err(|_| "识别结果无效")?
                    .to_string_lossy()
                    .into_owned()),
                1 => Err("请在系统设置中允许 Orbit 使用语音识别".into()),
                2 => Err("本机中文离线识别不可用，请检查听写语言包".into()),
                3 => Err("本机识别超时".into()),
                _ => Err("无法识别录音，请重试".into()),
            }
        })
        .await
        .map_err(|_| "识别进程失败")?
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = data;
        Err("请使用系统听写".into())
    }
}
