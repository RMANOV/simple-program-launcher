' The script and the installed Start Menu shortcut share their localized name.
Option Explicit
Dim shell, fso, link
Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
link = shell.SpecialFolders("Programs") & "\ArchLab\" & fso.GetBaseName(WScript.ScriptName) & ".lnk"
If Not fso.FileExists(link) Then
    MsgBox "ArchLab: missing Save shortcut.", vbExclamation, "ArchLab"
    WScript.Quit 1
End If
shell.Run Chr(34) & link & Chr(34), 1, False
