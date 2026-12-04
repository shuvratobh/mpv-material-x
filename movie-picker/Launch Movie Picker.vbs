Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

dir = fso.GetParentFolderName(WScript.ScriptFullName)
serverScript = fso.BuildPath(dir, "server.py")
url = "http://127.0.0.1:8765"

Function IsServerUp()
    On Error Resume Next
    Set http = CreateObject("MSXML2.ServerXMLHTTP.6.0")
    http.setTimeouts 300, 300, 300, 300
    http.open "GET", url & "/api/health", False
    http.send
    IsServerUp = (Err.Number = 0 And http.status = 200)
    On Error GoTo 0
End Function

If Not IsServerUp() Then
    shell.Run "pythonw """ & serverScript & """", 0, False
    For i = 1 To 15
        WScript.Sleep 200
        If IsServerUp() Then Exit For
    Next
End If

shell.Run url, 1, False
