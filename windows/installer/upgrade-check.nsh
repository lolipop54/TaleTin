; 预检不截断文件。只有升级时遇到共享冲突、且所有持有进程均已没有线程，
; 才让系统把旧映像改名留在原目录。权限错误、正常运行和未知占用都不放行。
!macro CheckExistingFile RelativePath
    StrCpy $0 "$INSTDIR\${RelativePath}"
    ${If} ${FileExists} "$0"
        System::Call 'kernel32::CreateFileW(w r0, i 0x40000000, i 1, p 0, i 3, i 0x80, p 0) p .r1 ?e'
        Pop $2
        ${If} $1 != -1
            System::Call 'kernel32::CloseHandle(p r1)'
        ${Else}
            StrCmp $Upgrade 1 0 preflightBlocked
            StrCmp $2 32 0 preflightBlocked
            StrCpy $3 0
            ClearErrors
            ExecWait '"$PLUGINSDIR\lock-check.exe" "$0"' $3
            IfErrors preflightBlocked
            StrCmp $3 7341 0 preflightBlocked
            ; 不覆盖同名备份，也不安排重启后才安装新版。
            ClearErrors
            Rename "$0" "$0$BackupSuffix"
            IfErrors preflightBlocked
            Push $0
            IntOp $MovedCount $MovedCount + 1
        ${EndIf}
    ${EndIf}
!macroend

!macro FinishMovedFiles Action
    ${DoWhile} $MovedCount > 0
        Pop $4
        IntOp $MovedCount $MovedCount - 1
        !if "${Action}" != "discard"
            !if "${Action}" == "restore"
                ; 复制中止时只撤回本轮已写入的替换文件。预检失败时不删除任何原名文件。
                IfFileExists "$4" 0 +2
                Delete "$4"
            !endif
            ClearErrors
            Rename "$4$BackupSuffix" "$4"
            ${If} ${Errors}
                MessageBox MB_OK|MB_ICONSTOP "旧文件未能恢复，请保留备份：$4$BackupSuffix" /SD IDOK
            ${EndIf}
        !else
            ; 已退出进程的映像有时要到重启才能释放。只清理由本次改名的旧文件。
            Delete /REBOOTOK "$4$BackupSuffix"
        !endif
    ${Loop}
    ClearErrors
!macroend
