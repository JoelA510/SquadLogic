fn main() {
    let manifest = tauri_build::AppManifest::new().commands(&[
        "list_local_profiles",
        "create_local_profile",
        "unlock_local_profile",
        "lock_local_profile",
        "change_local_profile_lock",
        "local_league_action",
    ]);
    tauri_build::try_build(tauri_build::Attributes::new().app_manifest(manifest))
        .expect("SquadLogic desktop build configuration is invalid");
}
