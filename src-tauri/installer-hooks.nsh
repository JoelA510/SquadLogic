; Interactive uninstall uses Tauri's existing "Delete app data" checkbox.
; Honor the same choice during silent removal. An upgrade always keeps its profile.
!macro NSIS_HOOK_PREUNINSTALL
  ${If} ${Silent}
  ${AndIf} $UpdateMode <> 1
    ClearErrors
    ${GetOptions} $CMDLINE "/DELETEAPPDATA" $0
    ${IfNot} ${Errors}
    ${AndIf} $0 == ""
      StrCpy $DeleteAppDataCheckboxState 1
    ${EndIf}
  ${EndIf}
  ${If} $DeleteAppDataCheckboxState = 1
  ${AndIf} $UpdateMode <> 1
    ; Use Tauri's current-user application close check before the cleanup worker.
    ; The WebView browser can finish releasing its profile after the window closes.
    !insertmacro CheckIfAppIsRunning "${MAINBINARYNAME}.exe" "${PRODUCTNAME}"
    InitPluginsDir
    File "/oname=$PLUGINSDIR\squadlogic-profile-cleanup.exe" "$%SQUADLOGIC_PROFILE_HELPER%"
    StrCpy $0 2
    ClearErrors
    ExecWait '"$PLUGINSDIR\squadlogic-profile-cleanup.exe" --delete-app-data "${BUNDLEID}"' $0
    ${If} ${Errors}
    ${OrIf} $0 != 0
      StrCpy $1 "SquadLogic could not remove its profile. Close applications using SquadLogic data and run the uninstaller again."
      ${If} $0 = 3
        StrCpy $1 "SquadLogic found an unexpected profile location. Restore its original profile folders, then run the uninstaller again."
      ${EndIf}
      MessageBox MB_ICONSTOP|MB_OK "$1" /SD IDOK
      SetErrorLevel 2
      Abort "$1"
    ${EndIf}
    ; The helper removed both roots. Keep Tauri's explicit registry cleanup for this
    ; current-user installation, and skip its later unverified recursive directory pass.
    DeleteRegKey HKCU "${MANUPRODUCTKEY}"
    DeleteRegKey /ifempty HKCU "${MANUKEY}"
    StrCpy $DeleteAppDataCheckboxState 0
  ${EndIf}
!macroend
