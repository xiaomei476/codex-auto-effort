Option Explicit
' Runs one PowerShell script without a console window.
' Usage: wscript.exe //B //Nologo Start-HiddenPowerShell.vbs <script.ps1> [arguments...]
' The task action is a GUI-subsystem host, so Windows never attaches the watcher
' to a terminal console. Closing an agent or terminal console therefore cannot
' deliver CTRL_CLOSE_EVENT (0xC000013A) to the long-running monitor.
Dim shell, fso, args, script, powershell, command, i, argument, result
Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
Set args = WScript.Arguments
If args.Count < 1 Then WScript.Quit 2
script = args(0)
If Not fso.FileExists(script) Then WScript.Quit 3
powershell = shell.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
If Not fso.FileExists(powershell) Then WScript.Quit 4
command = """" & powershell & """ -NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File """ & script & """"
For i = 1 To args.Count - 1
    argument = Replace(args(i), """", """""")
    command = command & " """ & argument & """"
Next
On Error Resume Next
result = shell.Run(command, 0, True)
If Err.Number <> 0 Then WScript.Quit 5
WScript.Quit result
