fn main() {
    let manifest = tauri_build::AppManifest::new().commands(&[
        "local_theme_preference",
        "list_local_profiles",
        "create_local_profile",
        "unlock_local_profile",
        "lock_local_profile",
        "change_local_profile_lock",
        "local_league_action",
        "local_league_archive",
        "local_facility_permit",
        "local_facility_permit_preview",
        "local_facility_permit_pdf_page",
        "local_save_report",
        "local_save_weekly_template",
        "local_league_history",
        "local_publication_baseline",
        "local_deployment_connection",
        "local_league_sync",
    ]);
    tauri_build::try_build(tauri_build::Attributes::new().app_manifest(manifest))
        .expect("SquadLogic desktop build configuration is invalid");
}
