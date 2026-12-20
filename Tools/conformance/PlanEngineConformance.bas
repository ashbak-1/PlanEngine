Attribute VB_Name = "PlanEngineConformance"
' PlanEngine: Microsoft Project XML plans in Swift
' Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.
'
' Runs the PlanEngine conformance cases in Microsoft Project (docs/CONFORMANCE.md).
' For each case in manifest.csv it opens <case>.xml, applies the case's edits,
' lets Project calculate, and saves the result as <case>.xml and <case>.mpp in
' the "project" folder next to the "inputs" folder. It never changes the inputs.
' Step-by-step instructions: docs/PROJECT-BATCH.md.
'
' Actions in manifest.csv (columns case, action, arg1, arg2, arg3):
'   open                          nothing to do after opening
'   percent   <task> <percent> [reject]  set the task's % complete; with reject, the case
'                                 expects Project to refuse it (an inactive task, run 2)
'   duration  <task> <minutes>    set the task's duration, in working minutes
'   assign    <task> <resource>   assign the resource to the task at its default units
'   level     <order> <withinSlack 0/1> <canSplit 0/1><individual 0/1>
'                                 level resources; order is id, standard or priority
'   baseline  <number>            save baseline 0 to 10 for all tasks
'   statusdate <yyyy-mm-ddThh:nn:ss>   set the status date
'   lag       <successor> <predecessor> <text>   set the link's lag, for example 50%
'   overtime  <task> <resource> <minutes>        set the assignment's overtime work
'   split     <task> <from> <to>  split the task: no work between the two times
'   link      <successor> <predecessor>          add a finish-to-start link
'   consolidate <plan a> <plan b> insert two plans (copies, not linked) after the last task
'   recurring <name> <minutes> <pattern>         INTERACTIVE: shows what to enter, then
'                                 opens Project's Recurring Task dialog. Run these cases on
'                                 their own by typing Y* when asked which case to run. The
'                                 task Project makes is checked against the case (name,
'                                 duration, number of occurrences) before it is saved.

Option Explicit

' Printed in run-log.txt and shown on the first box, so a run made with an older
' copy of this macro shows up (run 2d ran the run 2c macro: docs/PROJECT-BATCH.md).
Private Const MacroVersion As String = "2g"
' Project's PjResourceTypes values, as numbers.
Private Const ResourceTypeWork As Long = 0
Private Const ResourceTypeCost As Long = 2

Public Sub RunPlanEngineCases()
    ' The folder was C:\PlanKit\Conformance before the rename; offer whichever exists.
    Dim suggested As String
    suggested = "C:\PlanEngine\Conformance\inputs"
    If Len(Dir$(suggested & "\manifest.csv")) = 0 Then
        If Len(Dir$("C:\PlanKit\Conformance\inputs\manifest.csv")) > 0 Then suggested = "C:\PlanKit\Conformance\inputs"
    End If
    Dim folder As String
    folder = InputBox("Folder that holds manifest.csv and the case files (the Conformance\inputs folder):", _
                      "PlanEngine conformance, macro " & MacroVersion, suggested)
    If Len(folder) = 0 Then Exit Sub
    If Right$(folder, 1) <> "\" Then folder = folder & "\"
    If Len(Dir$(folder & "manifest.csv")) = 0 Then
        MsgBox "manifest.csv was not found in " & folder, vbExclamation, "PlanEngine conformance"
        Exit Sub
    End If

    Dim onlyCase As String
    onlyCase = Trim$(InputBox("To run some cases only, type their names separated by commas " & _
                              "(for example K-005,K-011); for a group, type its letter and * (for example Y*). " & _
                              "Leave it blank to run every case except the interactive Y cases.", _
                              "PlanEngine conformance", ""))

    Dim outDir As String
    outDir = Left$(folder, Len(folder) - 1)
    outDir = Left$(outDir, InStrRev(outDir, "\")) & "project\"
    If Len(Dir$(outDir, vbDirectory)) = 0 Then MkDir outDir

    Dim logFile As Integer
    logFile = FreeFile
    ' Each run adds to the log, so a re-run of some cases keeps the earlier lines.
    Open outDir & "run-log.txt" For Append As #logFile
    Print #logFile, "PlanEngine conformance run, " & Format$(Now, "yyyy-mm-dd hh:nn:ss")
    Print #logFile, "Microsoft Project version " & Application.Version
    Print #logFile, "Macro version " & MacroVersion
    Print #logFile, "Inputs: " & folder

    Dim lines() As String
    lines = ReadLines(folder & "manifest.csv")

    Dim i As Long, j As Long, caseName As String, passed As Long, failed As Long
    Application.DisplayAlerts = False
    ProbeCostResource outDir, logFile
    i = 1 ' line 0 is the header
    Do While i <= UBound(lines)
        caseName = FieldAt(lines(i), 0)
        j = i
        Do While j + 1 <= UBound(lines)
            If FieldAt(lines(j + 1), 0) <> caseName Then Exit Do
            j = j + 1
        Loop
        If Len(caseName) > 0 Then
            If Wanted(caseName, onlyCase, FieldAt(lines(i), 1)) Then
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
           "Results and run-log.txt are in " & outDir, vbInformation, "PlanEngine conformance"
End Sub

Private Function RunCase(folder As String, outDir As String, caseName As String, lines() As String, _
                         first As Long, last As Long, logFile As Integer) As Boolean
    Dim stage As String, k As Long, action As String, notes As String
    Dim problem As String, occurrences As String
    On Error GoTo Failed

    stage = "open"
    If Not FileOpenEx(Name:=folder & caseName & ".xml", FormatID:="MSProject.xml", _
                      DoNotLoadFromEnterprise:=True) Then
        Err.Raise vbObjectError + 1, , "Project did not open the file"
    End If

    stage = "put back values the import changed"
    Dim repaired As String
    repaired = RepairImport(folder & caseName & ".xml")
    If Len(repaired) > 0 Then notes = "; " & repaired

    For k = first To last
        action = FieldAt(lines(k), 1)
        stage = action & " " & FieldAt(lines(k), 2)
        Select Case action
            Case "open", ""
                ' Nothing to do.
            Case "percent"
                If FieldAt(lines(k), 4) = "reject" Then
                    If Not PercentRefused(FindTask(FieldAt(lines(k), 2)), CLng(FieldAt(lines(k), 3))) Then
                        Err.Raise vbObjectError + 7, , "Project accepted an edit the case expects it to refuse"
                    End If
                    notes = notes & "; " & stage & " " & FieldAt(lines(k), 3) & "% refused, as expected"
                Else
                    FindTask(FieldAt(lines(k), 2)).PercentComplete = CLng(FieldAt(lines(k), 3))
                End If
            Case "duration"
                FindTask(FieldAt(lines(k), 2)).Duration = CLng(FieldAt(lines(k), 3))
            Case "assign"
                FindTask(FieldAt(lines(k), 2)).Assignments.Add ResourceID:=FindResource(FieldAt(lines(k), 3)).ID
            Case "level"
                LevelingOptions Automatic:=False, DelayInSlack:=(FieldAt(lines(k), 3) = "1"), _
                                AutoClearLeveling:=True, Order:=LevelOrder(FieldAt(lines(k), 2)), _
                                LevelEntireProject:=True, _
                                LevelIndividualAssignments:=(Mid$(FieldAt(lines(k), 4) & "00", 2, 1) = "1"), _
                                LevelingCanSplit:=(Left$(FieldAt(lines(k), 4), 1) = "1"), LevelProposedBookings:=True
                LevelNow All:=True
            Case "baseline"
                ' PjSaveBaselineTo: pjIntoBaseline is 0, pjIntoBaseline1 to 10 are 11 to 20.
                If CLng(FieldAt(lines(k), 2)) = 0 Then
                    BaselineSave All:=True, Into:=0
                Else
                    BaselineSave All:=True, Into:=10 + CLng(FieldAt(lines(k), 2))
                End If
            Case "statusdate"
                ActiveProject.StatusDate = IsoDate(FieldAt(lines(k), 2))
            Case "lag"
                FindLink(FieldAt(lines(k), 2), FieldAt(lines(k), 3)).Lag = FieldAt(lines(k), 4)
            Case "overtime"
                FindAssignment(FieldAt(lines(k), 2), FieldAt(lines(k), 3)).OvertimeWork = CLng(FieldAt(lines(k), 4))
            Case "split"
                FindTask(FieldAt(lines(k), 2)).Split IsoDate(FieldAt(lines(k), 3)), IsoDate(FieldAt(lines(k), 4))
            Case "link"
                FindTask(FieldAt(lines(k), 2)).TaskDependencies.Add From:=FindTask(FieldAt(lines(k), 3)), Type:=1
            Case "consolidate"
                Consolidate folder, outDir, FieldAt(lines(k), 2), FieldAt(lines(k), 3)
            Case "recurring"
                MsgBox "Case " & caseName & ". Press OK here, then fill in Project's Recurring Task " & _
                       "Information dialog exactly like this and press OK there:" & vbCrLf & vbCrLf & _
                       RecurringSteps(FieldAt(lines(k), 2), FieldAt(lines(k), 3), FieldAt(lines(k), 4)) & vbCrLf & _
                       "If Project says some occurrences fall on nonworking time, press Yes (move them)." & vbCrLf & _
                       "The macro checks the task Project made and does not save a result that differs.", _
                       vbInformation, "PlanEngine conformance, macro " & MacroVersion
                SelectRow Row:=ActiveProject.Tasks.Count + 1, RowRelative:=False
                If Not InsertRecurring(problem) Then
                    Err.Raise vbObjectError + 6, , "Project made no recurring task (" & problem & "); run " & caseName & " again"
                End If
                problem = RecurringMismatch(FieldAt(lines(k), 2), CLng(FieldAt(lines(k), 3)), FieldAt(lines(k), 4), occurrences)
                If Len(problem) > 0 Then
                    Err.Raise vbObjectError + 7, , "the dialog was filled in differently (" & problem & "); not saved, run " & caseName & " again"
                End If
                notes = notes & "; occurrences " & occurrences
            Case Else
                Err.Raise vbObjectError + 2, , "Unknown action: " & action
        End Select
    Next k

    stage = "enter physical % complete again"
    Dim physical As String
    physical = ReenterPhysical(folder & caseName & ".xml")
    If Len(physical) > 0 Then notes = notes & "; " & physical

    stage = "calculate"
    CalculateProject
    stage = "save as XML"
    FileSaveAs Name:=outDir & caseName & ".xml", FormatID:="MSProject.xml"
    stage = "save as .mpp"
    FileSaveAs Name:=outDir & caseName & ".mpp", FormatID:="MSProject.mpp"
    FileCloseEx Save:=pjDoNotSave
    If Len(notes) > 0 Then
        Print #logFile, caseName & vbTab & "saved" & vbTab & Mid$(notes, 3)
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

' Project's XML import changes values the file sets (docs/CONFORMANCE.md, 3.5,
' 3.7 and 3.8). Run 1 opened 651 tasks at 0 days. Run 2 also opened tasks whose
' only resource is a material at 1 hour, fixed-duration tasks at 1 day with
' their units raised to match, summary constraints dropped and other
' constraints rewritten. A task whose only resource is a cost resource opens at
' 0 days with the amount at $0 and keeps 0 days even when the case sets a
' duration (run 2b, R-001 and R-005); on a fixed-duration task the cost
' assignment opens as work (R-019). The cause was the input's Type 2, which
' Project's schema does not have (run 2c); inputs now say Type 1 with
' IsCostResource. Before the case's edits, this puts back each value the input
' file sets, the way a person would in Project: cost assignments are removed,
' cost resources made cost resources, units, durations and constraints put
' back, then each cost assignment is added again with its amount.
' A duration is put back only where the import changed it: on a task nobody
' works on, or a fixed-duration task. On a fixed-units or fixed-work task with
' people Project works the duration out from their work and calendars, which is
' the calculation under test (run 2b, R-014).
' Returns what it put back, for the log; a value Project will not take is
' logged and left as Project has it.
Private Function RepairImport(path As String) As String
    Dim doc As Object, node As Object, dateNode As Object, fmtNode As Object, person As Object
    Dim t As Task, a As Assignment, r As Resource, refused As String, ok As Boolean, needed As Boolean
    Dim units As Long, costs As Long, durations As Long, constraints As Long, types As Long, opened As String
    Dim taskUID As Long, resourceUID As Long, value As Double, stored As Double, fmt As Long, kind As Long

    Set doc = CreateObject("MSXML2.DOMDocument.6.0")
    doc.async = False
    doc.validateOnParse = False
    doc.setProperty "SelectionLanguage", "XPath"
    doc.setProperty "SelectionNamespaces", "xmlns:p='http://schemas.microsoft.com/project'"
    If Not doc.Load(path) Then
        Err.Raise vbObjectError + 5, , "Could not read " & path & ": " & doc.parseError.reason
    End If
    Dim fromFinish As Boolean
    fromFinish = (doc.SelectNodes("/p:Project[p:ScheduleFromStart='0']").Length > 0)

    ' Cost resources; tasks with a contoured assignment (Project stretches those
    ' on purpose, run 2 family C); tasks people work on; fixed-duration tasks.
    Dim costResources As String, contoured As String, worked As String, fixedDuration As String
    For Each node In doc.SelectNodes("/p:Project/p:Resources/p:Resource[p:IsCostResource='1' or p:Type='2']")
        costResources = costResources & "|" & node.SelectSingleNode("p:UID").Text & "|"
    Next node
    For Each node In doc.SelectNodes("/p:Project/p:Assignments/p:Assignment[p:WorkContour and p:WorkContour!='0']")
        contoured = contoured & "|" & node.SelectSingleNode("p:TaskUID").Text & "|"
    Next node
    For Each node In doc.SelectNodes("/p:Project/p:Resources/p:Resource[p:Type='1' and not(p:IsCostResource='1')]")
        For Each person In doc.SelectNodes("/p:Project/p:Assignments/p:Assignment[p:ResourceUID='" & _
                                           node.SelectSingleNode("p:UID").Text & "']")
            worked = worked & "|" & person.SelectSingleNode("p:TaskUID").Text & "|"
        Next person
    Next node
    For Each node In doc.SelectNodes("/p:Project/p:Tasks/p:Task[p:Type='1']")
        fixedDuration = fixedDuration & "|" & node.SelectSingleNode("p:UID").Text & "|"
    Next node

    ' 1. Remove cost assignments; they are added again in step 4.
    For Each node In doc.SelectNodes("/p:Project/p:Assignments/p:Assignment")
        resourceUID = CLng(node.SelectSingleNode("p:ResourceUID").Text)
        If InStr(costResources, "|" & resourceUID & "|") > 0 Then
            Set a = AssignmentByUID(CLng(node.SelectSingleNode("p:TaskUID").Text), resourceUID)
            If Not a Is Nothing Then
                On Error Resume Next
                a.Delete
                If Err.Number <> 0 Then
                    refused = refused & "; " & a.TaskName & " cost assignment not removed: " & Err.Description
                    Err.Clear
                End If
                On Error GoTo 0
            End If
        End If
    Next node

    ' 1b. Make each cost resource a cost resource. Inputs before run 2f wrote Travel
    ' as Type 1 and Project opened it as a work resource; run 2e showed that setting
    ' its type then did not take (PROJECT-BATCH "Run 2f"). Run 2f inputs use Project's
    ' own encoding (Type 0 with IsCostResource 1), which Project opens as cost: such a
    ' resource is left alone. The log says which type Project opened it as (0 work,
    ' 1 material, 2 cost) and whether a change took.
    For Each node In doc.SelectNodes("/p:Project/p:Resources/p:Resource[p:IsCostResource='1' or p:Type='2']")
        Set r = ResourceByUID(CLng(node.SelectSingleNode("p:UID").Text))
        If Not r Is Nothing Then
            opened = opened & "; " & r.Name & " opened as resource type " & r.Type
            If r.Type <> ResourceTypeCost Then
                If PutBack(r, "Type", ResourceTypeCost, r.Name & " resource type", refused) Then
                    If r.Type = ResourceTypeCost Then
                        types = types + 1
                    Else
                        refused = refused & "; " & r.Name & " resource type did not change (still " & r.Type & ")"
                    End If
                End If
            End If
        End If
    Next node

    ' 2. Assignment units (work and material resources).
    For Each node In doc.SelectNodes("/p:Project/p:Assignments/p:Assignment")
        taskUID = CLng(node.SelectSingleNode("p:TaskUID").Text)
        resourceUID = CLng(node.SelectSingleNode("p:ResourceUID").Text)
        If InStr(costResources, "|" & resourceUID & "|") = 0 Then
            Set a = AssignmentByUID(taskUID, resourceUID)
            If a Is Nothing Then
                refused = refused & "; no assignment of resource " & resourceUID & " to task " & taskUID
            ElseIf Not node.SelectSingleNode("p:Units") Is Nothing Then
                value = Val(node.SelectSingleNode("p:Units").Text)
                If Abs(a.Units - value) > 0.000001 Then
                    If PutBack(a, "Units", value, a.TaskName & " units", refused) Then units = units + 1
                End If
            End If
        End If
    Next node

    ' 3. Durations of leaf tasks nobody works on, and of fixed-duration tasks.
    For Each node In doc.SelectNodes("/p:Project/p:Tasks/p:Task[p:Duration]")
        Set t = TaskByUID(CLng(node.SelectSingleNode("p:UID").Text))
        If Not t Is Nothing Then
            If Not t.Summary And InStr(contoured, "|" & t.UniqueID & "|") = 0 And _
               (InStr(worked, "|" & t.UniqueID & "|") = 0 Or InStr(fixedDuration, "|" & t.UniqueID & "|") > 0) Then
                stored = XsdMinutes(node.SelectSingleNode("p:Duration").Text)
                fmt = 7
                Set fmtNode = node.SelectSingleNode("p:DurationFormat")
                If Not fmtNode Is Nothing Then fmt = CLng(fmtNode.Text)
                If Abs(t.Duration - stored) > 0.5 Then
                    If ElapsedMinutes(fmt) > 0 Then
                        ok = PutBackField(t, pjTaskDuration, Trim$(Str$(stored / ElapsedMinutes(fmt))) & " " & _
                                          ElapsedLabel(fmt), refused)
                    Else
                        ok = PutBack(t, "Duration", CLng(stored), t.Name & " duration", refused)
                    End If
                    If ok Then
                        If stored > 0 Then t.Milestone = False
                        durations = durations + 1
                    End If
                End If
            End If
        End If
    Next node

    ' 4. Cost assignments, added again with their amounts.
    For Each node In doc.SelectNodes("/p:Project/p:Assignments/p:Assignment")
        taskUID = CLng(node.SelectSingleNode("p:TaskUID").Text)
        resourceUID = CLng(node.SelectSingleNode("p:ResourceUID").Text)
        If InStr(costResources, "|" & resourceUID & "|") > 0 Then
            Set t = TaskByUID(taskUID)
            If AddCostAssignment(t, resourceUID, node, refused) Then costs = costs + 1
        End If
    Next node

    ' 5. Constraints, on leaf and summary tasks. In a plan scheduled from its
    ' finish Project makes summaries As Late As Possible; that is left.
    For Each node In doc.SelectNodes("/p:Project/p:Tasks/p:Task[p:ConstraintType]")
        Set t = TaskByUID(CLng(node.SelectSingleNode("p:UID").Text))
        If Not t Is Nothing Then
            kind = CLng(node.SelectSingleNode("p:ConstraintType").Text)
            Set dateNode = node.SelectSingleNode("p:ConstraintDate")
            needed = (t.ConstraintType <> kind)
            If needed And t.Summary And fromFinish And kind = 0 And t.ConstraintType = 1 Then needed = False
            If Not needed And kind > 1 And Not dateNode Is Nothing Then
                needed = (CDate(t.ConstraintDate) <> IsoDate(dateNode.Text))
            End If
            If needed Then
                ok = PutBack(t, "ConstraintType", kind, t.Name & " constraint", refused)
                If ok And kind > 1 And Not dateNode Is Nothing Then
                    ok = PutBack(t, "ConstraintDate", IsoDate(dateNode.Text), t.Name & " constraint date", refused)
                End If
                If ok Then constraints = constraints + 1
            End If
        End If
    Next node

    Dim result As String
    If durations > 0 Then result = result & ", durations " & durations
    If constraints > 0 Then result = result & ", constraints " & constraints
    If units > 0 Then result = result & ", units " & units
    If types > 0 Then result = result & ", cost resource types " & types
    If costs > 0 Then result = result & ", cost assignments " & costs
    If Len(result) > 0 Then result = "put back after import: " & Mid$(result, 3)
    result = result & opened & refused
    If Left$(result, 2) = "; " Then result = Mid$(result, 3)
    RepairImport = result
End Function

' What Project itself writes for a cost resource, and whether it opens its own file
' the same way. In runs 2b to 2d an input's cost resource opened with its added
' assignment as work and its amount refused (CONFORMANCE.md, 3.10). This makes a
' one-task plan with a $500 cost resource assignment, saves _probe-cost.xml,
' opens that file again, sets $600 and saves _probe-cost-reopened.xml. The log's
' "probe" line says what happened at each step. Neither file is a case: the
' checks and the answer key ignore them.
Private Sub ProbeCostResource(outDir As String, logFile As Integer)
    Dim stage As String, notes As String, isOpen As Boolean
    Dim p As Project, t As Task, r As Resource, a As Assignment
    On Error GoTo Failed

    stage = "new plan"
    Set p = Projects.Add(DisplayProjectInfo:=False)
    isOpen = True
    p.Activate
    stage = "add task"
    Set t = p.Tasks.Add("Job")
    t.Manual = False
    t.Duration = 480
    stage = "add cost resource"
    Set r = p.Resources.Add("Travel")
    r.Type = ResourceTypeCost
    stage = "assign"
    Set a = t.Assignments.Add(ResourceID:=r.ID)
    notes = "made as type " & r.Type & ", work " & a.Work
    stage = "set $500"
    a.Cost = 500
    notes = notes & ", cost " & a.Cost
    stage = "save _probe-cost.xml"
    FileSaveAs Name:=outDir & "_probe-cost.xml", FormatID:="MSProject.xml"
    FileCloseEx Save:=pjDoNotSave
    isOpen = False

    stage = "open _probe-cost.xml again"
    If Not FileOpenEx(Name:=outDir & "_probe-cost.xml", FormatID:="MSProject.xml", _
                      DoNotLoadFromEnterprise:=True) Then
        Err.Raise vbObjectError + 1, , "Project did not open the file"
    End If
    isOpen = True
    Set t = ActiveProject.Tasks(1)
    Set r = ActiveProject.Resources(1)
    Set a = t.Assignments(1)
    notes = notes & "; opened again as type " & r.Type & ", work " & a.Work & ", cost " & a.Cost
    stage = "set $600"
    a.Cost = 600
    notes = notes & ", set to " & a.Cost
    stage = "save _probe-cost-reopened.xml"
    FileSaveAs Name:=outDir & "_probe-cost-reopened.xml", FormatID:="MSProject.xml"
    FileCloseEx Save:=pjDoNotSave
    isOpen = False
    Print #logFile, "probe" & vbTab & "cost resource: " & notes
    Exit Sub

Failed:
    Print #logFile, "probe" & vbTab & "cost resource stopped at " & stage & ": " & Err.Description & _
                    IIf(Len(notes) > 0, " (" & notes & ")", "")
    Resume CloseUp
CloseUp:
    On Error Resume Next
    If isOpen Then FileCloseEx Save:=pjDoNotSave
End Sub

' Run 2 saved BCWP 0 on every task measured by physical % complete, even at 60%
' (E-004, E-014), while the field itself kept 60. A value read from the file may
' not reach Project's earned value calculation, so after the case's edits each
' physical % complete the file sets is typed again, the way a person enters it:
' cleared, then set. Returns what it entered, for the log.
Private Function ReenterPhysical(path As String) As String
    Dim doc As Object, node As Object, t As Task, value As Long, entered As Long, refused As String
    Set doc = CreateObject("MSXML2.DOMDocument.6.0")
    doc.async = False
    doc.validateOnParse = False
    doc.setProperty "SelectionLanguage", "XPath"
    doc.setProperty "SelectionNamespaces", "xmlns:p='http://schemas.microsoft.com/project'"
    If Not doc.Load(path) Then Exit Function
    For Each node In doc.SelectNodes("/p:Project/p:Tasks/p:Task[p:PhysicalPercentComplete and p:PhysicalPercentComplete!='0']")
        Set t = TaskByUID(CLng(node.SelectSingleNode("p:UID").Text))
        If Not t Is Nothing Then
            value = CLng(node.SelectSingleNode("p:PhysicalPercentComplete").Text)
            If PutBack(t, "PhysicalPercentComplete", 0, t.Name & " physical % complete", refused) Then
                If PutBack(t, "PhysicalPercentComplete", value, t.Name & " physical % complete", refused) Then
                    entered = entered + 1
                End If
            End If
        End If
    Next node
    If entered > 0 Then ReenterPhysical = "physical % complete entered again " & entered
    ReenterPhysical = ReenterPhysical & refused
    If Left$(ReenterPhysical, 2) = "; " Then ReenterPhysical = Mid$(ReenterPhysical, 3)
End Function

' Sets a property; if Project refuses, notes why and returns False.
Private Function PutBack(target As Object, propertyName As String, ByVal value As Variant, label As String, _
                         refused As String) As Boolean
    On Error Resume Next
    CallByName target, propertyName, VbLet, value
    If Err.Number <> 0 Then
        refused = refused & "; " & label & " not put back: " & Err.Description
        Err.Clear
    Else
        PutBack = True
    End If
End Function

Private Function PutBackField(t As Task, field As Long, text As String, refused As String) As Boolean
    On Error Resume Next
    t.SetField field, text
    If Err.Number <> 0 Then
        refused = refused & "; " & t.Name & " duration not put back: " & Err.Description
        Err.Clear
    Else
        PutBackField = True
    End If
End Function

' Adds a cost resource to a task again and gives it the file's amount (in cents).
Private Function AddCostAssignment(t As Task, resourceUID As Long, node As Object, refused As String) As Boolean
    Dim r As Resource, a As Assignment
    If t Is Nothing Then Exit Function
    Set r = ResourceByUID(resourceUID)
    If r Is Nothing Then
        refused = refused & "; no resource " & resourceUID
        Exit Function
    End If
    On Error Resume Next
    Set a = t.Assignments.Add(ResourceID:=r.ID)
    If Err.Number <> 0 Then
        refused = refused & "; " & t.Name & " cost assignment not added: " & Err.Description
        Err.Clear
        Exit Function
    End If
    On Error GoTo 0
    If a.Work > 0 Then refused = refused & "; " & t.Name & " " & r.Name & " assignment added with work " & a.Work & " min"
    If Not node.SelectSingleNode("p:Cost") Is Nothing Then
        AddCostAssignment = PutBack(a, "Cost", Val(node.SelectSingleNode("p:Cost").Text) / 100, _
                                     t.Name & " cost (resource type " & r.Type & ")", refused)
    Else
        AddCostAssignment = True
    End If
End Function

Private Function ResourceByUID(resourceUID As Long) As Resource
    Dim r As Resource
    For Each r In ActiveProject.Resources
        If Not r Is Nothing Then
            If r.UniqueID = resourceUID Then
                Set ResourceByUID = r
                Exit Function
            End If
        End If
    Next r
End Function

Private Function AssignmentByUID(taskUID As Long, resourceUID As Long) As Assignment
    Dim t As Task, a As Assignment
    Set t = TaskByUID(taskUID)
    If t Is Nothing Then Exit Function
    For Each a In t.Assignments
        If a.ResourceUniqueID = resourceUID Then
            Set AssignmentByUID = a
            Exit Function
        End If
    Next a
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

' The Recurring Task Information dialog, field by field, for a manifest pattern:
' daily/2/count=5, weekly/1/Mon+Wed/count=6, weekly/1/Fri/until=2026-04-03,
' monthly/1/day=15/count=4 or monthly/1/first=Mon/count=3 (generate.py, RECURRING).
' Run 2f's Y-001 and Y-002 came back with other names, 1 occurrence and Project's
' default 1-day duration, so each field is spelt out.
Private Function RecurringSteps(taskName As String, minutes As String, pattern As String) As String
    Dim parts() As String, s As String, every As String, endText As String, bits() As String
    parts = Split(pattern, "/")
    every = parts(1)
    endText = parts(UBound(parts))
    s = "1. Task Name:  " & taskName & vbCrLf
    s = s & "2. Duration:  " & CStr(CLng(minutes) \ 60) & "h" & vbCrLf
    s = s & "3. Recurrence pattern:  "
    Select Case parts(0)
        Case "daily"
            s = s & "Daily" & vbCrLf & "      Every " & every & " days  (days, not workdays)" & vbCrLf
        Case "weekly"
            s = s & "Weekly" & vbCrLf & "      Recur every " & every & " week(s) on:  " & DayNames(parts(2)) & _
                "  (untick every other day)" & vbCrLf
        Case "monthly"
            bits = Split(parts(2), "=")
            If bits(0) = "day" Then
                s = s & "Monthly" & vbCrLf & "      Day " & bits(1) & " of every " & every & " month(s)" & vbCrLf
            Else
                s = s & "Monthly" & vbCrLf & "      The " & StrConv(bits(0), vbProperCase) & " " & DayNames(bits(1)) & _
                    " of every " & every & " month(s)" & vbCrLf
            End If
    End Select
    s = s & "4. Range of recurrence:  Start  " & Format$(DateValue(ActiveProject.ProjectStart), "dddd d mmmm yyyy") & vbCrLf
    If Left$(endText, 6) = "count=" Then
        s = s & "      End after:  " & Mid$(endText, 7) & " occurrences" & vbCrLf
    Else
        bits = Split(Mid$(endText, 7), "-")
        s = s & "      End by:  " & Format$(DateSerial(CLng(bits(0)), CLng(bits(1)), CLng(bits(2))), "dddd d mmmm yyyy") & vbCrLf
    End If
    s = s & "5. Calendar:  leave as None; leave 'Scheduling ignores resource calendars' unticked" & vbCrLf
    RecurringSteps = s
End Function

' Mon+Wed as "Monday and Wednesday".
Private Function DayNames(days As String) As String
    Dim item As Variant, s As String, names() As String, n As Long
    names = Split(days, "+")
    For n = 0 To UBound(names)
        Select Case names(n)
            Case "Mon": item = "Monday"
            Case "Tue": item = "Tuesday"
            Case "Wed": item = "Wednesday"
            Case "Thu": item = "Thursday"
            Case "Fri": item = "Friday"
            Case "Sat": item = "Saturday"
            Case Else: item = "Sunday"
        End Select
        If n = 0 Then
            s = item
        ElseIf n = UBound(names) Then
            s = s & " and " & item
        Else
            s = s & ", " & item
        End If
    Next n
    DayNames = s
End Function

' Opens Project's Recurring Task Information dialog. False, with the reason, when
' no task was made: Project 16 raises "An unexpected error occurred with the
' method" when the dialog or its nonworking-time question is cancelled (run 2f).
Private Function InsertRecurring(problem As String) As Boolean
    On Error Resume Next
    InsertRecurring = RecurringTaskInsert
    If Err.Number <> 0 Then
        problem = Err.Description & " - usually Cancel was pressed"
        InsertRecurring = False
    ElseIf Not InsertRecurring Then
        problem = "the dialog was cancelled"
    End If
    Err.Clear
End Function

' Compares the recurring task Project made (the last recurring summary) with the
' case. Returns what differs, or "" when it matches; `occurrences` gets the
' occurrence dates for the log.
Private Function RecurringMismatch(taskName As String, minutes As Long, pattern As String, _
                                   occurrences As String) As String
    Dim t As Task, series As Task, child As Task, s As String, endText As String, wanted As Long
    For Each t In ActiveProject.Tasks
        If Not t Is Nothing Then
            If t.Recurring And t.Summary Then Set series = t
        End If
    Next t
    If series Is Nothing Then
        RecurringMismatch = "no recurring task found"
        Exit Function
    End If
    If series.Name <> taskName Then s = s & "; name '" & series.Name & "', the case says '" & taskName & "'"
    occurrences = ""
    For Each child In series.OutlineChildren
        If CLng(child.Duration) <> minutes Then
            s = s & "; " & child.Name & " lasts " & CLng(child.Duration) & " minutes, the case says " & minutes
            Exit For
        End If
    Next child
    For Each child In series.OutlineChildren
        occurrences = occurrences & IIf(Len(occurrences) > 0, ", ", "") & Format$(child.Start, "yyyy-mm-dd hh:nn")
    Next child
    endText = Mid$(pattern, InStrRev(pattern, "/") + 1)
    If Left$(endText, 6) = "count=" Then
        wanted = CLng(Mid$(endText, 7))
        If series.OutlineChildren.Count <> wanted Then
            s = s & "; " & series.OutlineChildren.Count & " occurrences, the case says " & wanted & _
                " (press Yes when Project asks about nonworking time)"
        End If
    End If
    If Len(s) > 0 Then s = Mid$(s, 3)
    RecurringMismatch = s
End Function

' Whether to run a case: every case except the interactive ones when no case is
' given, one case by name, or a group such as Y*.
Private Function Wanted(caseName As String, onlyCase As String, firstAction As String) As Boolean
    If Len(onlyCase) = 0 Then
        Wanted = (firstAction <> "recurring")
        Exit Function
    End If
    Dim item As Variant, pattern As String
    For Each item In Split(Replace(onlyCase, " ", ","), ",")
        pattern = Trim$(CStr(item))
        If Len(pattern) = 0 Then
            ' An empty entry between two commas.
        ElseIf Right$(pattern, 1) = "*" Then
            If StrComp(Left$(caseName, Len(pattern) - 1), Left$(pattern, Len(pattern) - 1), vbTextCompare) = 0 Then Wanted = True
        ElseIf StrComp(caseName, pattern, vbTextCompare) = 0 Then
            Wanted = True
        End If
    Next item
End Function

' True when Project refuses to set the task's % complete. Project 16 refuses it
' on an inactive task with "The argument value is not valid" (run 2).
Private Function PercentRefused(t As Task, value As Long) As Boolean
    On Error Resume Next
    t.PercentComplete = value
    PercentRefused = (Err.Number <> 0)
    Err.Clear
End Function

' A date and time written as yyyy-mm-ddThh:nn:ss.
Private Function IsoDate(text As String) As Date
    IsoDate = DateSerial(CInt(Mid$(text, 1, 4)), CInt(Mid$(text, 6, 2)), CInt(Mid$(text, 9, 2))) + _
              TimeSerial(CInt(Mid$(text, 12, 2)), CInt(Mid$(text, 15, 2)), 0)
End Function

Private Function FindLink(successor As String, predecessor As String) As TaskDependency
    Dim d As TaskDependency
    For Each d In FindTask(successor).TaskDependencies
        If d.From.Name = predecessor And d.To.Name = successor Then
            Set FindLink = d
            Exit Function
        End If
    Next d
    Err.Raise vbObjectError + 7, , "No link from " & predecessor & " to " & successor
End Function

Private Function FindAssignment(taskName As String, resourceName As String) As Assignment
    Dim a As Assignment
    For Each a In FindTask(taskName).Assignments
        If a.ResourceName = resourceName Then
            Set FindAssignment = a
            Exit Function
        End If
    Next a
    Err.Raise vbObjectError + 8, , "No assignment of " & resourceName & " to " & taskName
End Function

' Saves each plan to insert as .mpp (after the same duration repair), then
' inserts copies of both after the last task of the open plan.
Private Sub Consolidate(folder As String, outDir As String, planA As String, planB As String)
    Dim master As String, part As Variant, names As String
    master = ActiveProject.Name
    For Each part In Array(planA, planB)
        If Not FileOpenEx(Name:=folder & part & ".xml", FormatID:="MSProject.xml", DoNotLoadFromEnterprise:=True) Then
            Err.Raise vbObjectError + 9, , "Project did not open " & part
        End If
        RepairImport folder & part & ".xml"
        FileSaveAs Name:=outDir & part & ".mpp", FormatID:="MSProject.mpp"
        FileCloseEx Save:=pjDoNotSave
        If Len(names) > 0 Then names = names & ListSeparator
        names = names & outDir & part & ".mpp"
    Next part
    Projects(master).Activate
    SelectRow Row:=ActiveProject.Tasks.Count + 1, RowRelative:=False
    If Not ConsolidateProjects(Filenames:=names, NewWindow:=False, AttachToSources:=False, HideSubtasks:=False) Then
        Err.Raise vbObjectError + 10, , "Project did not insert the plans"
    End If
End Sub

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
