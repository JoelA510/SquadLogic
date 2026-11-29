#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::ptr::null_mut;
mod local_archives;
mod local_domain;
mod local_vault;
use local_vault::{LocalVault, Profile, Unlocked};
use tauri::{webview::NewWindowResponse, Manager, State, Url, WebviewWindow, WebviewWindowBuilder};
use windows_sys::{
    core::w,
    Win32::UI::{
        Shell::ShellExecuteW,
        WindowsAndMessaging::{MessageBoxW, MB_ICONERROR, SW_SHOWNORMAL},
    },
};

fn app_origin(url: &Url) -> bool {
    url.origin().ascii_serialization() == "https://tauri.localhost"
}

fn is_offline_build() -> bool {
    option_env!("SQUADLOGIC_DESKTOP_LOCAL_WORKSPACE") == Some("true")
}

fn local_workspace_allowed(offline_build: bool, label: &str, url: &Url) -> bool {
    offline_build
        && label == "main"
        && app_origin(url)
        && url.username().is_empty()
        && url.password().is_none()
}

fn require_local_workspace(window: &WebviewWindow) -> Result<(), String> {
    if window
        .url()
        .is_ok_and(|url| local_workspace_allowed(is_offline_build(), window.label(), &url))
    {
        Ok(())
    } else {
        Err("LOCAL_FORBIDDEN: This operation requires the installed local workspace.".into())
    }
}

#[tauri::command]
fn list_local_profiles(
    window: WebviewWindow,
    state: State<'_, LocalVault>,
) -> Result<Vec<Profile>, String> {
    require_local_workspace(&window)?;
    state.list()
}

#[tauri::command]
fn create_local_profile(
    window: WebviewWindow,
    state: State<'_, LocalVault>,
    name: String,
    secret: Option<String>,
    request_id: Option<String>,
) -> Result<Unlocked, String> {
    require_local_workspace(&window)?;
    state.create(name, secret, request_id)
}

#[tauri::command]
fn unlock_local_profile(
    window: WebviewWindow,
    state: State<'_, LocalVault>,
    id: String,
    secret: Option<String>,
) -> Result<Unlocked, String> {
    require_local_workspace(&window)?;
    state.unlock(id, secret)
}

#[tauri::command]
fn lock_local_profile(
    window: WebviewWindow,
    state: State<'_, LocalVault>,
    session: String,
) -> Result<(), String> {
    require_local_workspace(&window)?;
    state.lock(&session)
}

#[tauri::command]
fn local_league_action(
    window: WebviewWindow,
    state: State<'_, LocalVault>,
    session: String,
    request: serde_json::Value,
) -> Result<serde_json::Value, String> {
    require_local_workspace(&window)?;
    state.with_connection(&session, |db, profile| {
        local_domain::dispatch(db, profile, request)
    })
}

#[tauri::command]
async fn local_league_archive(
    window: WebviewWindow,
    session: String,
    request: local_archives::Action,
) -> Result<serde_json::Value, String> {
    require_local_workspace(&window)?;
    tauri::async_runtime::spawn_blocking(move || {
        let state = window.state::<LocalVault>();
        local_archives::run(&state, &session, request, |save| {
            let (result, receiver) = std::sync::mpsc::sync_channel(1);
            let dialog = window.clone();
            window
                .run_on_main_thread(move || {
                    let selection = dialog
                        .hwnd()
                        .map_err(|_| {
                            "ARCHIVE_DIALOG: Windows could not find the local workspace.".to_owned()
                        })
                        .and_then(|owner| local_archives::choose(owner.0, save));
                    // A closing workspace can drop the waiting worker.
                    let _ = result.send(selection);
                })
                .map_err(|_| "ARCHIVE_DIALOG: Windows could not display the file picker.")?;
            receiver
                .recv()
                .map_err(|_| "ARCHIVE_DIALOG: The workspace closed before choosing a file.")?
        })
    })
    .await
    .map_err(|_| "ARCHIVE_IO: The file operation was interrupted.")?
}

#[tauri::command]
fn change_local_profile_lock(
    window: WebviewWindow,
    state: State<'_, LocalVault>,
    session: String,
    current_secret: Option<String>,
    new_secret: Option<String>,
    request_id: Option<String>,
) -> Result<Profile, String> {
    require_local_workspace(&window)?;
    state.change_lock(&session, current_secret, new_secret, request_id)
}

fn workspace_navigation(url: &Url) -> bool {
    // WebView2 handles the user's mail link with Windows' configured mail app.
    if url.scheme() == "mailto" {
        return url.cannot_be_a_base() && !url.path().is_empty();
    }
    url.username().is_empty()
        && url.password().is_none()
        && (app_origin(url)
            || url.origin().ascii_serialization() == "https://squadlogic.secureyour.tech")
}

fn external_link(url: &Url) -> bool {
    (url.scheme() == "https" || permit_link(url))
        && url.host_str().is_some()
        && url.username().is_empty()
        && url.password().is_none()
        && !app_origin(url)
}

fn permit_link(url: &Url) -> bool {
    let origin = url.origin().ascii_serialization();
    (origin == "https://mmwupqsjkikqzvmdvuzm.supabase.co"
        || option_env!("SQUADLOGIC_QA_API") == Some(origin.as_str()))
        && url.username().is_empty()
        && url.password().is_none()
        && url
            .path()
            .starts_with("/storage/v1/object/sign/facility-permits/")
}

fn open_browser(url: &Url) {
    let address: Vec<u16> = url.as_str().encode_utf16().chain(Some(0)).collect();
    // ShellExecute receives one validated web URL, with no command interpreter.
    // A signed permit address must never enter logs.
    unsafe {
        let result = ShellExecuteW(
            null_mut(),
            w!("open"),
            address.as_ptr(),
            null_mut(),
            null_mut(),
            SW_SHOWNORMAL,
        );
        if result as isize <= 32 {
            MessageBoxW(
                null_mut(),
                w!("Windows could not open this link. Check your default browser and try again."),
                w!("SquadLogic"),
                MB_ICONERROR,
            );
        }
    }
}

fn main() {
    tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            list_local_profiles,
            create_local_profile,
            unlock_local_profile,
            lock_local_profile,
            change_local_profile_lock,
            local_league_action,
            local_league_archive
        ])
        .setup(|app| {
            app.manage(LocalVault::new(app.path().app_local_data_dir()?));
            let mut builder = WebviewWindowBuilder::from_config(app, &app.config().app.windows[0])?;
            if is_offline_build() {
                builder = builder.incognito(true);
            }
            builder
                .on_navigation(|url| {
                    if is_offline_build() {
                        return app_origin(url);
                    }
                    // The hosted reader falls back here when its reserved blank popup is denied.
                    if permit_link(url) {
                        open_browser(url);
                        return false;
                    }
                    workspace_navigation(url)
                })
                .on_new_window(|url, _| {
                    if external_link(&url) {
                        open_browser(&url);
                    }
                    NewWindowResponse::Deny
                })
                .build()?;
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("SquadLogic could not start its Windows application");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_profile_access_belongs_only_to_the_local_build_and_workspace() {
        let local = Url::parse("https://tauri.localhost/import").unwrap();
        assert!(local_workspace_allowed(true, "main", &local));
        assert!(!local_workspace_allowed(false, "main", &local));
        assert!(!local_workspace_allowed(true, "connected", &local));
        for other in [
            "http://tauri.localhost/",
            "https://tauri.localhost:8484/",
            "https://user@tauri.localhost/",
            "https://squadlogic.secureyour.tech/",
        ] {
            assert!(!local_workspace_allowed(
                true,
                "main",
                &Url::parse(other).unwrap()
            ));
        }
    }

    #[test]
    fn the_main_window_loads_only_the_bundle_or_the_configured_hosted_workspace() {
        assert!(workspace_navigation(
            &Url::parse("https://squadlogic.secureyour.tech/teams").unwrap()
        ));
        assert!(workspace_navigation(
            &Url::parse("https://tauri.localhost/players/2").unwrap()
        ));
        assert!(!workspace_navigation(
            &Url::parse("https://other.example/players").unwrap()
        ));
        assert!(!workspace_navigation(
            &Url::parse("https://tauri.localhost:8080").unwrap()
        ));
    }

    #[test]
    fn external_handoffs_are_web_links() {
        assert!(external_link(
            &Url::parse("https://squadlogic.secureyour.tech").unwrap()
        ));
        for address in [
            "file:///C:/demo",
            "https://tauri.localhost",
            "https://name@host.example/invite",
            "about:blank",
        ] {
            assert!(!external_link(&Url::parse(address).unwrap()));
        }
    }

    #[test]
    fn lets_webview2_hand_off_addressed_mail_drafts() {
        for address in [
            "mailto:coach@example.test",
            "mailto:coach@example.test?subject=Practice&body=First%20line%0ASecond",
        ] {
            assert!(workspace_navigation(&Url::parse(address).unwrap()));
        }
        for address in ["mailto:", "mailto://example.test/address", "tel:12345"] {
            assert!(!workspace_navigation(&Url::parse(address).unwrap()));
        }
    }

    #[test]
    fn permit_windows_only_load_the_configured_signed_bucket() {
        assert!(permit_link(&Url::parse("https://mmwupqsjkikqzvmdvuzm.supabase.co/storage/v1/object/sign/facility-permits/test.pdf").unwrap()));
        assert!(!permit_link(
            &Url::parse("https://example.org/storage/v1/object/sign/facility-permits/test.pdf")
                .unwrap()
        ));
        assert!(!permit_link(
            &Url::parse(
                "https://mmwupqsjkikqzvmdvuzm.supabase.co/storage/v1/object/sign/other/test.pdf"
            )
            .unwrap()
        ));
    }
}
