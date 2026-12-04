Option Explicit
Dim fso, sh, dir, script, ps, cmd, procEnv, dataPath, statePath
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")

dir = fso.GetParentFolderName(WScript.ScriptFullName)
script = dir & "\floating-board.ps1"

If Not fso.FileExists(script) Then
    MsgBox "floating-board.ps1 was not found.", 16, "DSH Floating Board"
    WScript.Quit 1
End If

Set procEnv = sh.Environment("PROCESS")
dataPath = sh.ExpandEnvironmentStrings("%USERPROFILE%") & "\.dsh\floating-board\data.json"
statePath = sh.ExpandEnvironmentStrings("%USERPROFILE%") & "\.dsh\floating-board"
If Len(procEnv("DSH_FLOATING_BOARD_DATA")) = 0 Then procEnv("DSH_FLOATING_BOARD_DATA") = dataPath
If Len(procEnv("DSH_FLOATING_BOARD_STATE")) = 0 Then procEnv("DSH_FLOATING_BOARD_STATE") = statePath

ps = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
sh.CurrentDirectory = dir
cmd = """" & ps & """ -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & script & """"
sh.Run cmd, 0, False
