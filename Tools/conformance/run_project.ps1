# PlanEngine: Microsoft Project XML plans in Swift
# Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.
#
# Runs the conformance cases in Microsoft Project without anybody at the keyboard
# (docs/PROJECT-BATCH.md). It does what PlanEngineConformance.bas does, from outside
# Project, so that a plan Project hangs on (run 3, H-012: LevelNow never came back)
# is stopped after -Stall seconds, logged, and the rest go on in a fresh Project.
# After any failure Project is started again too: the three plans that followed the
# hang in run 3 were saved with no work on their tasks.
#
#   powershell -ExecutionPolicy Bypass -File run_project.ps1 -Inputs C:\...\inputs -Results C:\...\project
#
#   -Cases   names separated by commas, * allowed (H-0*,G-001). Blank: every case
#            except the interactive recurring ones.
#   -Except  names to leave out, written the same way.
#   -Again   also run cases that already have a result. Without it a second run
#            picks up where the last one stopped.
#   -Stall   seconds without progress before Project is stopped (120).
#
# In the results folder: <case>.xml and <case>.mpp, run-log.txt; in "opened" each plan as
# Project had it once its import was repaired, before the case's edits, so what is still
# different from the input can be seen and allowed for; in "before" each levelled plan as
# it stood just before levelling. Inputs are never changed.
# Close Project first: the script won't touch an instance it did not start.

param(
    [Parameter(Mandatory = $true)][string]$Inputs,
    [Parameter(Mandatory = $true)][string]$Results,
    [string]$Cases = '',
    [string]$Except = '',
    [int]$Stall = 120,
    [switch]$Again,
    [switch]$Worker
)

$ErrorActionPreference = 'Stop'
$RunnerVersion = '3f'
$Invariant = [Globalization.CultureInfo]::InvariantCulture
$Log = Join-Path $Results 'run-log.txt'
$Queue = Join-Path $Results '_queue.txt'
$Finished = Join-Path $Results '_finished.txt'
$Progress = Join-Path $Results '_progress.txt'

function Write-Log([string]$line) { [IO.File]::AppendAllText($Log, $line + "`r`n") }

# case -> its manifest lines, in order. The first five fields never hold commas.
function Read-Manifest {
    $cases = New-Object Collections.Specialized.OrderedDictionary
    foreach ($line in [IO.File]::ReadAllLines((Join-Path $Inputs 'manifest.csv')) | Select-Object -Skip 1) {
        if (-not $line.Trim()) { continue }
        $f = @($line.Split([char[]]',', 6) | ForEach-Object { $_.Trim() })
        while ($f.Count -lt 5) { $f += '' }
        if (-not $f[0]) { continue }
        if (-not $cases.Contains($f[0])) { $cases.Add($f[0], (New-Object Collections.ArrayList)) }
        [void]$cases[$f[0]].Add($f)
    }
    return $cases
}

# ------------------------------------------------------------------ supervisor

function Invoke-Supervisor {
    if (Get-Process WINPROJ -ErrorAction SilentlyContinue) { throw 'Close Microsoft Project first.' }
    New-Item -ItemType Directory -Force $Results | Out-Null
    $manifest = Read-Manifest
    $patterns = @($Cases.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $without = @($Except.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $todo = @(foreach ($name in $manifest.Keys) {
        if ($without | Where-Object { $name -like $_ }) { continue }
        if ($patterns.Count) { if (-not ($patterns | Where-Object { $name -like $_ })) { continue } }
        if ($manifest[$name][0][1] -eq 'recurring') { continue }
        if (-not $Again -and (Test-Path (Join-Path $Results "$name.xml")) -and (Test-Path (Join-Path $Results "$name.mpp"))) { continue }
        $name
    })
    Write-Log ("PlanEngine conformance run, " + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
    Write-Log "Runner version $RunnerVersion"
    Write-Log "Inputs: $Inputs"
    Write-Log "Cases to run: $($todo.Count)"
    Remove-Item $Finished -ErrorAction SilentlyContinue
    $stalled = @()
    while ($todo.Count) {
        [IO.File]::WriteAllLines($Queue, [string[]]$todo)
        [IO.File]::WriteAllText($Progress, "||start|0")
        $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Worker -Inputs `"$Inputs`" -Results `"$Results`""
        $child = Start-Process powershell.exe -ArgumentList $arguments -PassThru -WindowStyle Hidden
        $current = ''; $stage = 'start'; $project = 0; $isStalled = $false
        while (-not $child.HasExited) {
            Start-Sleep -Milliseconds 500
            try {
                $text = [IO.File]::ReadAllText($Progress).Split('|')
                $current = $text[0]; $stage = $text[2]; $project = [int]$text[3]
            } catch { }
            $quiet = ((Get-Date) - (Get-Item $Progress).LastWriteTime).TotalSeconds
            # Starting Project takes a few seconds whatever -Stall says.
            $limit = if ($current) { $Stall } else { [Math]::Max($Stall, 60) }
            if ($quiet -gt $limit) {
                $isStalled = $true
                Write-Log "$current`tSTALLED at $stage after $([int]$quiet) seconds; Project stopped"
                $stalled += $current
                Stop-Process -Id $child.Id -Force -ErrorAction SilentlyContinue
                break
            }
        }
        if (-not $isStalled) {
            # What the worker wrote last, which the loop may have missed.
            try {
                $text = [IO.File]::ReadAllText($Progress).Split('|')
                $current = $text[0]; $stage = $text[2]; $project = [int]$text[3]
            } catch { }
        }
        # Only the Project this run started. If the worker stopped before it could say which
        # that is, it is the one COM started (/automation or -Embedding) after the worker.
        if (-not $project) {
            $own = Get-CimInstance Win32_Process -Filter "Name='WINPROJ.EXE'" | Where-Object {
                $_.CreationDate -ge $child.StartTime -and $_.CommandLine -match '(?i)[-/]\s*(automation|embedding)' } | Select-Object -First 1
            if ($own) { $project = [int]$own.ProcessId }
        }
        if ($project) {
            $left = Get-Process -Id $project -ErrorAction SilentlyContinue
            if ($left -and $left.ProcessName -eq 'WINPROJ') {
                if (-not $left.WaitForExit($(if ($isStalled) { 1000 } else { 15000 }))) {
                    Stop-Process -Id $project -Force -ErrorAction SilentlyContinue
                    [void]$left.WaitForExit(10000) # or the next worker finds it still open
                }
            }
        }
        $done = @(if (Test-Path $Finished) { [IO.File]::ReadAllLines($Finished) }) + $stalled
        $rest = @($todo | Where-Object { $done -notcontains $_ })
        if ($rest.Count -eq $todo.Count) {
            # Nothing got done: don't try the same plan for ever.
            if (-not $current) { Write-Log "STOPPED: Project did not start ($stage)"; break }
            Write-Log "$current`tFAILED at ${stage}: the run stopped there"
            $rest = @($rest | Where-Object { $_ -ne $current })
        }
        $todo = $rest
        Start-Sleep -Seconds 1
    }
    $saved = @([IO.File]::ReadAllLines($Log) | Where-Object { $_ -match "`tsaved" }).Count
    Write-Log "Done: $saved saved in this log; stalled: $(if ($stalled) { $stalled -join ', ' } else { 'none' })."
    Remove-Item $Queue, $Finished, $Progress -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------- worker

$script:app = $null
$script:projectId = 0
$script:case = ''

function Set-Stage([string]$stage) {
    $script:stage = $stage
    for ($try = 0; $try -lt 5; $try++) {
        try { [IO.File]::WriteAllText($Progress, "$script:case||$($stage.Replace('|', '/'))|$script:projectId"); return } catch { Start-Sleep -Milliseconds 50 }
    }
}

# Calls a method with named arguments, as VBA does.
function Invoke-Named($target, [string]$method, [Collections.Specialized.OrderedDictionary]$named) {
    # Bare values: Project refuses a string PowerShell has wrapped, as Join-Path's are.
    $values = [object[]]@($named.Values)
    for ($i = 0; $i -lt $values.Count; $i++) { if ($null -ne $values[$i]) { $values[$i] = $values[$i].PSObject.BaseObject } }
    $names = [string[]]@($named.Keys)
    return $target.GetType().InvokeMember($method, [Reflection.BindingFlags]::InvokeMethod, $null, $target, $values, $null, $null, $names)
}

function Open-Plan([string]$path) {
    $ok = Invoke-Named $app 'FileOpenEx' ([ordered]@{ Name = $path; FormatID = 'MSProject.xml'; DoNotLoadFromEnterprise = $true })
    if (-not $ok) { throw "Project did not open $path" }
}

function Save-Plan([string]$path, [string]$format) {
    if (Test-Path $path) { Remove-Item $path }
    [void](Invoke-Named $app 'FileSaveAs' ([ordered]@{ Name = $path; FormatID = $format }))
    if (-not (Test-Path $path)) { throw "Project did not save $path" }
}

# The open plan as it stands, for looking at later.
function Save-Copy([string]$folder, [string]$name) {
    $folder = Join-Path $Results $folder
    New-Item -ItemType Directory -Force $folder | Out-Null
    [void]$app.CalculateProject()
    Save-Plan (Join-Path $folder "$name.xml") 'MSProject.xml'
}

# After LevelNow failed on H-012 the next three plans were saved with Work 0 on every task.
function Assert-Work {
    foreach ($t in $app.ActiveProject.Tasks) {
        if (-not $t -or $t.Summary -or $t.Work -gt 0) { continue }
        foreach ($a in $t.Assignments) {
            if ($a.ResourceType -eq 0 -and $a.Work -gt 0) { throw "WORK LOST: $($t.Name)" }
        }
    }
}

function Close-Plan { [void](Invoke-Named $app 'FileCloseEx' ([ordered]@{ Save = 0 })) }

function ConvertTo-Date([string]$text) { [datetime]::ParseExact($text.Substring(0, 19), 'yyyy-MM-ddTHH:mm:ss', $Invariant) }
function ConvertTo-Number([string]$text) { [double]::Parse($text, $Invariant) }
# Minutes in an XML duration such as PT80H0M0S.
function ConvertTo-Minutes([string]$text) { [Xml.XmlConvert]::ToTimeSpan($text).TotalMinutes }

function Find-Task([string]$name) {
    foreach ($t in $app.ActiveProject.Tasks) { if ($t -and $t.Name -eq $name) { return $t } }
    throw "No task named $name"
}
function Find-Resource([string]$name) {
    foreach ($r in $app.ActiveProject.Resources) { if ($r -and $r.Name -eq $name) { return $r } }
    throw "No resource named $name"
}
function Find-Assignment([string]$task, [string]$resource) {
    foreach ($a in (Find-Task $task).Assignments) { if ($a.ResourceName -eq $resource) { return $a } }
    throw "No assignment of $resource to $task"
}
function Find-Link([string]$successor, [string]$predecessor) {
    foreach ($d in (Find-Task $successor).TaskDependencies) {
        if ($d.From.Name -eq $predecessor -and $d.To.Name -eq $successor) { return $d }
    }
    throw "No link from $predecessor to $successor"
}

$ElapsedMinutes = @{ 4 = 1; 36 = 1; 6 = 60; 38 = 60; 8 = 1440; 40 = 1440; 10 = 10080; 42 = 10080; 12 = 43200; 44 = 43200 }
$ElapsedLabel = @{ 4 = 'emins'; 36 = 'emins'; 6 = 'ehrs'; 38 = 'ehrs'; 8 = 'edays'; 40 = 'edays'; 10 = 'ewks'; 42 = 'ewks'; 12 = 'emons'; 44 = 'emons' }

# Puts back what Project's XML import changes (PlanEngineConformance.bas, RepairImport,
# says what and why). New since that macro (run 3 showed both):
# - the start of a manually scheduled task with people on it, which opens at the plan's
#   start (all 10 such tasks);
# - fixed-duration tasks with people come last. Setting such a task's duration works its
#   work out from the hours its people have where it sits at that moment, so everything
#   that moves it has to be back first (H-001 Task 12, H-017 Task 6).
function Repair-Import([string]$path) {
    $doc = New-Object Xml.XmlDocument
    $doc.Load($path)
    $plan = $doc.Project
    $tasks = @{}; foreach ($t in $app.ActiveProject.Tasks) { if ($t) { $tasks[[string]$t.UniqueID] = $t } }
    $resources = @{}; foreach ($r in $app.ActiveProject.Resources) { if ($r) { $resources[[string]$r.UniqueID] = $r } }
    $taskNodes = @(if ($plan.Tasks) { $plan.Tasks.Task })
    $resourceNodes = @(if ($plan.Resources) { $plan.Resources.Resource })
    $assignmentNodes = @(if ($plan.Assignments) { $plan.Assignments.Assignment })
    $fromFinish = $plan.ScheduleFromStart -eq '0'
    $counts = [ordered]@{ durations = 0; constraints = 0; units = 0; 'cost resource types' = 0; 'cost assignments' = 0; 'manual starts' = 0; 'fixed durations' = 0 }
    $notes = New-Object Collections.ArrayList
    $refuse = { param($what) [void]$notes.Add("$what not put back: $($_.Exception.Message)") }

    $cost = @{}; $people = @{}
    foreach ($node in $resourceNodes) {
        if ($node.IsCostResource -eq '1' -or $node.Type -eq '2') { $cost[$node.UID] = $true }
        elseif ($node.Type -eq '1') { $people[$node.UID] = $true }
    }
    $worked = @{}; $contoured = @{}
    foreach ($node in $assignmentNodes) {
        if ($people[$node.ResourceUID]) { $worked[$node.TaskUID] = $true }
        if ($node.WorkContour -and $node.WorkContour -ne '0') { $contoured[$node.TaskUID] = $true }
    }
    function Get-Assignment([string]$task, [string]$resource) {
        if (-not $tasks[$task]) { return $null }
        foreach ($a in $tasks[$task].Assignments) { if ([string]$a.ResourceUniqueID -eq $resource) { return $a } }
        return $null
    }

    # 1. Remove cost assignments; they are added again in step 7.
    foreach ($node in $assignmentNodes) {
        if (-not $cost[$node.ResourceUID]) { continue }
        $a = Get-Assignment $node.TaskUID $node.ResourceUID
        if ($a) { try { [void]$a.Delete() } catch { & $refuse "task $($node.TaskUID) cost assignment" } }
    }
    foreach ($node in $resourceNodes) {
        if (-not $cost[$node.UID] -or -not $resources[$node.UID]) { continue }
        $r = $resources[$node.UID]
        [void]$notes.Add("$($r.Name) opened as resource type $($r.Type)")
        if ($r.Type -ne 2) { try { $r.Type = 2; $counts['cost resource types']++ } catch { & $refuse "$($r.Name) resource type" } }
    }

    # 2. Assignment units.
    foreach ($node in $assignmentNodes) {
        if ($cost[$node.ResourceUID] -or $node.ResourceUID -like '-*') { continue }
        $a = Get-Assignment $node.TaskUID $node.ResourceUID
        if (-not $a) { [void]$notes.Add("no assignment of resource $($node.ResourceUID) to task $($node.TaskUID)"); continue }
        if ($node.Units) {
            $value = ConvertTo-Number $node.Units
            if ([Math]::Abs($a.Units - $value) -gt 0.000001) {
                try { $a.Units = $value; $counts.units++ } catch { & $refuse "$($a.TaskName) units" }
            }
        }
    }

    # 3. Durations of leaf tasks nobody works on. Those of tasks people work on are Project's
    # to work out, apart from fixed-duration tasks (step 6).
    $durationField = $app.FieldNameToFieldConstant('Duration', 0)
    foreach ($node in $taskNodes) {
        $t = $tasks[$node.UID]
        if (-not $t -or -not $node.Duration -or $t.Summary -or $contoured[$node.UID]) { continue }
        if ($worked[$node.UID]) { continue }
        $stored = ConvertTo-Minutes $node.Duration
        $format = if ($node.DurationFormat) { [int]$node.DurationFormat } else { 7 }
        if ([Math]::Abs($t.Duration - $stored) -le 0.5) { continue }
        try {
            if ($ElapsedMinutes[$format]) {
                [void]$t.SetField($durationField, ($stored / $ElapsedMinutes[$format]).ToString($Invariant) + ' ' + $ElapsedLabel[$format])
            } else { $t.Duration = [int]$stored }
            if ($stored -gt 0) { $t.Milestone = $false }
            $counts.durations++
        } catch { & $refuse "$($t.Name) duration" }
    }

    # 4. Constraints. In a plan scheduled from its finish Project makes summaries As Late
    # As Possible; that is left.
    foreach ($node in $taskNodes) {
        $t = $tasks[$node.UID]
        if (-not $t -or -not $node.ConstraintType) { continue }
        $kind = [int]$node.ConstraintType
        $needed = $t.ConstraintType -ne $kind
        if ($needed -and $t.Summary -and $fromFinish -and $kind -eq 0 -and $t.ConstraintType -eq 1) { $needed = $false }
        $dated = $kind -gt 1 -and $node.ConstraintDate
        if (-not $needed -and $dated) { $needed = $t.ConstraintDate -isnot [datetime] -or $t.ConstraintDate -ne (ConvertTo-Date $node.ConstraintDate) }
        if (-not $needed) { continue }
        try {
            $t.ConstraintType = $kind
            if ($dated) { $t.ConstraintDate = ConvertTo-Date $node.ConstraintDate }
            $counts.constraints++
        } catch { & $refuse "$($t.Name) constraint" }
    }

    # 5. The start of manually scheduled tasks.
    foreach ($node in $taskNodes) {
        $t = $tasks[$node.UID]
        if (-not $t -or $node.Manual -ne '1' -or $t.Summary) { continue }
        $given = if ($node.ManualStart) { $node.ManualStart } else { $node.Start }
        if (-not $given) { continue }
        $start = ConvertTo-Date $given
        if ($t.Start -is [datetime] -and $t.Start -eq $start) { continue }
        try {
            $t.Start = $start
            if ($t.Start -isnot [datetime] -or $t.Start -ne $start) { throw "it is still $($t.Start)" }
            $counts['manual starts']++
        } catch { & $refuse "$($t.Name) start" }
    }

    # 6. Fixed-duration tasks with people, each worked out where it finally sits. Setting the
    # duration can move the task again, so this repeats until each stays put.
    [void]$app.CalculateProject()
    $fixed = @($taskNodes | Where-Object { $_.Type -eq '1' -and $worked[$_.UID] -and $_.Duration -and $tasks[$_.UID] -and
                                           -not $tasks[$_.UID].Summary -and -not $contoured[$_.UID] -and $_.Manual -ne '1' })
    $settled = @{}; $automatic = $app.Calculation
    for ($pass = 1; $pass -le 6 -and $settled.Count -lt $fixed.Count; $pass++) {
        $sat = @{}
        $app.Calculation = 0 # manual: nothing moves between the two edits
        try {
            foreach ($node in @($fixed | Where-Object { -not $settled[$_.UID] } | Sort-Object { $tasks[$_.UID].Start })) {
                $t = $tasks[$node.UID]
                $stored = ConvertTo-Minutes $node.Duration
                $sat[$node.UID] = $t.Start
                try {
                    if ([Math]::Abs($t.Duration - $stored) -le 0.5) { $t.Duration = $(if ($stored -eq 480) { 960 } else { 480 }) }
                    $t.Duration = [int]$stored
                    foreach ($own in $assignmentNodes) {
                        if ($own.TaskUID -ne $node.UID -or -not $people[$own.ResourceUID] -or -not $own.Units) { continue }
                        $a = Get-Assignment $own.TaskUID $own.ResourceUID
                        $value = ConvertTo-Number $own.Units
                        if ($a -and [Math]::Abs($a.Units - $value) -gt 0.000001) { $a.Units = $value }
                    }
                } catch { & $refuse "$($t.Name) fixed duration" }
            }
        } finally { $app.Calculation = $automatic }
        [void]$app.CalculateProject()
        foreach ($uid in @($sat.Keys)) {
            $stored = ConvertTo-Minutes ($fixed | Where-Object { $_.UID -eq $uid }).Duration
            if ($tasks[$uid].Start -eq $sat[$uid] -and [Math]::Abs($tasks[$uid].Duration - $stored) -le 0.5) { $settled[$uid] = $true }
        }
    }
    $counts['fixed durations'] = $settled.Count
    foreach ($node in $fixed) {
        if ($settled[$node.UID]) { continue }
        $t = $tasks[$node.UID]
        [void]$notes.Add("fixed duration not settled: $($t.Name) (start $($t.Start), duration $($t.Duration), work $($t.Work))")
    }

    # 7. Cost assignments, added again with their amounts. After step 6: setting a fixed
    # duration again rescales the cost assignments a task has (R-005, R-019).
    foreach ($node in $assignmentNodes) {
        if (-not $cost[$node.ResourceUID] -or -not $tasks[$node.TaskUID] -or -not $resources[$node.ResourceUID]) { continue }
        $t = $tasks[$node.TaskUID]
        try {
            $a = $t.Assignments.Add([Type]::Missing, $resources[$node.ResourceUID].ID)
            if ($node.Cost) { $a.Cost = (ConvertTo-Number $node.Cost) / 100 }
            $counts['cost assignments']++
        } catch { & $refuse "$($t.Name) cost assignment" }
    }

    $text = @($counts.Keys | Where-Object { $counts[$_] } | ForEach-Object { "$_ $($counts[$_])" }) -join ', '
    if ($text) { $text = "put back after import: $text" }
    return (@($text) + @($notes) | Where-Object { $_ }) -join '; '
}

# Physical % complete, cleared and typed again (the macro's ReenterPhysical says why).
function Set-PhysicalAgain([string]$path) {
    $doc = New-Object Xml.XmlDocument
    $doc.Load($path)
    $entered = 0
    foreach ($node in @(if ($doc.Project.Tasks) { $doc.Project.Tasks.Task })) {
        if (-not $node.PhysicalPercentComplete -or $node.PhysicalPercentComplete -eq '0') { continue }
        foreach ($t in $app.ActiveProject.Tasks) {
            if ($t -and [string]$t.UniqueID -eq $node.UID) {
                $t.PhysicalPercentComplete = 0
                $t.PhysicalPercentComplete = [int]$node.PhysicalPercentComplete
                $entered++
            }
        }
    }
    if ($entered) { return "physical % complete entered again $entered" }
}

function Add-Plans([string[]]$plans) {
    $master = $app.ActiveProject.Name
    $names = foreach ($part in $plans) {
        Open-Plan (Join-Path $Inputs "$part.xml")
        [void](Repair-Import (Join-Path $Inputs "$part.xml"))
        $file = Join-Path $Results "$part.mpp"
        Save-Plan $file 'MSProject.mpp'
        Close-Plan
        $file
    }
    [void]$app.Projects.Item($master).Activate()
    [void](Invoke-Named $app 'SelectRow' ([ordered]@{ Row = $app.ActiveProject.Tasks.Count + 1; RowRelative = $false }))
    $ok = Invoke-Named $app 'ConsolidateProjects' ([ordered]@{ Filenames = ($names -join $app.ListSeparator); NewWindow = $false; AttachToSources = $false; HideSubtasks = $false })
    if (-not $ok) { throw 'Project did not insert the plans' }
}

function Invoke-Action($f, [ref]$notes) {
    switch ($f[1]) {
        { $_ -in 'open', '' } { }
        'percent' {
            $t = Find-Task $f[2]
            if ($f[4] -eq 'reject') {
                $refused = $false
                try { $t.PercentComplete = [int]$f[3] } catch { $refused = $true }
                if (-not $refused) { throw 'Project accepted an edit the case expects it to refuse' }
                $notes.Value += "; percent $($f[2]) $($f[3])% refused, as expected"
            } else { $t.PercentComplete = [int]$f[3] }
        }
        'duration' { $t = Find-Task $f[2]; $t.Duration = [int]$f[3] }
        'assign' { $t = Find-Task $f[2]; [void]$t.Assignments.Add([Type]::Missing, (Find-Resource $f[3]).ID) }
        'level' {
            Save-Copy 'before' $script:case
            # The flags can be followed by a date: only levels up to that day, to see how far Project has got.
            $flags = ($f[4] -split ' ')[0] + '00'; $upTo = ($f[4] -split ' ')[1]
            $order = switch ($f[2]) { 'id' { 0 } 'standard' { 1 } default { 2 } }
            $options = [ordered]@{
                Automatic = $false; DelayInSlack = ($f[3] -eq '1'); AutoClearLeveling = $true; Order = $order
                LevelEntireProject = (-not $upTo); LevelIndividualAssignments = ($flags[1] -eq '1')
                LevelingCanSplit = ($flags[0] -eq '1'); LevelProposedBookings = $true }
            if ($upTo) {
                $options['FromDate'] = [datetime]$app.ActiveProject.ProjectStart
                $options['ToDate'] = [datetime]::ParseExact($upTo + ' 23:59', 'yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
            }
            [void](Invoke-Named $app 'LevelingOptions' $options)
            Set-Stage "level $($f[2])"
            [void](Invoke-Named $app 'LevelNow' ([ordered]@{ All = $true }))
        }
        'baseline' {
            $number = [int]$f[2]
            [void](Invoke-Named $app 'BaselineSave' ([ordered]@{ All = $true; Into = $(if ($number) { 10 + $number } else { 0 }) }))
        }
        'statusdate' { $app.ActiveProject.StatusDate = ConvertTo-Date $f[2] }
        'lag' { $d = Find-Link $f[2] $f[3]; $d.Lag = $f[4] }
        'overtime' { $a = Find-Assignment $f[2] $f[3]; $a.OvertimeWork = [int]$f[4] }
        'split' { [void](Find-Task $f[2]).Split((ConvertTo-Date $f[3]), (ConvertTo-Date $f[4])) }
        'link' { [void](Find-Task $f[2]).TaskDependencies.Add((Find-Task $f[3]), 1) }
        'consolidate' { Add-Plans @($f[2], $f[3]) }
        'manual' { $t = Find-Task $f[2]; $t.Manual = ($f[3] -eq '1') }
        'start' { $t = Find-Task $f[2]; $t.Start = ConvertTo-Date $f[3] }
        'add' { $t = $app.ActiveProject.Tasks.Add($f[2]); $t.OutlineLevel = [int]$f[3]; $t.Manual = ($f[4] -eq '1') }
        'cost' { $a = Find-Assignment $f[2] $f[3]; $a.Cost = ConvertTo-Number $f[4] }
        'calculate' { [void]$app.CalculateProject() }
        'reopen' {
            # Save as .mpp, close, open that file again. The final result still goes to <case>.mpp.
            $file = Join-Path $Results "$($script:case)-reopened.mpp"
            Save-Plan $file 'MSProject.mpp'
            Close-Plan
            if (-not (Invoke-Named $app 'FileOpenEx' ([ordered]@{ Name = $file; DoNotLoadFromEnterprise = $true }))) { throw "Project did not open $file" }
        }
        default { throw "Unknown action: $($f[1])" }
    }
}

function Invoke-Case($name, $lines) {
    $script:case = $name
    $source = Join-Path $Inputs "$name.xml"
    $notes = ''
    Set-Stage 'open'
    Open-Plan $source
    Set-Stage 'put back values the import changed'
    $repaired = Repair-Import $source
    if ($repaired) { $notes = "; $repaired" }
    Save-Copy 'opened' $name
    foreach ($f in $lines) {
        Set-Stage "$($f[1]) $($f[2])"
        Invoke-Action $f ([ref]$notes)
    }
    Set-Stage 'enter physical % complete again'
    $physical = Set-PhysicalAgain $source
    if ($physical) { $notes += "; $physical" }
    Set-Stage 'calculate'
    [void]$app.CalculateProject()
    Assert-Work
    Set-Stage 'save as XML'
    Save-Plan (Join-Path $Results "$name.xml") 'MSProject.xml'
    Set-Stage 'save as .mpp'
    Save-Plan (Join-Path $Results "$name.mpp") 'MSProject.mpp'
    Close-Plan
    Write-Log ("$name`tsaved" + $(if ($notes) { "`t" + $notes.Substring(2) }))
}

function Invoke-Worker {
    $manifest = Read-Manifest
    $existing = @(Get-Process WINPROJ -ErrorAction SilentlyContinue | ForEach-Object Id)
    if ($existing.Count) { Set-Stage 'Project was already open'; exit 4 }
    $script:app = New-Object -ComObject MSProject.Application
    $script:projectId = (Get-Process WINPROJ | Select-Object -First 1).Id
    Set-Stage 'Project started'
    $app.Visible = $true
    $app.DisplayAlerts = $false
    Write-Log "Microsoft Project version $($app.Version) build $($app.Build)"
    $code = 0
    foreach ($name in [IO.File]::ReadAllLines($Queue)) {
        try {
            Invoke-Case $name $manifest[$name]
            [IO.File]::AppendAllText($Finished, "$name`r`n")
        } catch {
            Write-Log "$name`tFAILED at $script:stage`: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
            [IO.File]::AppendAllText($Finished, "$name`r`n")
            $code = 3 # The supervisor goes on in a fresh Project.
            break
        }
    }
    $script:case = ''
    Set-Stage 'quit'
    try { [void]$app.Quit(0) } catch { }
    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($app)
    exit $code
}

if ($Worker) { Invoke-Worker } else { Invoke-Supervisor }
