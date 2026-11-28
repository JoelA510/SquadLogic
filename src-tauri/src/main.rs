#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::ptr::null_mut;
use tauri::{webview::NewWindowResponse, Url, WebviewWindowBuilder};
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
        .setup(|app| {
            WebviewWindowBuilder::from_config(app, &app.config().app.windows[0])?
                .on_navigation(|url| {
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
