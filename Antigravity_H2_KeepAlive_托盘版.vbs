Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
ps1 = fso.BuildPath(dir, "tray\keepalive-tray.ps1")

extra = ""
For Each a In WScript.Arguments
    If a = "--no-launch" Then
        extra = extra & " -NoAutoLaunch"
    ElseIf a = "--panel" Or a = "--open-panel" Then
        extra = extra & " -OpenPanel"
    End If
Next

cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File """ & ps1 & """" & extra
sh.Run cmd, 0, False
