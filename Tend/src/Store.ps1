# The markdown store: reading, parsing and rewriting the files.
#
#   <root>/Inbox.md              untriaged to-dos
#   <root>/Tasks.md              to-dos that belong to no project or area
#   <root>/Trash.md              deleted to-dos
#   <root>/Filters.md            pinned filters for the sidebar (see Filters.ps1)
#   <root>/<Project>.md          a project with no area
#   <root>/<Area>/               an area is a folder
#   <root>/<Area>/<Area>.md      to-dos that sit directly in the area
#   <root>/<Area>/<Project>.md   a project inside the area
#
# Inside a file a to-do is a top-level checkbox. Indented lines under it are
# its notes and checklist; "## Heading" lines group to-dos within a project.
#
#   - [ ] Draft sitemap #design when:2026-12-08 due:2026-12-20
#     Notes go here.
#     - [ ] checklist item

$script:Utf8NoBom = New-Object System.Text.UTF8Encoding $false
$script:TaskRx = '^[-*+] \[([ xX\-])\] (.*)$'
$script:HeadingRx = '^#{2,6}\s+(.*?)\s*#*\s*$'
$script:Reserved = @('Inbox', 'Tasks', 'Trash', 'Filters')

# ---------------------------------------------------------------- root -----

function Get-TendRoot {
    if ($script:TendRoot) { return $script:TendRoot }
    if ($env:TEND_HOME) { return $env:TEND_HOME }
    return (Join-Path $HOME 'Tend')
}

function Initialize-TendRoot([string]$Root) {
    if (-not (Test-Path -LiteralPath $Root)) {
        New-Item -ItemType Directory -Path $Root -Force | Out-Null
    }
    $inbox = Join-Path $Root 'Inbox.md'
    if (-not (Test-Path -LiteralPath $inbox)) {
        [System.IO.File]::WriteAllText($inbox, '', $script:Utf8NoBom)
    }
}

function Get-TendSafeName([string]$Name) {
    $n = ($Name -replace '[\\/:*?"<>|#\[\]]', ' ' -replace '\s+', ' ').Trim().TrimEnd('.')
    if ($n -eq '') { throw 'A name is required.' }
    return $n
}

# ------------------------------------------------------------ file i/o -----

function Read-TendFile([string]$Path) {
    $text = ''
    if (Test-Path -LiteralPath $Path) { $text = [System.IO.File]::ReadAllText($Path) }
    $eol = "`n"
    if ($text.Contains("`r`n")) { $eol = "`r`n" }
    $lines = New-Object 'System.Collections.Generic.List[string]'
    if ($text.Length -gt 0) {
        $body = $text.Replace("`r`n", "`n")
        if ($body.EndsWith("`n")) { $body = $body.Substring(0, $body.Length - 1) }
        foreach ($l in $body.Split("`n")) { $lines.Add($l) }
    }
    return @{ Path = $Path; Lines = $lines; Eol = $eol }
}

function Write-TendFile($Doc) {
    $dir = Split-Path -Parent $Doc.Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $text = ''
    if ($Doc.Lines.Count -gt 0) { $text = ($Doc.Lines -join $Doc.Eol) + $Doc.Eol }
    [System.IO.File]::WriteAllText($Doc.Path, $text, $script:Utf8NoBom)
}

function Get-TendBodyStart($Lines) {
    # Index of the first line after YAML frontmatter (0 when there is none).
    if ($Lines.Count -gt 0 -and $Lines[0].Trim() -eq '---') {
        for ($j = 1; $j -lt $Lines.Count; $j++) {
            if ($Lines[$j].Trim() -eq '---') { return $j + 1 }
        }
    }
    return 0
}

function Get-TendFrontmatter($Lines) {
    $fm = @{}
    $end = Get-TendBodyStart $Lines
    for ($j = 1; $j -lt $end - 1; $j++) {
        if ($Lines[$j] -match '^([A-Za-z_][\w\-]*):\s*(.*)$') {
            $fm[$Matches[1].ToLowerInvariant()] = $Matches[2].Trim().Trim('"').Trim("'")
        }
    }
    return $fm
}

function Set-TendFrontmatter($Doc, [string]$Key, $Value) {
    # Sets (or, with $null, removes) one frontmatter key, leaving the rest alone.
    $lines = $Doc.Lines
    $end = Get-TendBodyStart $lines
    if ($end -eq 0) {
        if ($null -eq $Value) { return }
        $lines.InsertRange(0, [string[]]@('---', "${Key}: $Value", '---'))
        return
    }
    for ($j = 1; $j -lt $end - 1; $j++) {
        if ($lines[$j] -match ('^' + [regex]::Escape($Key) + ':')) {
            if ($null -eq $Value) { $lines.RemoveAt($j) } else { $lines[$j] = "${Key}: $Value" }
            if ($end -eq 3 -and $null -eq $Value) { $lines.RemoveRange(0, 2) }   # frontmatter now empty
            return
        }
    }
    if ($null -ne $Value) { $lines.Insert($end - 1, "${Key}: $Value") }
}

# ------------------------------------------------------- line <-> task -----

function ConvertFrom-TendText([string]$Text) {
    # Splits the text after the checkbox into a title and its metadata tokens.
    $m = @{ Title = ''; When = $null; Someday = $false; Evening = $false
            Due = $null; Done = $null; Repeat = $null; Tags = @() }
    $tags = New-Object 'System.Collections.Generic.List[string]'
    $words = New-Object 'System.Collections.Generic.List[string]'
    foreach ($w in ($Text -split '\s+')) {
        if ($w -eq '') { continue }
        if ($w -match '^when:(\d{4}-\d{2}-\d{2})$' -and (Test-TendIso $Matches[1])) { $m.When = $Matches[1]; continue }
        if ($w -eq 'when:someday') { $m.Someday = $true; continue }
        if ($w -match '^due:(\d{4}-\d{2}-\d{2})$' -and (Test-TendIso $Matches[1])) { $m.Due = $Matches[1]; continue }
        if ($w -match '^done:(\d{4}-\d{2}-\d{2})$' -and (Test-TendIso $Matches[1])) { $m.Done = $Matches[1]; continue }
        if ($w -match '^repeat:(\d+[dwmy])$') { $m.Repeat = $Matches[1].ToLowerInvariant(); continue }
        if ($w -eq '@evening') { $m.Evening = $true; continue }
        if ($w -match '^#([\p{L}_][\p{L}\p{N}_/\-]*)$') {
            if (-not $tags.Contains($Matches[1])) { $tags.Add($Matches[1]) }
            continue
        }
        $words.Add($w)
    }
    $m.Title = $words -join ' '
    $m.Tags = $tags.ToArray()
    if ($m.Someday) { $m.When = $null }
    if (-not $m.When) { $m.Evening = $false }
    return $m
}

function ConvertFrom-TendQuickEntry([string]$Text) {
    # Like ConvertFrom-TendText, but forgiving about dates: when:tomorrow,
    # due:fri, when:tonight, when:+3d, due:dec-25, repeat:2w ...
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($w in ($Text -split '\s+')) {
        if ($w -match '^(when|due):(.+)$') {
            $key = $Matches[1].ToLowerInvariant()
            $r = Resolve-TendDate $Matches[2]
            if ($r) {
                if ($key -eq 'when') {
                    if ($r.Someday) { $out.Add('when:someday') }
                    elseif ($r.Date) { $out.Add("when:$($r.Date)"); if ($r.Evening) { $out.Add('@evening') } }
                } elseif ($r.Date) { $out.Add("due:$($r.Date)") }
                continue
            }
        }
        $out.Add($w)
    }
    return ConvertFrom-TendText ($out -join ' ')
}

function ConvertFrom-TendLine([string]$Line) {
    if ($Line -notmatch $script:TaskRx) { return $null }
    $mark = $Matches[1]; $text = $Matches[2]
    $m = ConvertFrom-TendText $text
    $m.Status = 'open'
    if ($mark -eq '-') { $m.Status = 'canceled' } elseif ($mark -ne ' ') { $m.Status = 'done' }
    return $m
}

function ConvertTo-TendText($M) {
    $parts = New-Object 'System.Collections.Generic.List[string]'
    $parts.Add($M.Title)
    foreach ($t in $M.Tags) { $parts.Add("#$t") }
    if ($M.Someday) { $parts.Add('when:someday') }
    elseif ($M.When) { $parts.Add("when:$($M.When)"); if ($M.Evening) { $parts.Add('@evening') } }
    if ($M.Due) { $parts.Add("due:$($M.Due)") }
    if ($M.Repeat) { $parts.Add("repeat:$($M.Repeat)") }
    if ($M.Done -and $M.Status -ne 'open') { $parts.Add("done:$($M.Done)") }
    return ($parts -join ' ').Trim()
}

function ConvertTo-TendLine($M) {
    $mark = ' '
    if ($M.Status -eq 'done') { $mark = 'x' } elseif ($M.Status -eq 'canceled') { $mark = '-' }
    return "- [$mark] " + (ConvertTo-TendText $M)
}

# ------------------------------------------------------------- loading -----

function Get-TendFileTasks {
    # Parses one file. Returns @{ Tasks; Headings; Frontmatter }.
    param($Doc, [string]$Container, [string]$Project, [string]$Area)

    $lines = $Doc.Lines
    $tasks = New-Object System.Collections.ArrayList
    $headings = New-Object 'System.Collections.Generic.List[string]'
    $heading = $null; $inFence = $false; $cur = $null

    for ($i = (Get-TendBodyStart $lines); $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($inFence) { if ($line -match '^(```|~~~)') { $inFence = $false }; continue }
        if ($line -match '^(```|~~~)') { $inFence = $true; $cur = $null; continue }

        if ($line -match $script:TaskRx) {
            $m = ConvertFrom-TendLine $line
            $cur = [pscustomobject]@{
                PSTypeName = 'Tend.Task'
                Title = $m.Title; Status = $m.Status
                When = $m.When; Someday = $m.Someday; Evening = $m.Evening
                Due = $m.Due; Done = $m.Done; Repeat = $m.Repeat; Tags = $m.Tags
                Notes = (New-Object 'System.Collections.Generic.List[string]')
                Checklist = (New-Object System.Collections.ArrayList)
                Project = $Project; Area = $Area; Heading = $heading; Container = $Container
                File = $Doc.Path; Line = $i; EndLine = $i; Raw = $line
            }
            [void]$tasks.Add($cur)
            continue
        }
        if ($line -match $script:HeadingRx) {
            $heading = $Matches[1]; $cur = $null
            if (-not $headings.Contains($heading)) { $headings.Add($heading) }
            continue
        }
        if ($null -eq $cur) { continue }
        if ($line -match '^\s*$') { continue }
        if ($line -match '^\s+[-*+] \[([ xX])\] (.*)$') {
            [void]$cur.Checklist.Add([pscustomobject]@{ Text = $Matches[2]; Done = ($Matches[1] -ne ' '); Line = $i })
            $cur.EndLine = $i
            continue
        }
        if ($line -match '^\s+(\S.*)$') {
            if ($cur.Notes.Count -gt 0 -and $i -gt $cur.EndLine + 1) { $cur.Notes.Add('') }
            $cur.Notes.Add($Matches[1])
            $cur.EndLine = $i
            continue
        }
        $cur = $null      # unindented prose ends the to-do
    }
    return @{ Tasks = $tasks; Headings = $headings; Frontmatter = (Get-TendFrontmatter $lines) }
}

function Get-TendMarkdownFiles([string]$Dir) {
    return @(Get-ChildItem -LiteralPath $Dir -File -Filter '*.md' -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -eq '.md' } | Sort-Object Name)
}

function Get-TendAreaDirs([string]$Root) {
    return @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch '^[._]' } | Sort-Object Name)
}

function Get-TendSignature([string]$Root) {
    # Cheap fingerprint of the store, used to notice edits made outside the app.
    $sb = New-Object System.Text.StringBuilder
    $files = @(Get-TendMarkdownFiles $Root)
    foreach ($d in (Get-TendAreaDirs $Root)) { [void]$sb.Append($d.Name + '/'); $files += @(Get-TendMarkdownFiles $d.FullName) }
    foreach ($f in $files) { [void]$sb.Append("$($f.FullName)|$($f.LastWriteTimeUtc.Ticks)|$($f.Length);") }
    return $sb.ToString()
}

function Get-TendStore {
    # Reads every file under the root into one in-memory picture.
    param([string]$Root = (Get-TendRoot))

    Initialize-TendRoot $Root
    $store = @{
        Root = $Root
        Tasks = (New-Object System.Collections.ArrayList)
        Projects = (New-Object System.Collections.ArrayList)
        Areas = (New-Object System.Collections.ArrayList)
    }

    $load = {
        param($File, $Container, $Project, $Area)
        $parsed = Get-TendFileTasks -Doc (Read-TendFile $File.FullName) -Container $Container -Project $Project -Area $Area
        foreach ($t in $parsed.Tasks) { [void]$store.Tasks.Add($t) }
        if ($Container -eq 'project') {
            $fm = $parsed.Frontmatter
            $status = 'active'
            if ($fm.status -match '^(someday|completed|canceled)$') { $status = $fm.status.ToLowerInvariant() }
            $due = $null; if ($fm.due -and (Test-TendIso $fm.due)) { $due = $fm.due }
            $completed = $null; if ($fm.completed -and (Test-TendIso $fm.completed)) { $completed = $fm.completed }
            [void]$store.Projects.Add([pscustomobject]@{
                PSTypeName = 'Tend.Project'
                Name = $Project; Area = $Area; Status = $status; Due = $due; Completed = $completed
                Open = @($parsed.Tasks | Where-Object { $_.Status -eq 'open' }).Count
                Total = $parsed.Tasks.Count
                Headings = $parsed.Headings; File = $File.FullName
            })
        }
    }

    foreach ($f in (Get-TendMarkdownFiles $Root)) {
        switch ($f.BaseName) {
            'Inbox' { & $load $f 'inbox' $null $null }
            'Tasks' { & $load $f 'loose' $null $null }
            'Trash' { & $load $f 'trash' $null $null }
            'Filters' { }       # pinned filters, not to-dos: see Filters.ps1
            default { & $load $f 'project' $f.BaseName $null }
        }
    }
    foreach ($d in (Get-TendAreaDirs $Root)) {
        [void]$store.Areas.Add([pscustomobject]@{
            PSTypeName = 'Tend.Area'; Name = $d.Name; Dir = $d.FullName
            File = (Join-Path $d.FullName ($d.Name + '.md'))
        })
        foreach ($f in (Get-TendMarkdownFiles $d.FullName)) {
            if ($f.BaseName -eq $d.Name) { & $load $f 'area' $null $d.Name }
            else { & $load $f 'project' $f.BaseName $d.Name }
        }
    }
    $store.Sections = Get-TendFilters -Root $Root
    return $store
}

# ------------------------------------------------------------ mutation -----

function Find-TendBlock($Doc, $Task) {
    # Locates a to-do (and its indented notes/checklist) in a freshly read file.
    $lines = $Doc.Lines
    $start = -1
    if ($Task.Line -lt $lines.Count -and $lines[$Task.Line] -eq $Task.Raw) { $start = $Task.Line }
    else {
        for ($k = 0; $k -lt $lines.Count; $k++) { if ($lines[$k] -eq $Task.Raw) { $start = $k; break } }
    }
    if ($start -lt 0) { throw "'$($Task.Title)' has changed on disk. Reload and try again." }
    $end = $start
    for ($k = $start + 1; $k -lt $lines.Count; $k++) {
        if ($lines[$k] -match '^\s*$') { continue }
        if ($lines[$k] -match '^\s+\S') { $end = $k; continue }
        break
    }
    return @{ Start = $start; End = $end }
}

function Add-TendLines {
    # Appends a block to the end of a section: the top of the file (before the
    # first heading) or, with -Heading, the end of that heading's section.
    param($Doc, [string[]]$Block, [string]$Heading)

    $lines = $Doc.Lines
    $from = Get-TendBodyStart $lines
    $to = $lines.Count

    if ($Heading) {
        $h = -1
        for ($k = $from; $k -lt $lines.Count; $k++) {
            if ($lines[$k] -match $script:HeadingRx -and $Matches[1] -eq $Heading) { $h = $k; break }
        }
        if ($h -lt 0) {
            if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -notmatch '^\s*$') { $lines.Add('') }
            $lines.Add("## $Heading")
            $from = $lines.Count; $to = $lines.Count
        } else {
            $from = $h + 1
            for ($k = $from; $k -lt $lines.Count; $k++) { if ($lines[$k] -match '^#{1,6}\s') { $to = $k; break } }
        }
    } else {
        for ($k = $from; $k -lt $lines.Count; $k++) { if ($lines[$k] -match '^#{2,6}\s') { $to = $k; break } }
    }

    $last = $from - 1
    for ($k = $to - 1; $k -ge $from; $k--) { if ($lines[$k] -notmatch '^\s*$') { $last = $k; break } }
    $at = $last + 1

    $insert = New-Object 'System.Collections.Generic.List[string]'
    $prevIsList = ($last -ge $from) -and ($lines[$last] -match '^(\s+\S|[-*+] )')
    if ($last -ge $from -and -not $prevIsList) {
        # keep one blank line between prose (or the title) and the list
        if ($at -lt $lines.Count -and $lines[$at] -match '^\s*$') { $at++ } else { $insert.Add('') }
    }
    $insert.AddRange([string[]]$Block)
    if ($at -lt $lines.Count -and $lines[$at] -notmatch '^\s*$') { $insert.Add('') }
    $lines.InsertRange($at, $insert)
}

function Get-TendTargetDoc([string]$File, [string]$TitleIfNew) {
    # Opens a destination file, seeding a "# Title" line if it doesn't exist yet.
    $doc = Read-TendFile $File
    if ($TitleIfNew -and -not (Test-Path -LiteralPath $File)) {
        $doc.Lines.Add("# $TitleIfNew"); $doc.Lines.Add('')
    }
    return $doc
}

function Get-TendNextOccurrence($M) {
    # Works out the dates for the next copy of a repeating to-do.
    $today = Get-TendToday
    $next = @{ When = $null; Due = $null }
    if ($M.When) {
        $w = Add-TendInterval $M.When $M.Repeat
        while ($w -le $today) { $w = Add-TendInterval $w $M.Repeat }
        $next.When = $w
        if ($M.Due) {
            $shift = ((ConvertTo-TendDate $w) - (ConvertTo-TendDate $M.When)).Days
            $next.Due = ConvertTo-TendIso (ConvertTo-TendDate $M.Due).AddDays($shift)
        }
    } elseif ($M.Due) {
        $d = Add-TendInterval $M.Due $M.Repeat
        while ($d -le $today) { $d = Add-TendInterval $d $M.Repeat }
        $next.Due = $d
    } else {
        $next.When = Add-TendInterval $today $M.Repeat
    }
    return $next
}

function Update-TendTask {
    <#
      Applies field changes to one to-do and rewrites its line. -Set keys are
      the metadata names: Title, Status, When, Someday, Evening, Due, Repeat,
      Tags, Done. -Text replaces title and metadata from a quick-entry string.
      -Triage moves an Inbox to-do into Tasks.md (it has now been dealt with).
    #>
    param($Task, [hashtable]$Set = @{}, [string]$Text, [switch]$Triage, [string]$Root = (Get-TendRoot))

    $doc = Read-TendFile $Task.File
    $b = Find-TendBlock $doc $Task
    $m = ConvertFrom-TendLine $doc.Lines[$b.Start]
    $was = $m.Status

    if ($Text) {
        $n = ConvertFrom-TendQuickEntry $Text
        foreach ($k in @('Title', 'When', 'Someday', 'Evening', 'Due', 'Repeat', 'Tags')) { $m[$k] = $n[$k] }
    }
    foreach ($k in $Set.Keys) { $m[$k] = $Set[$k] }

    if ($m.Someday) { $m.When = $null }
    if (-not $m.When) { $m.Evening = $false }
    if ($m.Status -eq 'open') { $m.Done = $null }
    elseif (-not $m.Done) { $m.Done = Get-TendToday }
    if (-not $m.Title) { throw 'A to-do needs a title.' }

    # Completing a repeating to-do leaves the finished one behind and adds the next.
    $spawn = $null
    if ($was -eq 'open' -and $m.Status -eq 'done' -and $m.Repeat) {
        $next = Get-TendNextOccurrence $m
        $copy = $m.Clone()
        $copy.Status = 'open'; $copy.Done = $null; $copy.Someday = $false
        $copy.When = $next.When; $copy.Due = $next.Due
        $spawn = New-Object 'System.Collections.Generic.List[string]'
        $spawn.Add((ConvertTo-TendLine $copy))
        for ($k = $b.Start + 1; $k -le $b.End; $k++) {
            $spawn.Add(($doc.Lines[$k] -replace '^(\s+[-*+] )\[[xX]\]', '$1[ ]'))
        }
        $m.Repeat = $null
    }

    $doc.Lines[$b.Start] = ConvertTo-TendLine $m
    if ($spawn) { $doc.Lines.InsertRange($b.End + 1, $spawn) }

    if ($Triage -and $Task.Container -eq 'inbox') {
        $count = $b.End - $b.Start + 1
        if ($spawn) { $count += $spawn.Count }
        $block = $doc.Lines.GetRange($b.Start, $count).ToArray()
        $doc.Lines.RemoveRange($b.Start, $count)
        Write-TendFile $doc
        $dest = Read-TendFile (Join-Path $Root 'Tasks.md')
        Add-TendLines -Doc $dest -Block $block
        Write-TendFile $dest
        return
    }
    Write-TendFile $doc
}

function Move-TendTaskBlock {
    # Moves a to-do, with its notes and checklist, to another file/heading.
    param($Task, [string]$File, [string]$Heading, [string]$TitleIfNew)

    $src = Read-TendFile $Task.File
    $b = Find-TendBlock $src $Task
    $count = $b.End - $b.Start + 1
    $block = $src.Lines.GetRange($b.Start, $count).ToArray()
    $src.Lines.RemoveRange($b.Start, $count)

    $same = ([System.IO.Path]::GetFullPath($File) -eq [System.IO.Path]::GetFullPath($Task.File))
    if ($same) {
        Add-TendLines -Doc $src -Block $block -Heading $Heading
        Write-TendFile $src
        return
    }
    $dest = Get-TendTargetDoc $File $TitleIfNew
    Add-TendLines -Doc $dest -Block $block -Heading $Heading
    Write-TendFile $dest      # write the destination first: a crash duplicates rather than loses
    Write-TendFile $src
}

function Remove-TendTaskBlock {
    # Deleting moves a to-do to Trash.md; deleting from the trash is permanent.
    param($Task, [string]$Root = (Get-TendRoot))
    if ($Task.Container -eq 'trash') {
        $doc = Read-TendFile $Task.File
        $b = Find-TendBlock $doc $Task
        $doc.Lines.RemoveRange($b.Start, $b.End - $b.Start + 1)
        Write-TendFile $doc
        return
    }
    Move-TendTaskBlock -Task $Task -File (Join-Path $Root 'Trash.md')
}

function Add-TendTaskBlock {
    # Writes a new to-do. $Meta comes from ConvertFrom-TendQuickEntry.
    param([string]$File, $Meta, [string]$Heading, [string[]]$Notes, [string]$TitleIfNew)
    if (-not $Meta.Title) { throw 'A to-do needs a title.' }
    if (-not $Meta.Status) { $Meta.Status = 'open' }
    $block = New-Object 'System.Collections.Generic.List[string]'
    $block.Add((ConvertTo-TendLine $Meta))
    foreach ($n in $Notes) { if ($n) { $block.Add('  ' + $n.Trim()) } }
    $doc = Get-TendTargetDoc $File $TitleIfNew
    Add-TendLines -Doc $doc -Block $block.ToArray() -Heading $Heading
    Write-TendFile $doc
}

function Add-TendChildLine {
    # Appends a note line or a checklist item under a to-do.
    param($Task, [string]$Text, [switch]$Checklist)
    $doc = Read-TendFile $Task.File
    $b = Find-TendBlock $doc $Task
    $at = $b.End + 1
    $line = '  ' + $Text.Trim()
    if ($Checklist) { $line = '  - [ ] ' + $Text.Trim() }
    else {
        # notes sit above the checklist
        for ($k = $b.Start + 1; $k -le $b.End; $k++) {
            if ($doc.Lines[$k] -match '^\s+[-*+] \[[ xX]\] ') { $at = $k; break }
        }
    }
    $doc.Lines.Insert($at, $line)
    Write-TendFile $doc
}

function Switch-TendChecklistItem {
    param($Task, [int]$Index)
    $doc = Read-TendFile $Task.File
    $b = Find-TendBlock $doc $Task
    $seen = -1
    for ($k = $b.Start + 1; $k -le $b.End; $k++) {
        if ($doc.Lines[$k] -match '^(\s+[-*+] )\[([ xX])\]( .*)$') {
            $seen++
            if ($seen -eq $Index) {
                $mark = 'x'; if ($Matches[2] -ne ' ') { $mark = ' ' }
                $doc.Lines[$k] = $Matches[1] + "[$mark]" + $Matches[3]
                Write-TendFile $doc
                return
            }
        }
    }
    throw 'Checklist item not found.'
}

function Edit-TendChecklistItem {
    # Rewords (-Text) or removes (-Remove) one checklist item of a to-do.
    param($Task, [int]$Index, [string]$Text, [switch]$Remove)
    $doc = Read-TendFile $Task.File
    $b = Find-TendBlock $doc $Task
    $seen = -1
    for ($k = $b.Start + 1; $k -le $b.End; $k++) {
        if ($doc.Lines[$k] -match '^(\s+[-*+] \[[ xX]\] )(.*)$') {
            $seen++
            if ($seen -ne $Index) { continue }
            if ($Remove) { $doc.Lines.RemoveAt($k) }
            else {
                if (-not $Text.Trim()) { throw 'A checklist item needs some text.' }
                $doc.Lines[$k] = $Matches[1] + $Text.Trim()
            }
            Write-TendFile $doc
            return
        }
    }
    throw 'Checklist item not found.'
}

function Switch-TendTaskOrder {
    # Swaps two to-dos that live in the same file (manual reordering).
    param($Upper, $Lower)
    $doc = Read-TendFile $Upper.File
    $a = Find-TendBlock $doc $Upper
    $b = Find-TendBlock $doc $Lower
    if ($a.End -ge $b.Start) { throw 'Cannot reorder these to-dos.' }
    $aLines = $doc.Lines.GetRange($a.Start, $a.End - $a.Start + 1).ToArray()
    $bLines = $doc.Lines.GetRange($b.Start, $b.End - $b.Start + 1).ToArray()
    $doc.Lines.RemoveRange($b.Start, $bLines.Count)
    $doc.Lines.InsertRange($b.Start, [string[]]$aLines)
    $doc.Lines.RemoveRange($a.Start, $aLines.Count)
    $doc.Lines.InsertRange($a.Start, [string[]]$bLines)
    Write-TendFile $doc
}

function New-TendProjectFile {
    param([string]$Name, [string]$Area, [string]$Root = (Get-TendRoot))
    $name = Get-TendSafeName $Name
    $dir = $Root
    if ($Area) {
        $dir = Join-Path $Root (Get-TendSafeName $Area)
        if ($name -eq (Split-Path -Leaf $dir)) { throw 'A project cannot have the same name as its area.' }
    } elseif ($script:Reserved -contains $name) { throw "'$name' is a reserved name." }
    $file = Join-Path $dir ($name + '.md')
    if (Test-Path -LiteralPath $file) { throw "Project '$name' already exists." }
    $doc = Get-TendTargetDoc $file $name
    Write-TendFile $doc
    return $file
}

function New-TendAreaDir {
    param([string]$Name, [string]$Root = (Get-TendRoot))
    $dir = Join-Path $Root (Get-TendSafeName $Name)
    if (Test-Path -LiteralPath $dir) { throw "Area '$Name' already exists." }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

# ---------------------------------------- renaming and deleting lists -----

function Rename-TendPath([string]$Path, [string]$NewName) {
    # Renames a file or folder in place. A change of capitals only goes via a
    # temporary name, because Windows and macOS see "work" and "Work" as one.
    $old = Split-Path -Leaf $Path
    if ($old -ceq $NewName) { return $Path }
    $parent = Split-Path -Parent $Path
    $dest = Join-Path $parent $NewName
    if ($old -eq $NewName) {
        $tmp = Join-Path $parent ($NewName + '.renaming-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        Move-Item -LiteralPath $Path -Destination $tmp
        Move-Item -LiteralPath $tmp -Destination $dest
        return $dest
    }
    if (Test-Path -LiteralPath $dest) { throw "'$([System.IO.Path]::GetFileNameWithoutExtension($NewName))' already exists." }
    Move-Item -LiteralPath $Path -Destination $dest
    return $dest
}

function Update-TendTitleLine([string]$File, [string]$Old, [string]$New) {
    # Keeps a "# Old name" title at the top of a file in step with a rename.
    if (-not (Test-Path -LiteralPath $File)) { return }
    $doc = Read-TendFile $File
    for ($i = (Get-TendBodyStart $doc.Lines); $i -lt $doc.Lines.Count; $i++) {
        if ($doc.Lines[$i] -match '^\s*$') { continue }
        if ($doc.Lines[$i] -match '^#\s+(.*?)\s*$' -and $Matches[1] -eq $Old) {
            $doc.Lines[$i] = "# $New"
            Write-TendFile $doc
        }
        return      # only the first line of content can be the title
    }
}

function Rename-TendProjectFile {
    # Returns the project's new file path.
    param($Project, [string]$NewName, [string]$Root = (Get-TendRoot))
    $name = Get-TendSafeName $NewName
    if ($Project.Area) { if ($name -eq $Project.Area) { throw 'A project cannot have the same name as its area.' } }
    elseif ($script:Reserved -contains $name) { throw "'$name' is a reserved name." }
    $new = Rename-TendPath $Project.File ($name + '.md')
    Update-TendTitleLine $new $Project.Name $name
    return $new
}

function Rename-TendAreaDir {
    # Renames the folder and the area's own file inside it. Returns the new folder.
    param($Area, [string]$NewName, [string]$Root = (Get-TendRoot))
    $name = Get-TendSafeName $NewName
    if ($name -match '^[._]') { throw 'An area name cannot start with . or _' }
    if ($name -cne $Area.Name -and $name -ne $Area.Name) {
        if (Test-Path -LiteralPath (Join-Path $Root $name)) { throw "'$name' already exists." }
        if (Test-Path -LiteralPath (Join-Path $Area.Dir ($name + '.md'))) {
            throw "A project in $($Area.Name) is already called '$name'. Rename that first."
        }
    }
    if (Test-Path -LiteralPath $Area.File) {
        $file = Rename-TendPath $Area.File ($name + '.md')
        Update-TendTitleLine $file $Area.Name $name
    }
    return (Rename-TendPath $Area.Dir $name)
}

function Move-TendProjectFile {
    # Moves a project into another area's folder, or (no -AreaDir) to the top
    # level where it has no area. Returns the project's new file path.
    param($Project, [string]$AreaDir, [string]$Root = (Get-TendRoot))
    $dir = $Root
    $where = 'the top level'
    if ($AreaDir) {
        $dir = $AreaDir
        $where = Split-Path -Leaf $AreaDir
        if ($Project.Name -eq $where) { throw "A project cannot have the same name as its area ($where). Rename one of them first." }
    } elseif ($script:Reserved -contains $Project.Name) { throw "'$($Project.Name)' is a reserved name outside an area. Rename the project first." }
    $dest = Join-Path $dir (Split-Path -Leaf $Project.File)
    if ([System.IO.Path]::GetFullPath($dest) -eq [System.IO.Path]::GetFullPath($Project.File)) { return $Project.File }
    if (Test-Path -LiteralPath $dest) { throw "There is already a project called '$($Project.Name)' in $where." }
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Move-Item -LiteralPath $Project.File -Destination $dest
    return $dest
}

function Move-TendToTrash {
    # Deleted projects and areas are moved, whole, into <root>/.trash - out of
    # the app's sight but easy to put back. Returns where it went.
    param([string]$Path, [string]$Root = (Get-TendRoot))
    $dir = Join-Path $Root '.trash'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $name = Split-Path -Leaf $Path
    $dest = Join-Path $dir $name
    if (Test-Path -LiteralPath $dest) {
        $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss', $script:Inv)
        if (Test-Path -LiteralPath $Path -PathType Container) { $dest = Join-Path $dir "$name $stamp" }
        else {
            $dest = Join-Path $dir ([System.IO.Path]::GetFileNameWithoutExtension($name) + " $stamp" + [System.IO.Path]::GetExtension($name))
        }
    }
    Move-Item -LiteralPath $Path -Destination $dest
    return $dest
}

function Set-TendProjectStatus {
    # active | someday | completed | canceled, kept in the file's frontmatter.
    param($Project, [string]$Status)
    $doc = Read-TendFile $Project.File
    if ($Status -eq 'active') {
        Set-TendFrontmatter $doc 'status' $null
        Set-TendFrontmatter $doc 'completed' $null
    } else {
        Set-TendFrontmatter $doc 'status' $Status
        if ($Status -eq 'someday') { Set-TendFrontmatter $doc 'completed' $null }
        else { Set-TendFrontmatter $doc 'completed' (Get-TendToday) }
    }
    Write-TendFile $doc
}
