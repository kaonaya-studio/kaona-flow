On Error Resume Next
Set WshShell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
Set WshEnv = WshShell.Environment("PROCESS")
WshEnv.Remove "ELECTRON_RUN_AS_NODE"
WshEnv.Remove "ANTIGRAVITY_AGENT"

repoRoot = fso.GetParentFolderName(WScript.ScriptFullName)
restartFlag = fso.BuildPath(repoRoot, "data\restart.flag")
If fso.FileExists(restartFlag) Then
    fso.DeleteFile restartFlag, True
    WshShell.Run "cmd.exe /c taskkill /F /IM electron.exe /IM KaonaSpeech.exe >nul 2>&1", 0, True
    WshShell.Run "powershell.exe -NoProfile -WindowStyle Hidden -Command ""$r = '" & Replace(repoRoot, "'", "''") & "'; Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($r, [System.StringComparison]::OrdinalIgnoreCase) -and $_.Name -eq 'python.exe' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }""", 0, True
    WScript.Sleep 600
End If

On Error GoTo 0
desktopDir = fso.BuildPath(repoRoot, "apps\desktop")
WshShell.CurrentDirectory = desktopDir
kaonaExe = fso.BuildPath(desktopDir, "node_modules\electron\dist\KaonaSpeech.exe")
electronExe = fso.BuildPath(desktopDir, "node_modules\electron\dist\electron.exe")
extraArgs = ""
If WScript.Arguments.Count > 0 Then
    For i = 0 To WScript.Arguments.Count - 1
        extraArgs = extraArgs & " " & WScript.Arguments(i)
    Next
End If

If fso.FileExists(kaonaExe) Then
    WshShell.Run """" & kaonaExe & """ ." & extraArgs, 1, False
Else
    WshShell.Run """" & electronExe & """ ." & extraArgs, 1, False
End If
