' Use the user's installed ArchLab GUI shortcut, never a console script.
Option Explicit
Dim shell, fso, link
Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
link = shell.SpecialFolders("Programs") & "\ArchLab\ArchLab " & ChrW(&H2013) & " KDE.lnk"
If Not fso.FileExists(link) Then
    MsgBox "ArchLab: missing Start Menu shortcut.", vbExclamation, "ArchLab"
    WScript.Quit 1
End If
shell.Run Chr(34) & link & Chr(34), 1, False
