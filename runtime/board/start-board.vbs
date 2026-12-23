Option Explicit
Dim fso, sh, dir, script, ps, cmd, procEnv, dataPath, statePath, ackPath, logPath
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")

dir = fso.GetParentFolderName(WScript.ScriptFullName)
script = dir & "\floating-board.ps1"

Set procEnv = sh.Environment("PROCESS")
dataPath = sh.ExpandEnvironmentStrings("%USERPROFILE%") & "\.dsh\floating-board\data.json"
statePath = sh.ExpandEnvironmentStrings("%USERPROFILE%") & "\.dsh\floating-board"
If Len(procEnv("DSH_FLOATING_BOARD_DATA")) = 0 Then procEnv("DSH_FLOATING_BOARD_DATA") = dataPath
If Len(procEnv("DSH_FLOATING_BOARD_STATE")) = 0 Then procEnv("DSH_FLOATING_BOARD_STATE") = statePath
statePath = procEnv("DSH_FLOATING_BOARD_STATE")
If Len(procEnv("DSH_FLOATING_BOARD_ACK")) = 0 Then procEnv("DSH_FLOATING_BOARD_ACK") = statePath & "\board.ack.json"
If Len(procEnv("DSH_FLOATING_BOARD_LOG")) = 0 Then procEnv("DSH_FLOATING_BOARD_LOG") = statePath & "\board.log"
ackPath = procEnv("DSH_FLOATING_BOARD_ACK")
logPath = procEnv("DSH_FLOATING_BOARD_LOG")

Function JsonText(s)
    s = Replace(CStr(s), "\", "\\")
    s = Replace(s, """", "\""")
    s = Replace(s, vbCr, " ")
    s = Replace(s, vbLf, " ")
    JsonText = s
End Function

Sub WriteFailureAck(message, code)
    On Error Resume Next
    Dim f
    Set f = fso.CreateTextFile(ackPath, True, False)
    f.Write "{""ok"":false,""error"":""" & JsonText(message) & """,""exit_code"":" & CStr(code) & ",""log"":""" & JsonText(logPath) & """}"
    f.Close
End Sub

If Not fso.FileExists(script) Then
    WriteFailureAck "floating-board.ps1 was not found", 2
    MsgBox "floating-board.ps1 was not found." & vbCrLf & "Log: " & logPath, 16, "DSH Floating Board"
    WScript.Quit 2
End If

ps = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
If Not fso.FileExists(ps) Then
    WriteFailureAck "Windows PowerShell 5.1 was not found", 3
    MsgBox "Windows PowerShell 5.1 was not found." & vbCrLf & "Log: " & logPath, 16, "DSH Floating Board"
    WScript.Quit 3
End If

sh.CurrentDirectory = dir
cmd = """" & ps & """ -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & script & """"
On Error Resume Next
Dim code
code = sh.Run(cmd, 0, True)
If Err.Number <> 0 Then
    WriteFailureAck "Failed to launch PowerShell: " & Err.Description, 4
    MsgBox "Failed to launch PowerShell: " & Err.Description & vbCrLf & "Log: " & logPath, 16, "DSH Floating Board"
    WScript.Quit 4
End If
On Error GoTo 0

If code <> 0 Then
    Dim existing
    existing = ""
    On Error Resume Next
    If fso.FileExists(ackPath) Then
        Dim ts
        Set ts = fso.OpenTextFile(ackPath, 1, False)
        If Not ts.AtEndOfStream Then existing = ts.ReadAll
        ts.Close
    End If
    On Error GoTo 0
    If InStr(existing, """ok"":false") = 0 Then
        WriteFailureAck "floating-board.ps1 exited with code " & CStr(code) & " (startup failed, policy blocked, or XAML error). See log for details.", code
    End If
    MsgBox "The floating board failed to start (exit code " & CStr(code) & ")." & vbCrLf & "Log: " & logPath, 16, "DSH Floating Board"
    WScript.Quit code
End If

WScript.Quit 0