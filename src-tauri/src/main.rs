#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::ptr::null_mut;
mod isolation;
mod local_archives;
mod local_connections;
mod local_domain;
mod local_permits;
mod local_reports;
mod local_theme;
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
fn local_theme_preference(window: WebviewWindow, dark: Option<bool>) -> Result<bool, String> {
    require_local_workspace(&window)?;
    let directory = window
        .path()
        .app_local_data_dir()
        .map_err(|e| e.to_string())?;
    local_theme::preference(&directory, dark).map_err(|e| e.to_string())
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
    state.league_action(&session, request)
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
            pick_file(
                &window,
                if save {
                    local_archives::FileSelection::SaveArchive
                } else {
                    local_archives::FileSelection::OpenArchive
                },
            )
        })
    })
    .await
    .map_err(|_| "ARCHIVE_IO: The file operation was interrupted.")?
}

fn pick_file(
    window: &WebviewWindow,
    selection: local_archives::FileSelection,
) -> Result<Option<local_archives::PickedFile>, String> {
    let (sender, receiver) = std::sync::mpsc::sync_channel(1);
    let dialog = window.clone();
    window
        .run_on_main_thread(move || {
            let result = dialog
                .hwnd()
                .map_err(|_| "FILE_DIALOG: Windows could not find the local workspace.".to_owned())
                .and_then(|hwnd| local_archives::choose(hwnd.0, selection));
            let _ = sender.send(result); // A closing workspace can drop its waiting worker.
        })
        .map_err(|_| "FILE_DIALOG: Windows could not display the file picker.")?;
    let finish = receiver
        .recv()
        .map_err(|_| "FILE_DIALOG: The workspace closed before choosing a file.".to_owned())??;
    finish()
}

#[tauri::command]
async fn local_facility_permit(
    window: WebviewWindow,
    session: String,
    request: local_permits::Action,
) -> Result<serde_json::Value, String> {
    require_local_workspace(&window)?;
    tauri::async_runtime::spawn_blocking(move || {
        let vault = window.state::<LocalVault>();
        local_permits::run(&vault, &session, request, |selection| {
            pick_file(&window, selection)
        })
    })
    .await
    .map_err(|_| "PERMIT_IO: The permit operation was interrupted.".to_owned())?
}

#[tauri::command]
async fn local_facility_permit_preview(
    window: WebviewWindow,
    session: String,
    league_id: String,
    permit_id: String,
    sha256: String,
) -> Result<tauri::ipc::Response, String> {
    require_local_workspace(&window)?;
    tauri::async_runtime::spawn_blocking(move || {
        local_permits::preview_bytes(
            &window.state::<LocalVault>(),
            &session,
            &league_id,
            &permit_id,
            &sha256,
        )
        .map(tauri::ipc::Response::new)
    })
    .await
    .map_err(|_| "PERMIT_IO: The attachment preview was interrupted.".to_owned())?
}

#[tauri::command]
async fn local_facility_permit_pdf_page(
    window: WebviewWindow,
    session: String,
    league_id: String,
    permit_id: String,
    sha256: String,
    page_index: u32,
) -> Result<tauri::ipc::Response, String> {
    require_local_workspace(&window)?;
    tauri::async_runtime::spawn_blocking(move || {
        local_permits::pdf::page(
            &window.state::<LocalVault>(),
            &session,
            &league_id,
            &permit_id,
            &sha256,
            page_index,
        )
        .map(tauri::ipc::Response::new)
    })
    .await
    .map_err(|_| "PERMIT_PDF: Windows interrupted the page preview.".to_owned())?
}

#[tauri::command]
async fn local_save_weekly_template(
    window: WebviewWindow,
    session: String,
    format: String,
) -> Result<serde_json::Value, String> {
    require_local_workspace(&window)?;
    tauri::async_runtime::spawn_blocking(move || {
        local_reports::save_weekly_template(
            &window.state::<LocalVault>(),
            &session,
            &format,
            |selection| pick_file(&window, selection),
        )
    })
    .await
    .map_err(|_| "TEMPLATE_IO: Windows interrupted the template export.".to_owned())?
}

#[tauri::command]
async fn local_save_report(
    window: WebviewWindow,
    session: String,
    format: String,
    suggested_name: String,
    content: String,
    context: Option<local_archives::ExportContext>,
) -> Result<serde_json::Value, String> {
    require_local_workspace(&window)?;
    tauri::async_runtime::spawn_blocking(move || {
        local_reports::save_scoped(
            &window.state::<LocalVault>(),
            &session,
            format,
            suggested_name,
            content,
            context,
            |selection| pick_file(&window, selection),
        )
    })
    .await
    .map_err(|_| "REPORT_IO: The report export was interrupted.".to_owned())?
}

#[tauri::command]
async fn local_publication_baseline(
    window: WebviewWindow,
    session: String,
    request: local_archives::publication::Action,
) -> Result<serde_json::Value, String> {
    require_local_workspace(&window)?;
    tauri::async_runtime::spawn_blocking(move || {
        local_archives::publication::run(&window.state::<LocalVault>(), &session, request)
    })
    .await
    .map_err(|_| "PUBLICATION_IO: The baseline operation was interrupted.".to_owned())?
}
#[tauri::command]
async fn local_league_history(
    window: WebviewWindow,
    session: String,
    request: local_archives::activity::Action,
) -> Result<serde_json::Value, String> {
    require_local_workspace(&window)?;
    tauri::async_runtime::spawn_blocking(move || {
        local_archives::activity::run(&window.state::<LocalVault>(), &session, request)
    })
    .await
    .map_err(|_| "HISTORY_IO: The history operation was interrupted.".to_owned())?
}

#[tauri::command]
async fn local_league_sync(
    window: WebviewWindow,
    session: String,
    request: local_connections::transfer::Action,
) -> Result<serde_json::Value, String> {
    require_local_workspace(&window)?;
    tauri::async_runtime::spawn_blocking(move || {
        local_connections::transfer::run(
            &window.state::<LocalVault>(),
            &window.state::<local_connections::Operations>(),
            &session,
            request,
        )
    })
    .await
    .map_err(|_| {
        "SYNC_INTERRUPTED: The transfer was interrupted. Reopen its saved status before retrying."
            .to_owned()
    })?
}

#[tauri::command]
async fn local_deployment_connection(
    window: WebviewWindow,
    session: String,
    request: local_connections::Action,
) -> Result<serde_json::Value, String> {
    require_local_workspace(&window)?;
    tauri::async_runtime::spawn_blocking(move || {
        local_connections::run(
            &window.state::<LocalVault>(),
            &window.state::<local_connections::Operations>(),
            &session,
            request,
            |url| launch_sign_in(&window, url),
        )
    })
    .await
    .map_err(|_| "CONNECTION_INTERRUPTED: The connection was interrupted. Try again.".to_owned())?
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
    fn failed() {
        unsafe {
            MessageBoxW(
                null_mut(),
                w!("Windows could not open this link. Check your default browser and try again."),
                w!("SquadLogic"),
                MB_ICONERROR,
            );
        }
    }
    match isolation::isolated() {
        Ok(true) if url.scheme() == "https" => {
            // Navigation callbacks are already on the UI thread. Never join here.
            let Ok(launch) = windows::Foundation::Uri::CreateUri(&url.as_str().into())
                .and_then(|uri| windows::System::Launcher::LaunchUriAsync(&uri))
            else {
                return failed();
            };
            tauri::async_runtime::spawn(async move {
                if !matches!(launch.await, Ok(true)) {
                    failed();
                }
            });
        }
        Ok(false) if launch_browser(url) => {}
        _ => failed(),
    }
}
fn launch_sign_in(window: &WebviewWindow, url: &Url) -> Result<(), String> {
    const FAILURE: &str =
        "CONNECTION_BROWSER: Windows could not open the sign-in page. Check your default browser.";
    if !isolation::isolated()? {
        return launch_browser(url)
            .then_some(())
            .ok_or_else(|| FAILURE.into());
    }
    if url.scheme() != "https" {
        return Err(FAILURE.into());
    }
    let (send, receive) = std::sync::mpsc::sync_channel(1);
    let address = windows::core::HSTRING::from(url.as_str());
    window
        .run_on_main_thread(move || {
            let launch = windows::Foundation::Uri::CreateUri(&address)
                .and_then(|uri| windows::System::Launcher::LaunchUriAsync(&uri));
            let _ = send.send(launch); // A closing workspace can drop the waiting worker.
        })
        .map_err(|_| FAILURE)?;
    let launch = receive.recv().map_err(|_| FAILURE)?.map_err(|_| FAILURE)?;
    isolation::worker(|| launch.join())
        .map_err(|_| FAILURE)?
        .then_some(())
        .ok_or_else(|| FAILURE.into())
}

fn launch_browser(url: &Url) -> bool {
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
        result as isize > 32
    }
}

fn main() {
    // Keep the UI apartment alive from activation to shutdown, including
    // the interval between Windows activation and WebView construction.
    let _ui = isolation::Apartment::ui().expect("Windows could not start the desktop runtime.");
    if local_connections::handle_activation() {
        return;
    }
    tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            local_theme_preference,
            list_local_profiles,
            create_local_profile,
            unlock_local_profile,
            lock_local_profile,
            change_local_profile_lock,
            local_league_action,
            local_league_archive,
            local_facility_permit,
            local_facility_permit_preview,
            local_facility_permit_pdf_page,
            local_save_report,
            local_save_weekly_template,
            local_league_history,
            local_publication_baseline,
            local_deployment_connection,
            local_league_sync
        ])
        .setup(|app| {
            app.manage(local_connections::Operations::default());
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
