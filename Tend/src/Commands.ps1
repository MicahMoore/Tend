# Command-line surface: pipeline-friendly cmdlets plus the `tend` dispatcher.

# ------------------------------------------------------------- styling -----

function Get-TendStyle {
    # ANSI styles, or empty strings when colour is unwanted (NO_COLOR) or unsupported.
    $e = [string][char]27
    $on = (-not $env:NO_COLOR)
    if ($on -and $Host.UI -and ($Host.UI | Get-Member -Name SupportsVirtualTerminal)) {
        $on = [bool]$Host.UI.SupportsVirtualTerminal
    }
    $s = @{ Reset = "$e[0m"; Bold = "$e[1m"; Dim = "$e[2m"; Rev = "$e[7m"; Red = "$e[31m"
            Green = "$e[32m"; Yellow = "$e[33m"; Blue = "$e[34m"; Cyan = "$e[36m" }
    if (-not $on) { foreach ($k in @($s.Keys)) { $s[$k] = '' } }
    return $s
}

# ------------------------------------------------------------- targets -----

function Resolve-TendTarget {
    <#
      Turns a list name into a destination file. Accepts inbox, tasks (no
      project), an area, a project, "Area/Project" or "Project/Heading".
      Names match case-insensitively; an unambiguous partial name is enough.
    #>
    param($Store, [string]$Name)

    $root = $Store.Root
    $n = ('' + $Name).Trim()
    if ($n -eq '' -or $n -eq 'inbox') { return @{ File = (Join-Path $root 'Inbox.md'); Label = 'Inbox'; Container = 'inbox' } }
    if ($n -match '^(tasks|none|no project|anytime)$') { return @{ File = (Join-Path $root 'Tasks.md'); Label = 'No Project'; Container = 'loose' } }

    $pick = {
        param($items, $text)
        $exact = @($items | Where-Object { $_.Name -eq $text })
        if ($exact.Count -eq 1) { return $exact[0] }
        $part = @($items | Where-Object { $_.Name -like "*$text*" })
        if ($part.Count -eq 1) { return $part[0] }
        if ($exact.Count -gt 1 -or $part.Count -gt 1) {
            throw "'$text' is ambiguous: $((@($exact) + @($part) | ForEach-Object { $_.Name } | Select-Object -Unique) -join ', ')"
        }
        return $null
    }
    $projTarget = { param($p, $h) @{ File = $p.File; Label = $p.Name; Heading = $h; Container = 'project'; Project = $p } }
    $areaTarget = { param($a) @{ File = $a.File; Label = $a.Name; TitleIfNew = $a.Name; Container = 'area'; Area = $a } }
    $live = @($Store.Projects | Where-Object { $_.Status -ne 'completed' -and $_.Status -ne 'canceled' })

    if ($n -match '^(.+?)\s*/\s*(.+)$') {
        $left = $Matches[1]; $right = $Matches[2]
        $a = & $pick $Store.Areas $left
        if ($a) {
            $p = & $pick @($live | Where-Object { $_.Area -eq $a.Name }) $right
            if ($p) { return & $projTarget $p $null }
        }
        $p = & $pick $live $left
        if ($p) {
            $h = $p.Headings | Where-Object { $_ -eq $right } | Select-Object -First 1
            if (-not $h) { $h = $right }      # a new heading is created on demand
            return & $projTarget $p $h
        }
        throw "No list matches '$n'."
    }
    $p = & $pick $live $n
    if ($p) { return & $projTarget $p $null }
    $a = & $pick $Store.Areas $n
    if ($a) { return & $areaTarget $a }
    throw "No list matches '$n'. Try: tend projects"
}

function Resolve-TendView($Store, [string]$Name) {
    $n = ('' + $Name).Trim().ToLowerInvariant()
    if ($n -match '^(inbox|today|upcoming|anytime|someday|logbook|trash)$') { return $n }
    $t = Resolve-TendTarget $Store $Name
    if ($t.Container -eq 'project') { return "project:$($t.File)" }
    if ($t.Container -eq 'area') { return "area:$($t.Area.Name)" }
    return 'anytime'
}

# ----------------------------------------------- numbered list printing -----

function Get-TendIndexFile([string]$Root) { return (Join-Path (Join-Path $Root '.tend') 'last-list.txt') }

function Save-TendIndex([string]$Root, $Tasks) {
    # Two lines per listed to-do: its file, then its markdown line.
    $file = Get-TendIndexFile $Root
    $dir = Split-Path -Parent $file
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($t in $Tasks) { $out.Add($t.File); $out.Add($t.Raw) }
    [System.IO.File]::WriteAllLines($file, $out.ToArray(), $script:Utf8NoBom)
}

function Resolve-TendIndex {
    # Maps numbers from the last printed list back to to-dos.
    param($Store, [int[]]$Index)
    $file = Get-TendIndexFile $Store.Root
    if (-not (Test-Path -LiteralPath $file)) { throw 'No list has been shown yet. Run e.g. "tend today" first.' }
    $saved = [System.IO.File]::ReadAllLines($file)
    $count = [int]($saved.Count / 2)
    foreach ($i in $Index) {
        if ($i -lt 1 -or $i -gt $count) { throw "There is no item $i in the last list." }
        $f = $saved[2 * ($i - 1)]; $raw = $saved[2 * ($i - 1) + 1]
        $t = $Store.Tasks | Where-Object { $_.File -eq $f -and $_.Raw -eq $raw } | Select-Object -First 1
        if (-not $t) { throw "Item $i has changed since it was listed. List again and retry." }
        $t
    }
}

function Show-TendList {
    # Prints a view with numbered rows and remembers the numbering.
    param($Store, [string]$View)

    $s = Get-TendStyle
    $rows = Get-TendRows -Store $Store -View $View
    $kind = ($View -split ':')[0]
    $title = Get-TendViewTitle $Store $View
    Write-Host ''
    Write-Host "$($s.Bold)$title$($s.Reset)  $($s.Dim)$(Format-TendToday)$($s.Reset)"
    Write-Host ''
    $listed = New-Object System.Collections.ArrayList
    $sep = ' ' + [char]0x203A + ' '
    foreach ($r in $rows) {
        if ($r.Kind -eq 'header') { Write-Host "$($s.Bold)$($s.Cyan)$($r.Text)$($s.Reset)"; continue }
        if ($r.Kind -eq 'gap') { Write-Host ''; continue }
        if ($r.Kind -eq 'project') {
            $p = $r.Project
            $where = ''; if ($p.Area -and $kind -notlike 'area*') { $where = $p.Area + $sep }
            Write-Host ("     {0}{1}{2}  {3}{4} open{5}" -f $s.Bold, ($where + $p.Name), $s.Reset, $s.Dim, $p.Open, $s.Reset)
            continue
        }
        [void]$listed.Add($r.Task)
        $p = Get-TendTaskParts -Task $r.Task -View $kind
        $line = "{0,3}  " -f $listed.Count
        $body = $p.Mark + ' ' + $p.Title
        if ($r.Task.Status -ne 'open') { $line += $s.Dim + $body + $s.Reset } else { $line += $body }
        if ($p.Extra) { $line += $s.Dim + $p.Extra + $s.Reset }
        if ($p.Tags) { $line += '  ' + $s.Blue + $p.Tags + $s.Reset }
        if ($p.When) { $line += '  ' + $s.Yellow + $p.When + $s.Reset }
        if ($p.Due) { $c = $s.Dim; if ($p.Late) { $c = $s.Red }; $line += '  ' + $c + $p.Due + $s.Reset }
        if ($r.Context) { $line += '  ' + $s.Dim + $r.Context + $s.Reset }
        Write-Host $line
    }
    if ($rows.Count -eq 0) { Write-Host "  $($s.Dim)Nothing here.$($s.Reset)" }
    Write-Host ''
    Save-TendIndex $Store.Root $listed
}

function Show-TendTaskDetail($Task) {
    $s = Get-TendStyle
    $p = Get-TendTaskParts -Task $Task -View ''
    Write-Host ''
    Write-Host "$($p.Mark) $($s.Bold)$($Task.Title)$($s.Reset)"
    $meta = @()
    $ctx = Get-TendContext $Task
    if ($ctx) { $meta += $ctx }
    if ($Task.Heading) { $meta += $Task.Heading }
    if ($p.Tags) { $meta += $p.Tags }
    if ($Task.Someday) { $meta += 'Someday' } elseif ($Task.When) {
        $w = 'when ' + (Format-TendDate $Task.When); if ($Task.Evening) { $w += ' (evening)' }; $meta += $w
    }
    if ($Task.Due) { $meta += 'due ' + (Format-TendDate $Task.Due) }
    if ($Task.Repeat) { $meta += "repeats every $($Task.Repeat)" }
    if ($Task.Done) { $meta += 'done ' + (Format-TendDate $Task.Done) }
    if ($meta.Count) { Write-Host "  $($s.Dim)$($meta -join '   ')$($s.Reset)" }
    foreach ($n in $Task.Notes) { Write-Host "  $n" }
    foreach ($c in $Task.Checklist) {
        $m = [char]0x25E6; if ($c.Done) { $m = [char]0x2022 }
        Write-Host "    $m $($c.Text)"
    }
    Write-Host "  $($s.Dim)$($Task.File):$($Task.Line + 1)$($s.Reset)"
    Write-Host ''
}

function Open-TendEditor([string]$File, [int]$Line = 1) {
    # Opens the markdown file at the to-do, in $VISUAL / $EDITOR when set.
    $editor = $env:VISUAL
    if (-not $editor) { $editor = $env:EDITOR }
    if ($editor) {
        $name = [System.IO.Path]::GetFileNameWithoutExtension(($editor -split ' ')[0])
        if ($name -match '^(vi|vim|nvim|nano|micro|emacs|hx|helix|kak)$') { & $editor "+$Line" $File }
        elseif ($name -match '^(code|codium|cursor)') { & $editor --goto "${File}:$Line" }
        else { & $editor $File }
        return
    }
    if ($env:OS -eq 'Windows_NT') { Invoke-Item -LiteralPath $File; return }
    if (Get-Command nano -ErrorAction SilentlyContinue) { & nano "+$Line" $File; return }
    if (Get-Command vi -ErrorAction SilentlyContinue) { & vi "+$Line" $File; return }
    throw 'Set $env:EDITOR to choose an editor.'
}

# ------------------------------------------------------------- cmdlets -----

function Get-TendTask {
    <#
    .SYNOPSIS
      Returns to-dos as objects.
    .EXAMPLE
      Get-TendTask today
    .EXAMPLE
      Get-TendTask -Tag errand | Sort-Object Due | Format-Table Title, Due, Project
    #>
    [CmdletBinding()]
    param(
        # inbox, today, upcoming, anytime, someday, logbook, trash, or a project / area name. Default: every open to-do.
        [Parameter(Position = 0)][string]$List,
        [string]$Tag,
        [string]$Search,
        [switch]$IncludeCompleted,
        [string]$Root = (Get-TendRoot)
    )
    $store = Get-TendStore -Root $Root
    if ($List) {
        $rows = Get-TendRows -Store $store -View (Resolve-TendView $store $List)
        $tasks = @($rows | Where-Object { $_.Kind -eq 'task' } | ForEach-Object { $_.Task })
    } else {
        $tasks = @($store.Tasks | Where-Object { $_.Container -ne 'trash' })
        if (-not $IncludeCompleted) { $tasks = @($tasks | Where-Object { $_.Status -eq 'open' }) }
    }
    if ($Tag) { $tasks = @($tasks | Where-Object { $_.Tags -contains $Tag.TrimStart('#') }) }
    if ($Search) { $tasks = @($tasks | Where-Object { $_.Title -like "*$Search*" -or ($_.Notes -join ' ') -like "*$Search*" }) }
    $tasks
}

function Add-TendTask {
    <#
    .SYNOPSIS
      Adds a to-do. The text may carry tags and dates: "Call Sam #phone when:tomorrow due:fri".
    .EXAMPLE
      Add-TendTask 'Book flights when:sat #travel' -To Vacation
    .EXAMPLE
      Get-Content ideas.txt | Add-TendTask
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)][string]$Text,
        # inbox (default), tasks, an area, a project, or "Project/Heading".
        [string]$To,
        [string]$When,
        [string]$Due,
        [string[]]$Tag,
        [string[]]$Notes,
        [string]$Root = (Get-TendRoot)
    )
    process {
        $store = Get-TendStore -Root $Root
        $extra = $Text
        if ($When) { $extra += " when:$($When -replace '\s+', '-')" }
        if ($Due) { $extra += " due:$($Due -replace '\s+', '-')" }
        foreach ($t in $Tag) { $extra += ' #' + $t.TrimStart('#') }
        $m = ConvertFrom-TendQuickEntry $extra
        $target = Resolve-TendTarget $store $To
        # A to-do that already has a date isn't "unsorted": keep it out of the Inbox.
        if ($target.Container -eq 'inbox' -and ($m.When -or $m.Someday)) { $target = Resolve-TendTarget $store 'tasks' }
        Add-TendTaskBlock -File $target.File -Meta $m -Heading $target.Heading -Notes $Notes -TitleIfNew $target.TitleIfNew
        Write-Verbose "Added to $($target.Label)"
    }
}

function Set-TendTask {
    <#
    .SYNOPSIS
      Changes a to-do: dates, title, tags, status.
    .EXAMPLE
      Get-TendTask inbox | Set-TendTask -When someday
    .EXAMPLE
      Get-TendTask -Search flights | Set-TendTask -Due 'dec 20' -AddTag urgent
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)][PSTypeName('Tend.Task')]$Task,
        # today, tonight, tomorrow, fri, +3d, dec 25, 2026-12-25, someday, none
        [string]$When,
        [string]$Due,
        [string]$Title,
        [string[]]$AddTag,
        [string[]]$RemoveTag,
        # e.g. 1d, 2w, 1m; "none" stops repeating
        [string]$Repeat,
        [ValidateSet('open', 'done', 'canceled')][string]$Status,
        [string]$Root = (Get-TendRoot)
    )
    process {
        $set = @{}
        $triage = $false
        if ($PSBoundParameters.ContainsKey('When')) {
            $r = Resolve-TendDate $When
            if (-not $r) { throw "Can't read '$When' as a date." }
            $set.When = $r.Date; $set.Someday = $r.Someday; $set.Evening = $r.Evening
            $triage = $true
        }
        if ($PSBoundParameters.ContainsKey('Due')) {
            $r = Resolve-TendDate $Due
            if (-not $r -or $r.Someday) { throw "Can't read '$Due' as a date." }
            $set.Due = $r.Date
        }
        if ($Title) { $set.Title = $Title }
        if ($Status) { $set.Status = $Status }
        if ($PSBoundParameters.ContainsKey('Repeat')) {
            if ($Repeat -match '^(none|off|-)?$') { $set.Repeat = $null }
            elseif ($Repeat -match '^\d+[dwmy]$') { $set.Repeat = $Repeat.ToLowerInvariant() }
            else { throw "Repeat looks like 3d, 2w, 1m or 1y - not '$Repeat'." }
        }
        if ($AddTag -or $RemoveTag) {
            $tags = New-Object 'System.Collections.Generic.List[string]'
            foreach ($t in $Task.Tags) { $tags.Add($t) }
            foreach ($t in $AddTag) { $t = $t.TrimStart('#'); if (-not $tags.Contains($t)) { $tags.Add($t) } }
            foreach ($t in $RemoveTag) { [void]$tags.Remove($t.TrimStart('#')) }
            $set.Tags = $tags.ToArray()
        }
        Update-TendTask -Task $Task -Set $set -Triage:$triage -Root $Root
    }
}

function Complete-TendTask {
    <#
    .SYNOPSIS
      Marks to-dos done (or, with -Undo, open again).
    .EXAMPLE
      Get-TendTask today -Tag errand | Complete-TendTask
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)][PSTypeName('Tend.Task')]$Task,
        [switch]$Undo,
        [string]$Root = (Get-TendRoot)
    )
    process {
        $status = 'done'; if ($Undo) { $status = 'open' }
        Update-TendTask -Task $Task -Set @{ Status = $status } -Root $Root
    }
}

function Move-TendTask {
    <#
    .SYNOPSIS
      Moves to-dos to another list: inbox, tasks, an area, a project or "Project/Heading".
    .EXAMPLE
      Get-TendTask inbox -Tag work | Move-TendTask -To 'Website Redesign/Build'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)][PSTypeName('Tend.Task')]$Task,
        [Parameter(Mandatory = $true, Position = 0)][string]$To,
        [string]$Root = (Get-TendRoot)
    )
    begin { $pending = New-Object System.Collections.ArrayList }
    process { [void]$pending.Add($Task) }
    end {
        # In the order given, so they arrive in the same order they were listed.
        $target = Resolve-TendTarget (Get-TendStore -Root $Root) $To
        foreach ($t in $pending) {
            Move-TendTaskBlock -Task $t -File $target.File -Heading $target.Heading -TitleIfNew $target.TitleIfNew
        }
    }
}

function Remove-TendTask {
    <#
    .SYNOPSIS
      Deletes to-dos. They go to Trash.md; removing from the trash is permanent.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)][PSTypeName('Tend.Task')]$Task,
        [string]$Root = (Get-TendRoot)
    )
    begin { $pending = New-Object System.Collections.ArrayList }
    process { [void]$pending.Add($Task) }
    end {
        foreach ($t in ($pending | Sort-Object -Property File, @{ Expression = { $_.Line }; Descending = $true })) {
            if ($PSCmdlet.ShouldProcess($t.Title, 'Delete to-do')) { Remove-TendTaskBlock -Task $t -Root $Root }
        }
    }
}

function New-TendProject {
    <#
    .SYNOPSIS
      Creates a project (a markdown file), optionally inside an area.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)][string]$Name,
        [string]$Area,
        [string]$Root = (Get-TendRoot)
    )
    Initialize-TendRoot $Root
    if ($Area) {
        $a = (Get-TendStore -Root $Root).Areas | Where-Object { $_.Name -eq $Area } | Select-Object -First 1
        if ($a) { $Area = $a.Name } else { [void](New-TendAreaDir -Name $Area -Root $Root) }
    }
    Get-Item -LiteralPath (New-TendProjectFile -Name $Name -Area $Area -Root $Root)
}

function New-TendArea {
    <#
    .SYNOPSIS
      Creates an area (a folder).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)][string]$Name,
        [string]$Root = (Get-TendRoot)
    )
    Initialize-TendRoot $Root
    Get-Item -LiteralPath (New-TendAreaDir -Name $Name -Root $Root)
}

# ---------------------------------------------------------- dispatcher -----

$script:TendHelp = @'

tend - to-dos in plain markdown

  tend                          open the full-screen app
  tend add <text> [-to <list>]  add a to-do (Inbox unless -to or a date is given)
                                  tend add Call Sam when:tomorrow due:fri -to Work
                                  tend add "Buy stamps #errand"      (quote # and @)
  tend inbox | today | upcoming | anytime | someday | logbook | trash
  tend list <project or area>   show one list           tend projects   show them all
  tend list <area> -all         the area's to-dos plus those inside each of its projects
  tend search <words>           find to-dos             tend tag <tag> [<tag>...]
  tend tags                     every tag in use        tend filters    what is pinned to the sidebar
  tend pin <tag...> [-in <section>]     pin a filter to the app's sidebar (several tags = all of them)
  tend unpin <tag...>           (order and sections live in Filters.md - rearrange it in the app or any editor)
  tend show <n>                 notes, checklist and file location of item n

  The numbers below are the ones printed by the last list:
  tend done <n...>              complete                tend undo <n...>   reopen
  tend cancel <n...>            mark canceled           tend rm <n...>     move to Trash
  tend when <n...> <date>       today, tonight, tomorrow, fri, +3d, dec 25, someday, none
  tend due <n...> <date>        set a deadline (none clears it)
  tend repeat <n...> <1d|2w|1m|none>
  tend move <n...> <list>       inbox, tasks, an area, a project, "Project/Heading"
  tend note <n> <text>          add a note line         tend check <n> <text>  add a checklist item
  tend edit <n>                 open the file in $EDITOR at that to-do

  tend new-project <name> [-in <area>]      tend new-area <name>
  tend rename <project or area> -to <new name>          (quote names that have spaces)
  tend delete-project <name>    tend delete-area <name>  (moved to the .trash folder)
  tend move-project <name> -to <area>       move a project to another area (-to none: no area)
  tend project <name> done | someday | active
  tend sample                   fill an empty store with example data
  tend path                     print the folder the markdown lives in

  Storage: $env:TEND_HOME, or ~/Tend when that isn't set.

'@

function ConvertTo-TendTagQuery([string[]]$Words) {
    # On the command line a bare # starts a comment, so tags may be typed without it.
    return Format-TendFilter ((@($Words | Where-Object { $_ } | ForEach-Object { '#' + $_.TrimStart('#') })) -join ' ')
}

function Split-TendArgs {
    # Splits "3 4 5 some text" into leading item numbers and the remaining text.
    param([string[]]$Items)
    $nums = New-Object 'System.Collections.Generic.List[int]'
    $i = 0
    while ($i -lt $Items.Count -and $Items[$i] -match '^\d+$') { $nums.Add([int]$Items[$i]); $i++ }
    $rest = ''
    if ($i -lt $Items.Count) { $rest = ($Items[$i..($Items.Count - 1)] -join ' ') }
    return @{ Index = $nums.ToArray(); Text = $rest }
}

function Invoke-Tend {
    <#
    .SYNOPSIS
      The `tend` command. Run `tend help` for the list of subcommands.
    #>
    $list = @($args | ForEach-Object { '' + $_ })
    $root = Get-TendRoot
    if ($list.Count -eq 0) { Start-Tend -Root $root; return }

    $cmd = $list[0].ToLowerInvariant()
    $rest = @(); if ($list.Count -gt 1) { $rest = @($list[1..($list.Count - 1)]) }

    # Pull out "-to <list>" (also -in, -p) wherever it appears.
    $to = $null; $words = New-Object 'System.Collections.Generic.List[string]'
    for ($i = 0; $i -lt $rest.Count; $i++) {
        if ($rest[$i] -match '^-(to|in|p|project|a|area)$' -and $i + 1 -lt $rest.Count) { $to = $rest[$i + 1]; $i++ }
        else { $words.Add($rest[$i]) }
    }
    $rest = $words.ToArray()
    $text = $rest -join ' '

    try {
        $store = Get-TendStore -Root $root
        $s = Get-TendStyle
        $say = { param($msg) Write-Host "$($s.Dim)$msg$($s.Reset)" }
        $picked = { param($a) @(Resolve-TendIndex -Store $store -Index $a.Index) }
        $needItems = {
            param($a)
            if ($a.Index.Count -eq 0) { throw "Which item? Give its number from the last list, e.g. tend $cmd 2" }
        }

        switch -Regex ($cmd) {
            '^(help|-h|--help|-\?)$' { Write-Host $script:TendHelp; break }
            '^(ui|app)$' { Start-Tend -Root $root; break }
            '^path$' { Write-Output $root; break }
            '^(add|a)$' {
                if (-not $text) { throw 'Add what? e.g. tend add Buy milk when:today' }
                Add-TendTask -Text $text -To $to -Root $root
                $m = ConvertFrom-TendQuickEntry $text
                $where = (Resolve-TendTarget $store $to).Label
                if ($where -eq 'Inbox' -and ($m.When -or $m.Someday)) { $where = 'No Project' }
                & $say "Added '$($m.Title)' to $where."
                break
            }
            '^(inbox|today|upcoming|anytime|someday|logbook|trash)$' { Show-TendList -Store $store -View $cmd; break }
            '^(list|ls)$' {
                # -all: for an area, include the to-dos inside its projects
                $all = @($rest | Where-Object { $_ -match '^--?all$' }).Count -gt 0
                $name = (@($rest | Where-Object { $_ -notmatch '^--?all$' }) -join ' ')
                if (-not $name) { Show-TendList -Store $store -View 'anytime'; break }
                $view = Resolve-TendView $store $name
                if ($all -and $view -like 'area:*') { $view = 'areaall:' + $view.Substring(5) }
                Show-TendList -Store $store -View $view
                break
            }
            '^projects$' {
                Write-Host ''
                $sep = ' ' + [char]0x203A + ' '
                foreach ($p in $store.Projects) {
                    $name = $p.Name; if ($p.Area) { $name = $p.Area + $sep + $p.Name }
                    $note = "$($p.Open) open"; if ($p.Status -ne 'active') { $note = $p.Status }
                    Write-Host ("  {0}  {1}{2}{3}" -f $name, $s.Dim, $note, $s.Reset)
                }
                foreach ($a in $store.Areas) {
                    if (-not ($store.Projects | Where-Object { $_.Area -eq $a.Name })) {
                        Write-Host ("  {0}  {1}area{2}" -f $a.Name, $s.Dim, $s.Reset)
                    }
                }
                Write-Host ''
                break
            }
            '^(search|find)$' { Show-TendList -Store $store -View "search:$text"; break }
            '^tag$' {
                if (-not $text) { throw 'Which tag? e.g. tend tag errand   (tend tags lists them)' }
                Show-TendList -Store $store -View ('search:' + (ConvertTo-TendTagQuery $rest)); break
            }
            '^tags$' {
                Write-Host ''
                $all = @(Get-TendTags $store)
                foreach ($t in $all) { Write-Host ("  {0,-24} {1}{2}{3}" -f "#$($t.Name)", $s.Dim, $t.Count, $s.Reset) }
                if ($all.Count -eq 0) { Write-Host "  $($s.Dim)No tags yet. Add one by typing #name in a to-do.$($s.Reset)" }
                Write-Host ''
                break
            }
            '^filters$' {
                Write-Host ''
                $open = @(Get-TendLiveTasks $store | Where-Object { $_.Status -eq 'open' })
                foreach ($sec in $store.Sections) {
                    Write-Host "$($s.Bold)$($s.Cyan)$($sec.Name)$($s.Reset)"
                    foreach ($f in $sec.Filters) {
                        $n = @($open | Where-Object { Test-TendFilter $_ $f }).Count
                        Write-Host ("  {0,-24} {1}{2}{3}" -f $f, $s.Dim, $n, $s.Reset)
                    }
                }
                if ($store.Sections.Count -eq 0) { Write-Host "  $($s.Dim)Nothing pinned. Try: tend pin errand$($s.Reset)" }
                Write-Host ''
                break
            }
            '^pin$' {
                if (-not $text) { throw 'Pin what? e.g. tend pin errand -in Contexts' }
                $q = ConvertTo-TendTagQuery $rest
                $where = Add-TendFilter -Root $root -Query $q -Section $to
                & $say "Pinned $q under $where."
                break
            }
            '^unpin$' {
                if (-not $text) { throw 'Unpin what? e.g. tend unpin errand' }
                $q = ConvertTo-TendTagQuery $rest
                Remove-TendFilter -Root $root -Query $q -Section $to
                & $say "Unpinned $q."
                break
            }
            '^show$' {
                $a = Split-TendArgs $rest; & $needItems $a
                foreach ($t in (& $picked $a)) { Show-TendTaskDetail $t }
                break
            }
            '^(done|do|undo|reopen|cancel)$' {
                $a = Split-TendArgs $rest; & $needItems $a
                $status = 'done'
                if ($cmd -match 'undo|reopen') { $status = 'open' } elseif ($cmd -eq 'cancel') { $status = 'canceled' }
                foreach ($t in (& $picked $a)) {
                    Update-TendTask -Task $t -Set @{ Status = $status } -Root $root
                    & $say "$status`: $($t.Title)"
                }
                break
            }
            '^(rm|delete|del)$' {
                $a = Split-TendArgs $rest; & $needItems $a
                foreach ($t in ((& $picked $a) | Sort-Object -Property File, @{ Expression = { $_.Line }; Descending = $true })) {
                    Remove-TendTaskBlock -Task $t -Root $root
                    & $say "deleted: $($t.Title)"
                }
                break
            }
            '^(when|due|repeat)$' {
                $a = Split-TendArgs $rest; & $needItems $a
                if (-not $a.Text) { throw "tend $cmd <n> <value>" }
                foreach ($t in (& $picked $a)) {
                    $p = @{ Task = $t; Root = $root }; $p[$cmd] = $a.Text
                    Set-TendTask @p
                    & $say "$cmd $($a.Text): $($t.Title)"
                }
                break
            }
            '^(move|mv)$' {
                $a = Split-TendArgs $rest; & $needItems $a
                $dest = $a.Text; if ($to) { $dest = $to }
                if (-not $dest) { throw 'Move where? e.g. tend move 2 Work' }
                $target = Resolve-TendTarget $store $dest
                (& $picked $a) | Move-TendTask -To $dest -Root $root
                & $say "Moved $($a.Index.Count) to $($target.Label)."
                break
            }
            '^(note|check)$' {
                $a = Split-TendArgs $rest; & $needItems $a
                if (-not $a.Text) { throw "tend $cmd <n> <text>" }
                $t = (& $picked $a)[0]
                Add-TendChildLine -Task $t -Text $a.Text -Checklist:($cmd -eq 'check')
                & $say "Added to '$($t.Title)'."
                break
            }
            '^edit$' {
                $a = Split-TendArgs $rest; & $needItems $a
                $t = (& $picked $a)[0]
                Open-TendEditor -File $t.File -Line ($t.Line + 1)
                break
            }
            '^new-project$' {
                if (-not $text) { throw 'tend new-project <name> [-in <area>]' }
                $f = New-TendProject -Name $text -Area $to -Root $root
                & $say "Created $($f.FullName)"
                break
            }
            '^new-area$' {
                if (-not $text) { throw 'tend new-area <name>' }
                $f = New-TendArea -Name $text -Root $root
                & $say "Created $($f.FullName)"
                break
            }
            '^rename$' {
                if (-not $text -or -not $to) { throw 'tend rename <project or area> -to <new name>' }
                $t = Resolve-TendTarget $store $text
                if ($t.Container -eq 'project') {
                    $new = Rename-TendProjectFile -Project $t.Project -NewName $to -Root $root
                    & $say "Renamed project $($t.Project.Name) to $([System.IO.Path]::GetFileNameWithoutExtension($new))."
                } elseif ($t.Container -eq 'area') {
                    $new = Rename-TendAreaDir -Area $t.Area -NewName $to -Root $root
                    & $say "Renamed area $($t.Area.Name) to $(Split-Path -Leaf $new)."
                } else { throw "'$text' is not a project or an area." }
                break
            }
            '^move-project$' {
                if (-not $text -or -not $to) { throw 'tend move-project <name> -to <area>     (-to none takes it out of its area)' }
                $t = Resolve-TendTarget $store $text
                if ($t.Container -ne 'project') { throw "'$text' is not a project." }
                $dir = $null; $where = 'no area'
                if ($to -notmatch '^(none|no area|-)$') {
                    $a = @($store.Areas | Where-Object { $_.Name -eq $to })
                    if ($a.Count -ne 1) { $a = @($store.Areas | Where-Object { $_.Name -like "*$to*" }) }
                    if ($a.Count -ne 1) { throw "No single area matches '$to'. Areas: $(($store.Areas | ForEach-Object { $_.Name }) -join ', ')" }
                    $dir = $a[0].Dir; $where = $a[0].Name
                }
                [void](Move-TendProjectFile -Project $t.Project -AreaDir $dir -Root $root)
                & $say "Moved project $($t.Project.Name) to $where."
                break
            }
            '^delete-project$' {
                if (-not $text) { throw 'tend delete-project <name>' }
                $t = Resolve-TendTarget $store $text
                if ($t.Container -ne 'project') { throw "'$text' is not a project." }
                $dest = Move-TendToTrash -Path $t.Project.File -Root $root
                & $say "Deleted project $($t.Project.Name) ($($t.Project.Total) to-dos). Moved to $dest"
                break
            }
            '^delete-area$' {
                if (-not $text) { throw 'tend delete-area <name>' }
                $a = $store.Areas | Where-Object { $_.Name -eq $text } | Select-Object -First 1
                if (-not $a) { throw "No area is called '$text'. (The full name is needed here.)" }
                $dest = Move-TendToTrash -Path $a.Dir -Root $root
                & $say "Deleted area $($a.Name) and everything in it. Moved to $dest"
                break
            }
            '^project$' {
                if ($rest.Count -lt 2 -or $rest[-1] -notmatch '^(done|completed|someday|active|canceled)$') {
                    throw 'tend project <name> done | someday | active'
                }
                $status = $rest[-1].ToLowerInvariant(); if ($status -eq 'done') { $status = 'completed' }
                $name = ($rest[0..($rest.Count - 2)] -join ' ')
                $p = $store.Projects | Where-Object { $_.Name -eq $name } | Select-Object -First 1
                if (-not $p) { $p = $store.Projects | Where-Object { $_.Name -like "*$name*" } | Select-Object -First 1 }
                if (-not $p) { throw "No project matches '$name'." }
                Set-TendProjectStatus -Project $p -Status $status
                & $say "$($p.Name): $status"
                break
            }
            '^sample$' {
                if ($store.Tasks.Count -or $store.Projects.Count -or $store.Areas.Count) {
                    throw "$root already has to-dos in it; the sample only goes into an empty store."
                }
                New-TendSample -Root $root
                & $say "Sample data written to $root"
                break
            }
            default { throw "Unknown command '$cmd'. Try: tend help" }
        }
    } catch {
        Write-Host "tend: $($_.Exception.Message)" -ForegroundColor Red
    }
}

function New-TendSample {
    # Example areas, projects and to-dos, dated relative to today.
    param([string]$Root = (Get-TendRoot))
    Initialize-TendRoot $Root
    $t = Get-TendToday
    $d = { param($n) Add-TendInterval $t "${n}d" }
    $write = {
        param($rel, $lines)
        $path = Join-Path $Root $rel
        $dir = Split-Path -Parent $path
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        [System.IO.File]::WriteAllText($path, (($lines -join "`n") + "`n"), $script:Utf8NoBom)
    }
    & $write 'Inbox.md' @(
        '- [ ] Look into standing desks'
        '- [ ] Reply to Priya about the offsite'
        '  She asked for dates before Friday.'
        '- [ ] Idea: weekly review template #someday-maybe'
    )
    & $write 'Tasks.md' @(
        "- [ ] Renew passport when:$t due:$(& $d 12)"
        '  - [x] Get photos taken'
        '  - [ ] Fill in form'
        '  - [ ] Post it'
        "- [ ] Water the plants when:$t @evening repeat:3d"
        '- [ ] Learn to bake sourdough when:someday'
    )
    & $write 'Work/Work.md' @(
        '# Work'
        ''
        "- [ ] Send timesheet when:$t #admin repeat:1w"
        "- [ ] Book dentist for the team day when:$(& $d 2)"
    )
    & $write 'Work/Website Redesign.md' @(
        '# Website Redesign'
        ''
        'Launch the new marketing site before the end of the quarter.'
        ''
        "- [x] Kickoff call done:$(ConvertTo-TendIso (ConvertTo-TendDate $t).AddDays(-3))"
        "- [ ] Agree on sitemap when:$t #design"
        '  Three options are in the shared folder.'
        ''
        '## Design'
        "- [ ] Homepage mockup when:$(& $d 1) #design"
        "- [ ] Pick typefaces due:$(& $d 5)"
        ''
        '## Build'
        '- [ ] Set up the repository'
        '- [ ] Write deployment script'
    )
    & $write 'Home/Vacation.md' @(
        '# Vacation'
        ''
        "- [ ] Book flights when:$(& $d 3) due:$(& $d 9) #travel"
        '- [ ] Find a cat sitter'
        '- [ ] Buy travel adapter #errand'
    )
}
