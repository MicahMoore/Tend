# Self-contained tests - no Pester needed.   pwsh ./tests/Run-Tests.ps1
#
# Each test gets a fresh store in a temp folder and a fixed "today"
# (Monday 7 December 2026), so results never depend on the real date.

$ErrorActionPreference = 'Stop'
$env:TEND_TODAY = '2026-12-07'
$env:NO_COLOR = '1'
$module = Import-Module (Join-Path $PSScriptRoot '../Tend/Tend.psd1') -Force -PassThru

$script:Passed = 0
$script:Failed = New-Object System.Collections.ArrayList
$script:Current = ''

function Test([string]$Name, [scriptblock]$Body) {
    $script:Current = $Name
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('tend-test-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $root | Out-Null
    $env:TEND_HOME = $root
    try { & $Body $root; $script:Passed++; Write-Host "  ok    $Name" }
    catch {
        [void]$script:Failed.Add($Name)
        Write-Host "  FAIL  $Name" -ForegroundColor Red
        Write-Host "        $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "        $($_.ScriptStackTrace -split "`n" | Select-Object -First 2 | Out-String)".TrimEnd()
    }
    finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
}

function Equal($Actual, $Expected, [string]$What = 'value') {
    $a = ($Actual | Out-String).Trim(); $e = ($Expected | Out-String).Trim()
    if ($a -cne $e) { throw "$What`n        expected: $e`n        actual:   $a" }
}
function True($Condition, [string]$What = 'condition') { if (-not $Condition) { throw "Expected true: $What" } }

function Put([string]$Root, [string]$Rel, [string[]]$Lines) {
    $path = Join-Path $Root $Rel
    $dir = Split-Path -Parent $path
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($path, (($Lines -join "`n") + "`n"))
}
function Read([string]$Root, [string]$Rel) { return [System.IO.File]::ReadAllText((Join-Path $Root $Rel)) }
# The area folders on disk. Dot-folders (.tend, .trash) are the app's own; Windows lists them, Linux hides them.
function AreaFolders([string]$Root) { return (@(Get-ChildItem $Root -Directory -Name | Where-Object { $_ -notmatch '^\.' } | Sort-Object) -join ',') }
function Titles([string]$List) { return (@(Get-TendTask $List | ForEach-Object { $_.Title }) -join ' | ') }
# Runs a script block inside the module, to reach its private functions.
function Inside([scriptblock]$Body) { return & $module $Body @args }

Write-Host ''
Write-Host 'Dates'
Test 'natural dates resolve relative to today' {
    $cases = [ordered]@{
        'today' = '2026-12-07'; 'tomorrow' = '2026-12-08'; 'fri' = '2026-12-11'; 'monday' = '2026-12-14'
        '+3d' = '2026-12-10'; '2w' = '2026-12-21'; '1m' = '2027-01-07'; 'dec 25' = '2026-12-25'
        '25dec' = '2026-12-25'; 'dec-25' = '2026-12-25'; 'jan 3' = '2027-01-03'; 'next week' = '2026-12-14'
        '2027-02-01' = '2027-02-01'
    }
    foreach ($k in $cases.Keys) { Equal (Inside { param($x) (Resolve-TendDate $x).Date } $k) $cases[$k] "'$k'" }
    True (Inside { (Resolve-TendDate 'tonight').Evening }) 'tonight is an evening'
    True (Inside { (Resolve-TendDate 'someday').Someday }) 'someday'
    True (Inside { (Resolve-TendDate 'none').Clear }) 'none clears'
    True ($null -eq (Inside { Resolve-TendDate 'blah' })) 'nonsense is rejected'
    True ($null -eq (Inside { Resolve-TendDate '2026-02-30' })) 'impossible date is rejected'
}

Write-Host 'Markdown'
Test 'a line round-trips through parse and serialize' {
    $line = '- [ ] Draft sitemap #design #web when:2026-12-08 @evening due:2026-12-20 repeat:2w'
    Equal (Inside { param($l) ConvertTo-TendLine (ConvertFrom-TendLine $l) } $line) $line
    $done = '- [x] Kickoff call done:2026-12-01'
    Equal (Inside { param($l) ConvertTo-TendLine (ConvertFrom-TendLine $l) } $done) $done
}
Test 'only real metadata is lifted out of a title' {
    $m = Inside { ConvertFrom-TendLine '- [ ] Fix issue #12 for when:ever due:soon at 10:30 #bug' }
    Equal $m.Title 'Fix issue #12 for when:ever due:soon at 10:30'
    Equal ($m.Tags -join ',') 'bug'
    True ($null -eq $m.When -and $null -eq $m.Due) 'no dates'
}
Test 'notes, checklists, headings and prose are understood' {
    param($root)
    Put $root 'Work/Site.md' @(
        '---', 'status: active', 'due: 2026-12-31', '---', '# Site', '', 'Some prose about the project.', '',
        '- [ ] First', '  A note.', '', '  Second paragraph.', '  - [x] step one', '  - [ ] step two',
        '* [x] Second done:2026-12-07', '', '```', '- [ ] not a task, just code', '```', '',
        '## Build', '- [-] Dropped', '- [ ] Third'
    )
    $t = @(Get-TendTask -IncludeCompleted)
    Equal ($t.Title -join ' | ') 'First | Second | Dropped | Third'
    Equal ($t[0].Notes -join '/') 'A note.//Second paragraph.'
    Equal $t[0].Checklist.Count 2
    True $t[0].Checklist[0].Done 'first checklist item is ticked'
    Equal $t[1].Status 'done'
    Equal $t[2].Status 'canceled'
    Equal $t[3].Heading 'Build'
    Equal $t[3].Project 'Site'
    Equal $t[3].Area 'Work'
}

Write-Host 'Lists'
Test 'smart lists sort to-dos by date' {
    param($root)
    Put $root 'Inbox.md' @('- [ ] Unsorted')
    Put $root 'Tasks.md' @(
        '- [ ] Now when:2026-12-07', '- [ ] Overdue when:2026-12-01', '- [ ] Tonight when:2026-12-07 @evening',
        '- [ ] Later when:2026-12-09', '- [ ] Maybe when:someday', '- [ ] Whenever',
        '- [ ] Deadline today due:2026-12-07', '- [ ] Deadline later due:2026-12-20',
        '- [x] Old done:2026-11-01', '- [x] Just now done:2026-12-07'
    )
    Equal (Titles inbox) 'Unsorted'
    Equal (Titles today) 'Now | Overdue | Deadline today | Tonight'
    Equal (Titles upcoming) 'Later | Deadline later'
    Equal (Titles anytime) 'Now | Overdue | Tonight | Whenever | Deadline today | Deadline later | Just now'
    Equal (Titles someday) 'Maybe'
    Equal (Titles logbook) 'Just now | Old'
}
Test 'finished and someday projects stay out of the way' {
    param($root)
    Put $root 'Old.md' @('---', 'status: completed', 'completed: 2026-12-01', '---', '- [ ] Leftover when:2026-12-07')
    Put $root 'Dream.md' @('---', 'status: someday', '---', '- [ ] Far off')
    Put $root 'Live.md' @('- [ ] Real')
    Equal (Titles today) ''
    Equal (Titles anytime) 'Real'
}

Write-Host 'Changes'
Test 'adding: inbox by default, dated to-dos skip the inbox, -To picks a list' {
    param($root)
    New-TendProject 'Website Redesign' -Area Work | Out-Null
    Add-TendTask 'Plain idea'
    Add-TendTask 'Call Sam #phone when:tomorrow due:fri'
    Add-TendTask 'Draft copy' -To 'website/Build' -Notes 'Keep it short.'
    Add-TendTask 'Expenses' -To Work -When today -Tag admin
    Equal (Read $root 'Inbox.md') "- [ ] Plain idea`n"
    Equal (Read $root 'Tasks.md') "- [ ] Call Sam #phone when:2026-12-08 due:2026-12-11`n"
    Equal (Read $root 'Work/Website Redesign.md') "# Website Redesign`n`n## Build`n- [ ] Draft copy`n  Keep it short.`n"
    Equal (Read $root 'Work/Work.md') "# Work`n`n- [ ] Expenses #admin when:2026-12-07`n"
}
Test 'completing stamps the date; undo removes it' {
    param($root)
    Put $root 'Tasks.md' @('- [ ] One', '- [ ] Two')
    Get-TendTask -Search One | Complete-TendTask
    Equal (Read $root 'Tasks.md') "- [x] One done:2026-12-07`n- [ ] Two`n"
    Get-TendTask -IncludeCompleted -Search One | Complete-TendTask -Undo
    Equal (Read $root 'Tasks.md') "- [ ] One`n- [ ] Two`n"
}
Test 'a repeating to-do leaves a finished copy and schedules the next' {
    param($root)
    Put $root 'Tasks.md' @(
        '- [ ] Water plants when:2026-12-01 due:2026-12-02 repeat:3d', '  - [x] kitchen', '  - [ ] balcony', '- [ ] Other'
    )
    Get-TendTask -Search Water | Complete-TendTask
    Equal (Read $root 'Tasks.md') (@(
            '- [x] Water plants when:2026-12-01 due:2026-12-02 done:2026-12-07', '  - [x] kitchen', '  - [ ] balcony',
            '- [ ] Water plants when:2026-12-10 due:2026-12-11 repeat:3d', '  - [ ] kitchen', '  - [ ] balcony',
            '- [ ] Other', ''
        ) -join "`n")
}
Test 'scheduling an inbox to-do files it under Tasks.md' {
    param($root)
    Put $root 'Inbox.md' @('- [ ] Keep', '- [ ] Triage me', '  with a note', '- [ ] Keep too')
    Get-TendTask -Search Triage | Set-TendTask -When someday
    Equal (Read $root 'Inbox.md') "- [ ] Keep`n- [ ] Keep too`n"
    Equal (Read $root 'Tasks.md') "- [ ] Triage me when:someday`n  with a note`n"
    Get-TendTask -Search Triage | Set-TendTask -When none -Due 'dec 20' -AddTag x -Repeat 1w
    Equal (Read $root 'Tasks.md') "- [ ] Triage me #x due:2026-12-20 repeat:1w`n  with a note`n"
}
Test 'moving keeps notes attached, preserves order and leaves other text alone' {
    param($root)
    Put $root 'Inbox.md' @('- [ ] A', '  note for A', '- [ ] B', '- [ ] C')
    Put $root 'Proj.md' @('# Proj', '', 'Intro paragraph.', '', '- [ ] Existing', '', '## Later', '- [ ] Far')
    Get-TendTask inbox | Where-Object { $_.Title -ne 'B' } | Move-TendTask -To Proj
    Equal (Read $root 'Inbox.md') "- [ ] B`n"
    Equal (Read $root 'Proj.md') (@('# Proj', '', 'Intro paragraph.', '', '- [ ] Existing', '- [ ] A', '  note for A', '- [ ] C', '', '## Later', '- [ ] Far', '') -join "`n")
    Get-TendTask -Search B | Move-TendTask -To 'Proj/Later'
    True ((Read $root 'Proj.md').EndsWith("## Later`n- [ ] Far`n- [ ] B`n")) 'B lands under the heading'
}
Test 'deleting goes to the trash; deleting from the trash is final' {
    param($root)
    Put $root 'Tasks.md' @('- [ ] Gone', '  - [ ] sub', '- [ ] Stays')
    Get-TendTask -Search Gone | Remove-TendTask
    Equal (Read $root 'Tasks.md') "- [ ] Stays`n"
    Equal (Read $root 'Trash.md') "- [ ] Gone`n  - [ ] sub`n"
    Equal (Titles today) ''
    Get-TendTask trash | Remove-TendTask
    Equal (Read $root 'Trash.md') ''
}
Test 'Windows line endings and frontmatter survive an edit' {
    param($root)
    [System.IO.File]::WriteAllText((Join-Path $root 'P.md'), "---`r`ntitle: Keep me`r`n---`r`n- [ ] One`r`n- [ ] Two`r`n")
    Get-TendTask -Search Two | Set-TendTask -When today
    Equal (Read $root 'P.md') "---`r`ntitle: Keep me`r`n---`r`n- [ ] One`r`n- [ ] Two when:2026-12-07`r`n"
    Inside { param($r) Set-TendProjectStatus -Project (Get-TendStore -Root $r).Projects[0] -Status completed } $root
    True ((Read $root 'P.md').StartsWith("---`r`ntitle: Keep me`r`nstatus: completed`r`ncompleted: 2026-12-07`r`n---`r`n")) 'status is added to the frontmatter'
    Inside { param($r) Set-TendProjectStatus -Project (Get-TendStore -Root $r).Projects[0] -Status active } $root
    True ((Read $root 'P.md').StartsWith("---`r`ntitle: Keep me`r`n---`r`n")) 'and removed again'
}
Test 'a file edited behind our back is not clobbered' {
    param($root)
    Put $root 'Tasks.md' @('- [ ] Stale')
    $t = Get-TendTask -Search Stale
    Put $root 'Tasks.md' @('- [ ] Changed elsewhere')
    $err = $null
    try { $t | Complete-TendTask } catch { $err = $_.Exception.Message }
    True ($err -like '*changed on disk*') 'the edit is refused'
    Equal (Read $root 'Tasks.md') "- [ ] Changed elsewhere`n"
    # ...but a to-do that merely moved to another line is still found
    $t = Get-TendTask -Search Changed
    Put $root 'Tasks.md' @('- [ ] New first line', '- [ ] Changed elsewhere')
    $t | Complete-TendTask
    Equal (Read $root 'Tasks.md') "- [ ] New first line`n- [x] Changed elsewhere done:2026-12-07`n"
}

Write-Host 'Command line'
Test 'tend add / list / done / when / move by number' {
    param($root)
    tend sample 6>$null
    tend add Buy milk when:tomorrow 6>$null
    $out = (tend today 6>&1 | Out-String)
    True ($out -match '1\s+\S Renew passport') 'today lists the passport first'
    tend done 1 6>$null
    tend when 2 fri 6>$null
    tend move 3 Vacation 6>$null
    True ((Read $root 'Tasks.md') -match '- \[x\] Renew passport .*done:2026-12-07') 'done by number'
    True ((Read $root 'Work/Website Redesign.md') -match 'Agree on sitemap #design when:2026-12-11') 'when by number'
    True ((Read $root 'Home/Vacation.md') -match 'Send timesheet') 'moved by number'
    True ((tend done 42 6>&1 | Out-String) -match 'no item 42') 'bad numbers are reported'
}

Write-Host 'Full-screen app (driven by scripted keys)'
function New-Ui([string]$Root) {
    # A UI wired to a queue of keys and an in-memory screen instead of the console.
    return Inside {
        param($r)
        $S = New-TendUiState $r
        $S.Interactive = $false
        $S.Keys = New-Object 'System.Collections.Generic.Queue[System.ConsoleKeyInfo]'
        $S.ReadKey = { $S.Keys.Dequeue() }.GetNewClosure()
        $S.Write = { param($text) $S.LastFrame = $text }.GetNewClosure()      # keep the latest frame for inspection
        $S.Size = { @{ W = 100; H = 24 } }
        Sync-TendUi $S
        $S
    } $Root
}
function Key([string]$Name) {
    # A single character, or a key name such as Enter, Tab, DownArrow, Spacebar.
    if ($Name.Length -eq 1) {
        $c = [char]$Name
        $key = [ConsoleKey]::A
        if ([char]::IsLetter($c)) { $key = [ConsoleKey][string]([char]::ToUpperInvariant($c)) }
        return New-Object System.ConsoleKeyInfo $c, $key, ([char]::IsUpper($c)), $false, $false
    }
    $ch = [char]0
    if ($Name -eq 'Enter') { $ch = [char]13 } elseif ($Name -eq 'Spacebar') { $ch = [char]32 }
    return New-Object System.ConsoleKeyInfo $ch, ([ConsoleKey]$Name), $false, $false, $false
}
function Hit($S, [string]$Key, [string[]]$Answer = @()) {
    # Presses one key. $Answer feeds whatever prompt that opens; <text> is typed out.
    $S.Keys.Clear()
    foreach ($a in $Answer) {
        if ($a -match '^<(.*)>$') { foreach ($c in $Matches[1].ToCharArray()) { $S.Keys.Enqueue((Key ([string]$c))) } }
        else { $S.Keys.Enqueue((Key $a)) }
    }
    Inside { param($S, $k) Invoke-TendUiKey $S $k } $S (Key $Key)
    True ($S.Keys.Count -eq 0) "all scripted keys were consumed after '$Key' (message: $($S.Message))"
}
function Screen($S) {
    $text = (Inside { param($S) Get-TendFrame $S } $S) -join "`n"
    return ($text -replace "$([char]27)\[[0-9;]*m", '')
}
function Selected($S) { return $S.Rows[$S.RowIndex].Task.Title }

Test 'the screen shows sidebar counts and the Today list' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    $screen = Screen $S
    True ($screen -match 'Inbox\s+3 ') 'inbox count'
    True ($screen -match 'Today\s+4 ') 'today count'
    True ($screen -match 'Renew passport \(1/3\)\s+due 19 Dec') 'task row with checklist progress and deadline'
    True ($screen -match 'This Evening') 'evening section'
    True ($screen -match 'Website Redesign\s+5 ') 'project in sidebar'
    foreach ($line in ($screen -split "`n")) { True ($line.Length -le 99) "line fits the window: $line" }
}
Test 'n adds to the current list; space completes; the cursor follows' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    Hit $S 'n' '<Buy stamps #errand due:fri>', 'Enter'
    Equal (Selected $S) 'Buy stamps'
    True ((Read $root 'Tasks.md') -match '- \[ \] Buy stamps #errand when:2026-12-07 due:2026-12-11') 'new to-do is dated today'
    Hit $S 'Spacebar'
    True ((Read $root 'Tasks.md') -match '- \[x\] Buy stamps .*done:2026-12-07') 'completed'
    Equal (Selected $S) 'Buy stamps'
    Hit $S 'x'
    True ((Read $root 'Tasks.md') -match '- \[ \] Buy stamps') 'reopened'
}
Test 'triage from the inbox with t / s / w, and delete with D' {
    param($root)
    Put $root 'Inbox.md' @('- [ ] One', '- [ ] Two', '- [ ] Three', '- [ ] Four')
    $S = New-Ui $root
    Hit $S '1'
    Equal (Selected $S) 'One'
    Hit $S 't'
    Equal (Selected $S) 'Two'
    Hit $S 's'
    Hit $S 'w' '<fri>', 'Enter'
    Hit $S 'D'
    Equal (Read $root 'Inbox.md') ''
    Equal (Read $root 'Tasks.md') "- [ ] One when:2026-12-07`n- [ ] Two when:someday`n- [ ] Three when:2026-12-11`n"
    Equal (Read $root 'Trash.md') "- [ ] Four`n"
    True ((Screen $S) -match 'Nothing here') 'empty inbox says so'
}
Test 'details: enter expands, c adds a checklist item, space ticks it, N adds a note above' {
    param($root)
    Put $root 'Inbox.md' @('- [ ] Pack')
    $S = New-Ui $root
    Hit $S '1'
    Hit $S 'Enter'
    Hit $S 'c' '<socks>', 'Enter'
    Hit $S 'N' '<for the trip>', 'Enter'
    Hit $S 'j'
    Hit $S 'Spacebar'
    Equal (Read $root 'Inbox.md') "- [ ] Pack`n  for the trip`n  - [x] socks`n"
    True ((Screen $S) -match 'Pack \(1/1\)') 'progress shows in the row'
}
Test 'm moves through the picker; r edits; J reorders; search finds' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    Hit $S '1'
    Hit $S 'm' '<vaca>', 'Enter'
    True ((Read $root 'Home/Vacation.md') -match 'Look into standing desks') 'moved into the project'
    Hit $S 'r' 'Backspace', 'Backspace', '<te #call due:tomorrow>', 'Enter'
    True ((Read $root 'Inbox.md') -match '- \[ \] Reply to Priya about the offsite #call due:2026-12-08') 'edited in place'
    Hit $S 'J'
    True ((Read $root 'Inbox.md').StartsWith('- [ ] Idea: weekly review template')) 'reordered'
    True ((Read $root 'Inbox.md') -match "offsite #call due:2026-12-08`n  She asked for dates") 'the note travelled with it'
    Hit $S '/' '<#travel>', 'Enter'
    Equal (Selected $S) 'Book flights'
    Hit $S 'Escape'
    Equal $S.View 'inbox'
}
Test 'sidebar navigation, new project / area, completing a project' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    Hit $S 'Tab'
    Hit $S 'DownArrow'      # Today -> Upcoming
    Equal $S.View 'upcoming'
    for ($i = 0; $i -lt 40 -and $S.View -notlike 'project:*Website Redesign.md'; $i++) { Hit $S 'DownArrow' }
    True ($S.View -like 'project:*Website Redesign.md') 'the project can be reached from the sidebar'
    Hit $S 'P' '<Hiring>', 'Enter'
    True (Test-Path (Join-Path $root 'Work/Hiring.md')) 'project created in the same area'
    Hit $S 'n' '<Write job ad>', 'Enter'
    Equal (Read $root 'Work/Hiring.md') "# Hiring`n`n- [ ] Write job ad`n"
    Hit $S 'C'
    True ((Read $root 'Work/Hiring.md') -match 'status: completed') 'completed'
    True (-not ($S.Sidebar | Where-Object { $_.Label -eq 'Hiring' })) 'gone from the sidebar'
    True ((Screen $S) -match 'Hiring\s+Work\s+completed') 'the list title shows its status'
    Hit $S 'A' '<Health>', 'Enter'
    Equal $S.View 'area:Health'
    True (Test-Path (Join-Path $root 'Health')) 'area folder created'
    Hit $S '?' 'q'
    Hit $S 'q'
    True $S.Quit 'q quits'
}

Write-Host 'Tags and pinned filters'
function SideTo($S, [string]$Label) {
    # Walks the sidebar cursor to the entry with this label, using the keys a person would.
    if ($S.Focus -ne 'side') { Hit $S 'Tab' }
    Hit $S 'Home'
    for ($i = 0; $i -lt 80; $i++) {
        if ($S.Sidebar[$S.SideIndex].Label -eq $Label) { return }
        Hit $S 'DownArrow'
    }
    throw "No sidebar entry '$Label'"
}
function SideLabels($S) { return (@($S.Sidebar | Where-Object { $_.View } | ForEach-Object { ('  ' * $_.Indent) + $_.Label }) -join '/') }

Test 'filters match on all tags and on words' {
    param($root)
    Put $root 'Tasks.md' @('- [ ] Buy paint #home #errand', '- [ ] Fix tap #home', '  the kitchen one', '- [ ] Post parcel #errand')
    $match = { param($q) (@(Inside { param($r, $q) (Get-TendStore -Root $r).Tasks | Where-Object { Test-TendFilter $_ $q } | ForEach-Object { $_.Title } } $root $q) -join ' | ') }
    Equal (& $match '#home') 'Buy paint | Fix tap'
    Equal (& $match '#home #errand') 'Buy paint'
    Equal (& $match '#HOME kitchen') 'Fix tap'
    Equal (& $match 'p') 'Buy paint | Fix tap | Post parcel'
    Equal (Inside { Format-TendFilter '  paint   #b #a  #B ' }) '#b #a paint'
    True (Inside { Test-TendTagFilter '#a #b' }) 'tags only'
    True (-not (Inside { Test-TendTagFilter '#a word' })) 'tags and words'
}
Test 'Filters.md is plain markdown: headings are sections, bullets are filters' {
    param($root)
    Put $root 'Filters.md' @('- #loose', '', '## Contexts', '* #phone', '- [ ] #home   #weekend', '- #phone', 'ignored prose', '', '## Empty')
    $secs = Inside { param($r) Get-TendFilters -Root $r } $root
    Equal (($secs | ForEach-Object { $_.Name + '=' + ($_.Filters -join ',') }) -join '; ') 'Pinned=#loose; Contexts=#phone,#home #weekend; Empty='
    Equal (Titles today) '' 'Filters.md is not a project and holds no to-dos'
    Equal @(Inside { param($r) (Get-TendStore -Root $r).Projects } $root).Count 0
}
Test 'tend tags / pin / unpin / filters' {
    param($root)
    tend sample 6>$null
    True ((tend tags 6>&1 | Out-String) -match '#design\s+2') 'tags are counted'
    tend pin errand 6>$null
    tend pin design admin -in Contexts 6>$null
    Equal (Read $root 'Filters.md') "# Filters`n`n## Pinned`n- #errand`n`n## Contexts`n- #design #admin`n"
    True ((tend pin errand 6>&1 | Out-String) -match 'already pinned') 'no duplicates'
    True ((tend filters 6>&1 | Out-String) -match '(?s)Pinned.*#errand\s+1.*Contexts.*#design #admin\s+0') 'filters are listed with counts'
    True ((tend tag errand 6>&1 | Out-String) -match 'Buy travel adapter') 'tend tag lists matches'
    tend unpin errand 6>$null
    Equal (Read $root 'Filters.md') "# Filters`n`n## Contexts`n- #design #admin`n" 'the empty Pinned heading is dropped'
    True ((tend filters 6>&1 | Out-String) -notmatch 'Pinned') 'and no longer listed'
}
Test 'the sidebar lists every tag; p pins the one being shown and unpins it again' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    True ((SideLabels $S).EndsWith('All tags/  #admin/  #design/  #errand/  #someday-maybe/  #travel')) "tags close the sidebar: $(SideLabels $S)"
    True ((Screen $S) -match '#design\s+2 ') 'with counts'
    SideTo $S '#design'
    Equal $S.View 'search:#design'
    Equal (Selected $S) 'Agree on sitemap'
    Hit $S 'p'
    Equal (Read $root 'Filters.md') "# Filters`n`n## Pinned`n- #design`n"
    Equal $S.Sidebar[$S.SideIndex].Kind 'filter' 'the cursor is on the pinned copy'
    True ((SideLabels $S).StartsWith('Inbox/Today/Upcoming/Anytime/Someday/Logbook/Trash/Pinned/  #design/')) "pinned filters sit under the built-in lists: $(SideLabels $S)"
    Hit $S 'DownArrow'      # past the pinned copy, on to the next entry: the two copies of #design don't trap the cursor
    Equal $S.Sidebar[$S.SideIndex].Label 'Home'
    Hit $S 'UpArrow'
    Hit $S 'p'
    Equal (Read $root 'Filters.md') "# Filters`n" 'Pinned goes when its last filter does'
    True ((SideLabels $S) -notmatch 'Pinned') 'and its heading leaves the sidebar'
    Equal $S.View 'search:#design' 'the same to-dos stay on screen'
    Equal $S.Sidebar[$S.SideIndex].Kind 'tag' 'with the cursor back on the tag'
}
Test 'a search can be pinned; n inside a tag gives the new to-do that tag' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    Hit $S '/' '<#design #travel>', 'Enter'
    Hit $S 'Escape'
    Equal $S.View 'today' 'esc still leaves a search'
    Hit $S '/' '<#errand>', 'Enter'
    Hit $S 'p'
    Hit $S 'n' '<Buy string #cheap>', 'Enter'
    Equal (Read $root 'Inbox.md').Split("`n")[-2] '- [ ] Buy string #cheap #errand'
    Equal (Selected $S) 'Buy string'
    True ((Screen $S) -match '#errand\s+2 ') 'the pinned count follows'
}
Test 'sections: S adds, m files a filter, J / K reorder filters and sections, r renames, D deletes' {
    param($root)
    tend sample 6>$null
    foreach ($t in 'errand', 'design', 'travel') { tend pin $t 6>$null }
    $S = New-Ui $root
    Hit $S 'S' '<Contexts>', 'Enter'
    Equal $S.View 'section:Contexts'
    True ((Screen $S) -match 'No filters here yet') 'an empty section explains itself'
    Hit $S 's' '<Later>', 'Enter'      # lowercase works too when the cursor is in the sidebar
    Equal $S.View 'section:Later'
    Hit $S 'D'
    Hit $S '2'; Hit $S 'Tab'           # ...but in a list, s still means Someday for the selected to-do
    Hit $S 's'
    True ((Read $root 'Tasks.md') -match 'Renew passport when:someday') 's on a to-do is still Someday'

    SideTo $S '#errand'
    Hit $S 'J'
    Hit $S 'J'
    Equal (Read $root 'Filters.md') "# Filters`n`n## Pinned`n- #design`n- #travel`n- #errand`n`n## Contexts`n"
    Hit $S 'J'              # off the end of Pinned: hops into the next section
    Equal (Read $root 'Filters.md') "# Filters`n`n## Pinned`n- #design`n- #travel`n`n## Contexts`n- #errand`n"
    Equal $S.Sidebar[$S.SideIndex].Section 'Contexts' 'the cursor went with it'
    Hit $S 'K'
    Equal (Read $root 'Filters.md') "# Filters`n`n## Pinned`n- #design`n- #travel`n- #errand`n`n## Contexts`n"

    SideTo $S '#design'
    Hit $S 'm' '<cont>', 'Enter'
    Equal $S.Sidebar[$S.SideIndex].Label '#design'
    Hit $S 'm' '<new>', 'Enter', '<Places>', 'Enter'
    Hit $S 'r' '< #work>', 'Enter'
    Equal (Read $root 'Filters.md') "# Filters`n`n## Pinned`n- #travel`n- #errand`n`n## Contexts`n`n## Places`n- #design #work`n"
    Equal $S.View 'search:#design #work'

}
Test 'sections can be reordered, renamed and deleted' {
    param($root)
    tend sample 6>$null
    tend pin errand 6>$null; tend pin design -in Places 6>$null; tend pin travel -in Places 6>$null
    $S = New-Ui $root
    SideTo $S 'Places'
    True ((Screen $S) -match '(?s)Places.*#design.*Agree on sitemap.*#travel.*Book flights') 'a section shows its filters, one group each'
    Hit $S 'K'
    Equal (Read $root 'Filters.md') "# Filters`n`n## Places`n- #design`n- #travel`n`n## Pinned`n- #errand`n"
    Equal $S.Sidebar[$S.SideIndex].Label 'Places' 'the cursor stays on the section'
    Hit $S 'r' '< I go>', 'Enter'
    Equal $S.View 'section:Places I go'
    Hit $S 'D' 'n'
    True ((Read $root 'Filters.md') -match 'Places I go') 'answering n keeps it'
    Hit $S 'D' 'y'
    Equal (Read $root 'Filters.md') "# Filters`n`n## Pinned`n- #errand`n"
    SideTo $S 'All tags'
    True ((Screen $S) -match '(?s)#admin.*Send timesheet.*#design.*Agree on sitemap') 'Tags shows every tag with its to-dos'
}

Test 'Pinned only exists while it holds something; sections you made stay' {
    param($root)
    tend sample 6>$null
    tend pin errand 6>$null
    $S = New-Ui $root
    Hit $S 'S' '<Contexts>', 'Enter'
    SideTo $S '#errand'
    Hit $S 'J'                                    # hop out of Pinned into Contexts
    Equal (Read $root 'Filters.md') "# Filters`n`n## Contexts`n- #errand`n"
    Equal (SideLabels $S).Split('/')[7] 'Contexts' 'Pinned is gone from the sidebar'
    Hit $S 'p'                                    # unpin: Contexts is empty but stays
    Equal (Read $root 'Filters.md') "# Filters`n`n## Contexts`n"
    Equal $S.View 'section:Contexts'
    Hit $S 'S' '<Pinned>', 'Enter'
    True ($S.Message -like '*appears by itself*') 'Pinned cannot be made by hand'
    Put $root 'Filters.md' @('# Filters', '', '## Pinned', '', '## Contexts')      # an old file with an empty Pinned
    Hit $S 'F5'
    True ((SideLabels $S) -notmatch 'Pinned') 'an empty Pinned in the file is not shown'
    SideTo $S '#travel'
    Hit $S 'p' '<pinn>', 'Enter'                  # the picker still offers Pinned
    True ((Read $root 'Filters.md') -match "## Pinned`n- #travel") 'and it returns when something is pinned there'
}
Test 'labelled rules divide the sidebar into Filters, Projects and Tags' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    $side = { ((Screen $S) -split "`n" | Select-Object -Skip 2 | ForEach-Object { $_.Substring(0, 25).TrimEnd() }) -join "`n" }
    $dash = [string][char]0x2500
    True ((& $side) -notmatch "$dash Filters") 'no Filters rule while nothing is pinned'
    True ((& $side) -match "(?s)Trash\n\n $dash$dash Projects $dash+\n Home\n   Vacation\s+3\n Work\n   Website Redesign\s+5\n\n $dash$dash Tags $dash+\n All tags\n   #admin") "projects and tags each sit under a rule:`n$(& $side)"
    tend pin errand 6>$null
    Hit $S 'F5'
    True ((& $side) -match "(?s)Trash\n\n $dash$dash Filters $dash+\n Pinned\n   #errand\s+1\n\n $dash$dash Projects") "pinned filters get their own zone:`n$(& $side)"
    Hit $S 'Tab'; Hit $S 'End'; Hit $S 'Home'
    Equal $S.View 'inbox' 'the cursor passes over the rules'
}
Test 'space folds a heading away and the choice is remembered' {
    param($root)
    tend sample 6>$null
    tend pin errand 6>$null; tend pin design -in Contexts 6>$null; tend pin travel -in Contexts 6>$null
    $S = New-Ui $root
    SideTo $S 'Contexts'
    Hit $S 'Spacebar'
    True ((SideLabels $S) -match 'Pinned/  #errand/Contexts/Home/') "its filters are hidden: $(SideLabels $S)"
    True ((Screen $S) -match 'Contexts\s+\+ 2 ') 'and counted on the heading'
    Equal $S.Sidebar[$S.SideIndex].Label 'Contexts' 'the cursor stays put'
    SideTo $S 'Work'
    Hit $S 'Spacebar'
    SideTo $S 'All tags'
    Hit $S 'Spacebar'
    True ((SideLabels $S).EndsWith('Home/  Vacation/Work/All tags')) "areas and tags fold too: $(SideLabels $S)"

    $again = New-Ui $root                           # a fresh start reads the saved state
    Equal (SideLabels $again) (SideLabels $S) 'folds survive a restart'

    SideTo $S 'Contexts'
    Hit $S 'r' '< 2>', 'Enter'
    True ((SideLabels $S) -match 'Contexts 2/Home/') 'a renamed section stays folded'
    Hit $S '/' '<#phone>', 'Enter'
    Hit $S 'p' '<cont>', 'Enter'                    # pinning into a folded section opens it
    True ((SideLabels $S) -match 'Contexts 2/  #design/  #travel/  #phone/Home/') "pinning into a folded section opens it: $(SideLabels $S)"
    SideTo $S 'Work'
    Hit $S 'Spacebar'
    True ((SideLabels $S) -match 'Work/  Website Redesign/All tags') 'space opens it again'
}

Test 'on a checklist item, D removes just that item and r rewords it' {
    param($root)
    Put $root 'Inbox.md' @('- [ ] Pack', '  a note', '  - [x] socks', '  - [ ] shirts', '  - [ ] charger', '- [ ] Other')
    $S = New-Ui $root
    Hit $S '1'
    Hit $S 'Enter'                 # show the checklist
    Hit $S 'j'; Hit $S 'j'         # onto "shirts"
    Hit $S 'D'
    Equal (Read $root 'Inbox.md') "- [ ] Pack`n  a note`n  - [x] socks`n  - [ ] charger`n- [ ] Other`n" 'only the item goes; the to-do stays'
    True (-not (Test-Path (Join-Path $root 'Trash.md'))) 'nothing went to the trash'
    Equal $S.Rows[$S.RowIndex].Item.Text 'charger' 'the cursor moves to the next item'
    Hit $S 'r' '< and cable>', 'Enter'
    Equal (Read $root 'Inbox.md') "- [ ] Pack`n  a note`n  - [x] socks`n  - [ ] charger and cable`n- [ ] Other`n"
    Hit $S 'D'                     # the last item: the cursor falls to the next to-do, which must survive
    Hit $S 'k'; Hit $S 'D'         # ...and back up onto "socks"
    Equal (Read $root 'Inbox.md') "- [ ] Pack`n  a note`n- [ ] Other`n" 'the note and both to-dos are untouched'
}

Test 'v shows every to-do in an area, project by project, and remembers the choice' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    $rows = { (@($S.Rows | ForEach-Object { if ($_.Kind -eq 'task') { $_.Task.Title } elseif ($_.Kind -eq 'project') { "[$($_.Project.Name)]" } elseif ($_.Kind -eq 'header') { "<$($_.Text)>" } }) -join ' | ') }
    SideTo $S 'Work'
    Equal (& $rows) 'Send timesheet | Book dentist for the team day | <Projects> | [Website Redesign]' 'the summary, as before'
    Hit $S 'v'
    Equal (& $rows) 'Send timesheet | Book dentist for the team day | [Website Redesign] | Agree on sitemap | Homepage mockup | Pick typefaces | Set up the repository | Write deployment script' 'everything in the area'
    True ((Screen $S) -match 'Homepage mockup\s+#design\s+Design\s+Tomorrow') 'a to-do shows the heading it sits under'
    True ((Screen $S) -match 'every to-do') 'the title says which mode this is'

    Hit $S 'Tab'                                   # into the list
    Hit $S 'End'                                   # last to-do: Write deployment script, under Build
    Hit $S 'n' '<Add monitoring>', 'Enter'
    True ((Read $root 'Work/Website Redesign.md').EndsWith("- [ ] Write deployment script`n- [ ] Add monitoring`n")) 'n adds to the project the cursor is in'
    Equal (Selected $S) 'Add monitoring'
    Hit $S 'Home'                                  # first row: one of the area's own to-dos
    Hit $S 'n' '<File expenses>', 'Enter'
    True ((Read $root 'Work/Work.md').EndsWith("- [ ] File expenses`n")) 'and to the area itself when the cursor is there'
    Hit $S 'Spacebar'
    True ((Read $root 'Work/Work.md') -match '- \[x\] File expenses') 'to-dos can be completed from here'

    $again = New-Ui $root
    SideTo $again 'Home'
    Equal (Inside { param($S) (@($S.Rows | Where-Object { $_.Kind -eq 'task' } | ForEach-Object { $_.Task.Title }) -join ' | ') } $again) 'Book flights | Find a cat sitter | Buy travel adapter' 'the choice carries over to other areas and restarts'
    Hit $again 'v'
    Equal (@($again.Rows | Where-Object { $_.Kind -eq 'task' }).Count) 0 'v again returns to the summary'
    Hit $again '2'
    Hit $again 'v'
    True ($again.Message -like '*for areas*') 'outside an area v explains itself'

    $out = (tend list Work -all 6>&1 | Out-String)
    True ($out -match '(?s)Send timesheet.*Website Redesign.*Agree on sitemap.*Write deployment script.*Add monitoring') "tend list -all prints the same: $out"
    True ((tend list Work 6>&1 | Out-String) -notmatch 'Agree on sitemap') 'and without -all it stays a summary'
}

Test 'completed to-dos sink to the bottom of their group, on screen only' {
    param($root)
    Put $root 'Proj.md' @('# Proj', '', '- [ ] One', '- [ ] Two', '- [ ] Three', '', '## Later', '- [ ] Four', '- [ ] Five')
    Put $root 'Tasks.md' @('- [ ] A when:2026-12-07', '- [ ] B when:2026-12-07', '- [ ] C when:2026-12-07 @evening', '- [ ] D when:2026-12-07 @evening')
    $S = New-Ui $root
    $rows = { (@($S.Rows | ForEach-Object { if ($_.Kind -eq 'task') { $_.Task.Title + $(if ($_.Task.Status -ne 'open') { '*' }) } elseif ($_.Kind -eq 'header') { "<$($_.Text)>" } }) -join ' ') }
    SideTo $S 'Proj'
    Hit $S 'Tab'
    Hit $S 'Spacebar'                                  # complete One
    Equal (& $rows) 'Two Three One* <Later> Four Five' 'it drops below the open ones in its own group'
    Equal (Selected $S) 'One' 'the cursor goes with it'
    Equal (Read $root 'Proj.md') "# Proj`n`n- [x] One done:2026-12-07`n- [ ] Two`n- [ ] Three`n`n## Later`n- [ ] Four`n- [ ] Five`n" 'the file keeps its order'
    Hit $S 'End'; Hit $S 'k'                           # Four, under Later
    Hit $S 'Spacebar'
    Equal (& $rows) 'Two Three One* <Later> Five Four*' 'each heading sorts on its own'
    Hit $S 'Home'                                      # Two
    Hit $S 'Spacebar'
    Equal (& $rows) 'Three One* Two* <Later> Five Four*' 'finished ones keep their file order among themselves'
    Hit $S 'Spacebar'                                  # reopen Two
    Equal (& $rows) 'Two Three One* <Later> Five Four*' 'reopening puts it back in its place'
    Hit $S 'j'                                         # Three, the last open one in its group
    Hit $S 'J'
    True ($S.Message -like '*stay at the bottom*') 'an open to-do cannot be moved below the finished ones'
    Equal (& $rows) 'Two Three One* <Later> Five Four*'

    Hit $S '2'                                         # Today, with its evening section
    Hit $S 'Spacebar'                                  # complete A
    Equal (& $rows) 'B A* <This Evening> C D' 'Today sorts each section separately'
    Equal (Titles today) 'B | A | C | D' 'the command line lists the same order'
}

Test 'the help page lists every key and can be scrolled to the end' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    $help = (Inside { Get-TendUiHelpLines }) -join "`n"
    # one entry per key the app handles, as the help page spells it
    $expected = @(
        'up / down, j / k', 'PgUp / PgDn', 'Home / End', 'tab', 'left / right, h / l', 'enter', 'esc',
        '1 - 7', '/ ', 'ctrl+r, ctrl+l, F5', '? ', 'q, ctrl+c',
        'n ', 'space, x', 'X ', 'r ', 't / e', 's / a', 'w ', 'd ', 'R ', 'm ', 'J / K', 'N / c', 'o ', 'D, delete',
        'P / A', 'C ', 'v ', 'p ', 'S ', 'p, D, delete',
        'enter / esc', 'backspace / delete', 'ctrl+u', 'ctrl+a / ctrl+e', 'type to filter'
    )
    foreach ($key in $expected) {
        True ($help -cmatch ('(?m)^\s+' + [regex]::Escape($key)) -or $help.Contains($key)) "help mentions '$key'"
    }
    foreach ($line in ($help -split "`n")) { True ($line.Length -le 76) "help line fits an 80-column window: $line" }

    # 24 rows show 18 lines of help at a time
    $total = @(Inside { Get-TendUiHelpLines }).Count
    Hit $S '?' 'q'
    True ($S.LastFrame -match "Keys   lines 1-18 of $total   -- more below") 'the title says there is more'
    True ($S.LastFrame -match 'Moving around') 'it starts at the top'
    True ($S.LastFrame -notmatch 'Inbox\s+3 ') 'and takes the whole width (no sidebar)'
    Hit $S '?' 'PageDown', 'q'
    True ($S.LastFrame -match 'Keys   lines 18-35 of') 'PgDn moves on a page, keeping one line for context'
    Hit $S '?' 'End', 'q'
    True ($S.LastFrame -match "lines $($total - 17)-$total of $total   -- end --") 'End reaches the last line'
    True ($S.LastFrame -match 'In a picker') 'the last line is shown'
    Hit $S '?' 'DownArrow', 'DownArrow', 'UpArrow', 'Spacebar', 'PageUp', 'Home', 'q'
    True ($S.LastFrame -match 'Keys   lines 1-18 of') 'arrows, space, PgUp and Home scroll too'
    True ((Screen $S) -match 'Inbox\s+3 ') 'closing it brings the lists back'
}

Write-Host 'Renaming and deleting projects and areas'
Test 'r renames a project: file, title line and view follow, to-dos are untouched' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    SideTo $S 'Website Redesign'
    Hit $S 'r' '< 2>', 'Enter'
    True (Test-Path (Join-Path $root 'Work/Website Redesign 2.md')) 'the file is renamed'
    True (-not (Test-Path (Join-Path $root 'Work/Website Redesign.md'))) 'and the old one is gone'
    True ((Read $root 'Work/Website Redesign 2.md').StartsWith("# Website Redesign 2`n")) 'the title line follows'
    Equal $S.Sidebar[$S.SideIndex].Label 'Website Redesign 2' 'the cursor stays on it'
    True ($S.View -like 'project:*Website Redesign 2.md') 'and so does the list'
    Equal (Titles 'Website Redesign 2') 'Agree on sitemap | Homepage mockup | Pick typefaces | Set up the repository | Write deployment script'
    Hit $S 'r' (@('Backspace') * 30 + @('<Work>', 'Enter'))
    True ($S.Message -like '*same name as its area*') 'a project cannot take its area''s name'
    Hit $S 'r' (@('Backspace') * 30 + @('<Vacation>', 'Enter'))      # fine: Vacation lives in another area
    True (Test-Path (Join-Path $root 'Work/Vacation.md')) 'same name in another area is allowed'
}
Test 'D deletes a project after asking; it goes to .trash, not away' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    SideTo $S 'Website Redesign'
    Hit $S 'D' 'n'
    True ($S.LastFrame -match "Delete project 'Website Redesign' and its 6 to-do\(s\)\?  y / n") "it says what it is about to delete: $(($S.LastFrame -split "`n")[-2])"
    True (Test-Path (Join-Path $root 'Work/Website Redesign.md')) 'n keeps it'
    Hit $S 'D' 'y'
    True (-not (Test-Path (Join-Path $root 'Work/Website Redesign.md'))) 'y removes it'
    True (Test-Path (Join-Path $root '.trash/Website Redesign.md')) 'into .trash'
    Equal $S.View 'area:Work' 'the cursor lands on its area'
    True ((SideLabels $S) -notmatch 'Website Redesign|\.trash') "neither it nor .trash shows in the sidebar: $(SideLabels $S)"
    Equal (Titles today) 'Renew passport | Send timesheet | Water the plants' 'its to-dos left every list'
    # a second project of the same name can be deleted too
    New-TendProject 'Website Redesign' -Area Work | Out-Null
    Hit $S 'F5'
    SideTo $S 'Website Redesign'
    Hit $S 'D' 'y'
    Equal @(Get-ChildItem (Join-Path $root '.trash')).Count 2 'both copies are kept'
}
Test 'areas: r renames the folder and its own file, D deletes the lot' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    SideTo $S 'Work'
    Hit $S 'Spacebar'                                  # fold it, to check that survives the rename
    Hit $S 'r' (@('Backspace') * 10 + @('<Home>', 'Enter'))
    True ($S.Message -like '*already exists*') 'no clash with another area'
    Hit $S 'r' (@('Backspace') * 10 + @('<Job>', 'Enter'))
    True (Test-Path (Join-Path $root 'Job/Website Redesign.md')) 'the folder is renamed, projects and all'
    True ((Read $root 'Job/Job.md').StartsWith("# Job`n")) 'its own file and title follow'
    True (-not (Test-Path (Join-Path $root 'Work'))) 'the old folder is gone'
    Equal $S.View 'area:Job'
    True ((Screen $S) -match 'Job\s+\+ 1 ') 'and it is still folded'
    Equal ((Get-TendTask today | Where-Object Title -eq 'Send timesheet').Area) 'Job' 'to-dos report the new area'

    SideTo $S 'Home'
    Hit $S 'r' (@('Backspace') * 10 + @('<HOME>', 'Enter'))     # capitals only
    Equal (AreaFolders $root) 'HOME,Job'

    SideTo $S 'Job'
    Hit $S 'D' 'y'
    True ($S.LastFrame -match "Delete area 'Job' with its 1 project\(s\) and 8 to-do\(s\)\?  y / n") "the question names the area and what is in it: $(($S.LastFrame -split "`n")[-2])"
    True (Test-Path (Join-Path $root '.trash/Job/Website Redesign.md')) 'the whole folder is in .trash'
    Equal $S.View 'today'
    Equal (Titles today) 'Renew passport | Water the plants'
    True ((SideLabels $S) -notmatch 'Job') 'gone from the sidebar'
}
Test 'a project row in an area''s list can be renamed and deleted too' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    SideTo $S 'Home'
    Hit $S 'Tab'                                       # into the list: the cursor is on the Vacation row
    Equal $S.Rows[$S.RowIndex].Project.Name 'Vacation'
    Hit $S 'r' '< 2027>', 'Enter'
    True (Test-Path (Join-Path $root 'Home/Vacation 2027.md')) 'renamed from the list'
    Equal $S.Rows[$S.RowIndex].Project.Name 'Vacation 2027' 'the cursor stays on the row'
    Hit $S 'D' 'y'
    True (Test-Path (Join-Path $root '.trash/Vacation 2027.md')) 'deleted from the list'
    Equal $S.View 'area:Home'
}
Test 'm moves a project to another area, or out of any area' {
    param($root)
    tend sample 6>$null
    $S = New-Ui $root
    SideTo $S 'Website Redesign'
    Hit $S 'm' '<hom>', 'Enter'
    True (Test-Path (Join-Path $root 'Home/Website Redesign.md')) 'the file is in the other area''s folder'
    True (-not (Test-Path (Join-Path $root 'Work/Website Redesign.md'))) 'and no longer in the old one'
    True ((SideLabels $S) -match 'Home/  Vacation/  Website Redesign/Work/All tags') "the sidebar follows: $(SideLabels $S)"
    Equal $S.Sidebar[$S.SideIndex].Label 'Website Redesign' 'the cursor stays on the project'
    Equal ((Get-TendTask today | Where-Object Title -eq 'Agree on sitemap').Area) 'Home' 'its to-dos report the new area'
    Equal (Titles 'Website Redesign') 'Agree on sitemap | Homepage mockup | Pick typefaces | Set up the repository | Write deployment script' 'nothing inside changed'

    Hit $S 'm' '<no a>', 'Enter'
    True (Test-Path (Join-Path $root 'Website Redesign.md')) 'No area puts it at the top level'
    True ((SideLabels $S) -match 'Trash/Website Redesign/Home/  Vacation/Work/') "listed before the areas: $(SideLabels $S)"

    New-TendProject 'Website Redesign' -Area Work | Out-Null      # a namesake already in Work
    Hit $S 'F5'
    Hit $S 'm' '<work>', 'Enter'
    True ($S.Message -like '*already a project called*') 'it will not overwrite a project of the same name'
    True (Test-Path (Join-Path $root 'Website Redesign.md')) 'and stays where it was'

    SideTo $S 'Home'                                # from an area's list, on the project row
    Hit $S 'Tab'
    Equal $S.Rows[$S.RowIndex].Project.Name 'Vacation'
    SideTo $S 'Work'; Hit $S 'Spacebar'            # fold Work, then move into it: it opens
    SideTo $S 'Home'; Hit $S 'Tab'
    Hit $S 'm' '<work>', 'Enter'
    True (Test-Path (Join-Path $root 'Work/Vacation.md')) 'moved from the list'
    True ((SideLabels $S) -match 'Work/  Vacation/  Website Redesign') "moving into a folded area opens it: $(SideLabels $S)"

    tend move-project Vacation -to none 6>$null
    True (Test-Path (Join-Path $root 'Vacation.md')) 'tend move-project -to none'
    tend move-project vacat -to hom 6>$null
    True (Test-Path (Join-Path $root 'Home/Vacation.md')) 'tend move-project -to an area (partial names are enough)'
    True ((tend move-project Vacation -to Nowhere 6>&1 | Out-String) -match 'No single area matches') 'an unknown area is reported'
}
Test 'tend rename / delete-project / delete-area' {
    param($root)
    tend sample 6>$null
    tend rename website -to 'Site Relaunch' 6>$null
    True (Test-Path (Join-Path $root 'Work/Site Relaunch.md')) 'project renamed (partial name is enough)'
    tend rename Home -to Household 6>$null
    True (Test-Path (Join-Path $root 'Household/Vacation.md')) 'area renamed'
    True ((tend rename Inbox -to Stuff 6>&1 | Out-String) -match 'not a project or an area') 'built-in lists cannot be renamed'
    tend delete-project 'Site Relaunch' 6>$null
    True (Test-Path (Join-Path $root '.trash/Site Relaunch.md')) 'project deleted'
    tend delete-area Household 6>$null
    True (Test-Path (Join-Path $root '.trash/Household/Vacation.md')) 'area deleted'
    Equal (AreaFolders $root) 'Work'
}

Write-Host ''
if ($script:Failed.Count) {
    Write-Host "$($script:Passed) passed, $($script:Failed.Count) failed" -ForegroundColor Red
    exit 1
}
Write-Host "$($script:Passed) passed" -ForegroundColor Green
