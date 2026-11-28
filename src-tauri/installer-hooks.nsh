; Interactive uninstall uses Tauri's existing "Delete app data" checkbox.
; Honor the same choice during silent removal. Tauri scopes it to the bundle
; identifier in the current user's AppData and guards removal in update mode.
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
!macroend
