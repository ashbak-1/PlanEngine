Attribute VB_Name = "PlanKitConformance"
' PlanKit: Microsoft Project XML plans in Swift
' Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.
'
' Runs the PlanKit conformance cases in Microsoft Project (docs/CONFORMANCE.md).
' For each case in manifest.csv it opens <case>.xml, applies the case's edits,
' lets Project calculate, and saves the result as <case>.xml and <case>.mpp in
' the "project" folder next to the "inputs" folder. It never changes the inputs.
' Step-by-step instructions: docs/PROJECT-BATCH.md.
'
' Actions in manifest.csv (columns case, action, arg1, arg2, arg3):
'   open                          nothing to do after opening
'   percent   <task> <percent>    set the task's % complete
'   duration  <task> <minutes>    set the task's duration, in working minutes
'   assign    <task> <resource>   assign the resource to the task at its default units
'   level     <order> <withinSlack 0/1> <canSplit 0/1>   level resources; order is id, standard or priority

Option Explicit

Public Sub RunPlanKitCases()
    Dim folder As String
    folder = InputBox("Folder that holds manifest.csv and the case files (the Conformance\inputs folder):", _
                      "PlanKit conformance", "C:\PlanKit\Conformance\inputs")
    If Len(folder) = 0 Then Exit Sub
    If Right$(folder, 1) <> "\" Then folder = folder & "\"
    If Len(Dir$(folder & "manifest.csv")) = 0 Then
        MsgBox "manifest.csv was not found in " & folder, vbExclamation, "PlanKit conformance"
        Exit Sub
    End If

    Dim onlyCase As String
    onlyCase = Trim$(InputBox("To run one case only, type its name (for example S-001). " & _
                              "Leave it blank to run every case.", "PlanKit conformance", ""))

    Dim outDir As String
    outDir = Left$(folder, Len(folder) - 1)
    outDir = Left$(outDir, InStrRev(outDir, "\")) & "project\"
    If Len(Dir$(outDir, vbDirectory)) = 0 Then MkDir outDir

    Dim logFile As Integer
    logFile = FreeFile
    Open outDir & "run-log.txt" For Output As #logFile
    Print #logFile, "PlanKit conformance run, " & Format$(Now, "yyyy-mm-dd hh:nn:ss")
    Print #logFile, "Microsoft Project version " & Application.Version
    Print #logFile, "Inputs: " & folder

    Dim lines() As String
    lines = ReadLines(folder & "manifest.csv")

    Dim i As Long, j As Long, caseName As String, passed As Long, failed As Long
    Application.DisplayAlerts = False
    i = 1 ' line 0 is the header
    Do While i <= UBound(lines)
        caseName = FieldAt(lines(i), 0)
        j = i
        Do While j + 1 <= UBound(lines)
            If FieldAt(lines(j + 1), 0) <> caseName Then Exit Do
            j = j + 1
        Loop
        If Len(caseName) > 0 Then
            If Len(onlyCase) = 0 Or StrComp(caseName, onlyCase, vbTextCompare) = 0 Then
                If RunCase(folder, outDir, caseName, lines, i, j, logFile) Then
                    passed = passed + 1
                Else
                    failed = failed + 1
                End If
            End If
        End If
        i = j + 1
    Loop
    Application.DisplayAlerts = True

    Print #logFile, "Done: " & passed & " saved, " & failed & " failed."
    Close #logFile
    MsgBox passed & " cases saved, " & failed & " failed." & vbCrLf & vbCrLf & _
           "Results and run-log.txt are in " & outDir, vbInformation, "PlanKit conformance"
End Sub

Private Function RunCase(folder As String, outDir As String, caseName As String, lines() As String, _
                         first As Long, last As Long, logFile As Integer) As Boolean
    Dim stage As String, k As Long, action As String
    On Error GoTo Failed

    stage = "open"
    If Not FileOpenEx(Name:=folder & caseName & ".xml", FormatID:="MSProject.xml", _
                      DoNotLoadFromEnterprise:=True) Then
        Err.Raise vbObjectError + 1, , "Project did not open the file"
    End If

    stage = "put back durations"
    Dim repaired As Long
    repaired = RepairDurations(folder & caseName & ".xml")

    For k = first To last
        action = FieldAt(lines(k), 1)
        stage = action & " " & FieldAt(lines(k), 2)
        Select Case action
            Case "open", ""
                ' Nothing to do.
            Case "percent"
                FindTask(FieldAt(lines(k), 2)).PercentComplete = CLng(FieldAt(lines(k), 3))
            Case "duration"
                FindTask(FieldAt(lines(k), 2)).Duration = CLng(FieldAt(lines(k), 3))
            Case "assign"
                FindTask(FieldAt(lines(k), 2)).Assignments.Add ResourceID:=FindResource(FieldAt(lines(k), 3)).ID
            Case "level"
                LevelingOptions Automatic:=False, DelayInSlack:=(FieldAt(lines(k), 3) = "1"), _
                                AutoClearLeveling:=True, Order:=LevelOrder(FieldAt(lines(k), 2)), _
                                LevelEntireProject:=True, LevelIndividualAssignments:=False, _
                                LevelingCanSplit:=(FieldAt(lines(k), 4) = "1"), LevelProposedBookings:=True
                LevelNow All:=True
            Case Else
                Err.Raise vbObjectError + 2, , "Unknown action: " & action
        End Select
    Next k

    stage = "calculate"
    CalculateProject
    stage = "save as XML"
    FileSaveAs Name:=outDir & caseName & ".xml", FormatID:="MSProject.xml"
    stage = "save as .mpp"
    FileSaveAs Name:=outDir & caseName & ".mpp", FormatID:="MSProject.mpp"
    FileCloseEx Save:=pjDoNotSave
    If repaired > 0 Then
        Print #logFile, caseName & vbTab & "saved" & vbTab & "durations put back after import: " & repaired
    Else
        Print #logFile, caseName & vbTab & "saved"
    End If
    RunCase = True
    Exit Function

Failed:
    Print #logFile, caseName & vbTab & "FAILED at " & stage & ": " & Err.Description
    On Error Resume Next
    FileCloseEx Save:=pjDoNotSave
    RunCase = False
End Function

' Project's XML import drops the duration of a task that has no work to drive
' it: run 1 opened 651 such tasks at 0 days (docs/CONFORMANCE.md, 3.5). This
' puts back the duration of each leaf task that opened at 0 but has one in the
' input file, before the case's edits. Returns how many it put back.
Private Function RepairDurations(path As String) As Long
    Dim doc As Object, node As Object, uidNode As Object, durNode As Object, fmtNode As Object
    Dim t As Task, stored As Double, fmt As Long, count As Long

    Set doc = CreateObject("MSXML2.DOMDocument.6.0")
    doc.async = False
    doc.validateOnParse = False
    doc.setProperty "SelectionLanguage", "XPath"
    doc.setProperty "SelectionNamespaces", "xmlns:p='http://schemas.microsoft.com/project'"
    If Not doc.Load(path) Then
        Err.Raise vbObjectError + 5, , "Could not read " & path & ": " & doc.parseError.reason
    End If

    For Each node In doc.SelectNodes("/p:Project/p:Tasks/p:Task")
        Set uidNode = node.SelectSingleNode("p:UID")
        Set durNode = node.SelectSingleNode("p:Duration")
        If Not (uidNode Is Nothing Or durNode Is Nothing) Then
            stored = XsdMinutes(durNode.Text)
            Set t = TaskByUID(CLng(uidNode.Text))
            If Not t Is Nothing Then
                If stored > 0 And Not t.Summary Then
                    If t.Duration = 0 Then
                        fmt = 7
                        Set fmtNode = node.SelectSingleNode("p:DurationFormat")
                        If Not fmtNode Is Nothing Then fmt = CLng(fmtNode.Text)
                        If ElapsedMinutes(fmt) > 0 Then
                            t.SetField pjTaskDuration, Trim$(Str$(stored / ElapsedMinutes(fmt))) & " " & ElapsedLabel(fmt)
                        Else
                            t.Duration = CLng(stored)
                        End If
                        t.Milestone = False
                        count = count + 1
                    End If
                End If
            End If
        End If
    Next node
    RepairDurations = count
End Function

' Minutes in one unit of an elapsed duration format, or 0 for a working-time format.
Private Function ElapsedMinutes(fmt As Long) As Double
    Select Case fmt
        Case 4, 36: ElapsedMinutes = 1          ' elapsed minutes
        Case 6, 38: ElapsedMinutes = 60         ' elapsed hours
        Case 8, 40: ElapsedMinutes = 1440       ' elapsed days
        Case 10, 42: ElapsedMinutes = 10080     ' elapsed weeks
        Case 12, 44: ElapsedMinutes = 43200     ' elapsed months of 30 days
        Case Else: ElapsedMinutes = 0
    End Select
End Function

Private Function ElapsedLabel(fmt As Long) As String
    Select Case fmt
        Case 4, 36: ElapsedLabel = "emins"
        Case 6, 38: ElapsedLabel = "ehrs"
        Case 8, 40: ElapsedLabel = "edays"
        Case 10, 42: ElapsedLabel = "ewks"
        Case Else: ElapsedLabel = "emons"
    End Select
End Function

' Minutes in an XML duration such as PT80H0M0S or -PT4H30M0S.
Private Function XsdMinutes(text As String) As Double
    Dim s As String, i As Long, ch As String, num As String, total As Double, sign As Double, inTime As Boolean
    s = UCase$(Trim$(text))
    sign = 1
    If Left$(s, 1) = "-" Then
        sign = -1
        s = Mid$(s, 2)
    End If
    For i = 1 To Len(s)
        ch = Mid$(s, i, 1)
        Select Case ch
            Case "T"
                inTime = True
            Case "0" To "9", "."
                num = num & ch
            Case "D"
                total = total + Val(num) * 1440
                num = ""
            Case "H"
                total = total + Val(num) * 60
                num = ""
            Case "M"
                If inTime Then total = total + Val(num) Else total = total + Val(num) * 43200
                num = ""
            Case "S"
                total = total + Val(num) / 60
                num = ""
        End Select
    Next i
    XsdMinutes = sign * total
End Function

Private Function TaskByUID(uid As Long) As Task
    Dim t As Task
    For Each t In ActiveProject.Tasks
        If Not t Is Nothing Then
            If t.UniqueID = uid Then
                Set TaskByUID = t
                Exit Function
            End If
        End If
    Next t
End Function

Private Function LevelOrder(orderName As String) As Long
    Select Case LCase$(orderName)
        Case "id": LevelOrder = 0           ' pjLevelID
        Case "standard": LevelOrder = 1     ' pjLevelStandard
        Case Else: LevelOrder = 2           ' pjLevelPriority
    End Select
End Function

Private Function FindTask(wanted As String) As Task
    Dim t As Task
    For Each t In ActiveProject.Tasks
        If Not t Is Nothing Then
            If t.Name = wanted Then
                Set FindTask = t
                Exit Function
            End If
        End If
    Next t
    Err.Raise vbObjectError + 3, , "No task named " & wanted
End Function

Private Function FindResource(wanted As String) As Resource
    Dim r As Resource
    For Each r In ActiveProject.Resources
        If Not r Is Nothing Then
            If r.Name = wanted Then
                Set FindResource = r
                Exit Function
            End If
        End If
    Next r
    Err.Raise vbObjectError + 4, , "No resource named " & wanted
End Function

' The manifest's lines, without line-end characters.
Private Function ReadLines(path As String) As String()
    Dim f As Integer, text As String
    f = FreeFile
    Open path For Binary Access Read As #f
    text = Space$(LOF(f))
    Get #f, , text
    Close #f
    ReadLines = Split(Replace(text, vbCr, ""), vbLf)
End Function

' Field `index` (0 to 4) of a manifest line. The first five fields never hold
' commas; the sixth, the description, may.
Private Function FieldAt(textLine As String, index As Long) As String
    Dim parts() As String
    If Len(textLine) = 0 Then Exit Function
    parts = Split(textLine, ",", 6)
    If index <= UBound(parts) Then FieldAt = Trim$(parts(index))
End Function
