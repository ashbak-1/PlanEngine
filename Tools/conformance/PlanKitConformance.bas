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
    Print #logFile, caseName & vbTab & "saved"
    RunCase = True
    Exit Function

Failed:
    Print #logFile, caseName & vbTab & "FAILED at " & stage & ": " & Err.Description
    On Error Resume Next
    FileCloseEx Save:=pjDoNotSave
    RunCase = False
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
