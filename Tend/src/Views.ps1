# Views turn the store into the ordered rows a list shows.
# A row is @{ Kind = 'header' | 'task' | 'project'; Text; Task; Project; Context }.
#
# View ids: inbox, today, upcoming, anytime, someday, logbook, trash,
#           project:<file>, area:<name>, areaall:<name>, search:<query>, section:<name>, tags

function Get-TendContext($Task) {
    $sep = ' ' + [char]0x203A + ' '
    if ($Task.Container -eq 'inbox') { return 'Inbox' }
    if ($Task.Area -and $Task.Project) { return $Task.Area + $sep + $Task.Project }
    if ($Task.Project) { return $Task.Project }
    if ($Task.Area) { return $Task.Area }
    return ''
}

function Get-TendViewTitle($Store, [string]$View) {
    switch -Regex ($View) {
        '^project:(.*)$' {
            $file = $Matches[1]
            $p = $Store.Projects | Where-Object { $_.File -eq $file } | Select-Object -First 1
            if ($p) { return $p.Name }
            return 'Project'
        }
        '^area:(.*)$' { return $Matches[1] }
        '^areaall:(.*)$' { return $Matches[1] }
        '^search:(.*)$' {
            if (Test-TendTagFilter $Matches[1]) { return (Format-TendFilter $Matches[1]) }
            return "Search: $($Matches[1])"
        }
        '^section:(.*)$' { return $Matches[1] }
        default { return $View.Substring(0, 1).ToUpperInvariant() + $View.Substring(1) }
    }
}

function Get-TendRows {
    param($Store, [string]$View)

    $today = Get-TendToday
    $rows = New-Object System.Collections.ArrayList
    $header = { param($text) [void]$rows.Add(@{ Kind = 'header'; Text = $text }) }
    $task = { param($t, $ctx) [void]$rows.Add(@{ Kind = 'task'; Task = $t; Context = $ctx }) }
    $proj = { param($p) [void]$rows.Add(@{ Kind = 'project'; Project = $p }) }

    # To-dos inside finished projects are out of play everywhere but the Logbook.
    $closed = @{}
    $somedayProj = @{}
    foreach ($p in $Store.Projects) {
        if ($p.Status -eq 'completed' -or $p.Status -eq 'canceled') { $closed[$p.File] = $true }
        if ($p.Status -eq 'someday') { $somedayProj[$p.File] = $true }
    }
    $live = @($Store.Tasks | Where-Object { $_.Container -ne 'trash' -and -not $closed[$_.File] })
    # A to-do ticked off today stays put until tomorrow, so a slip is easy to undo.
    $shown = @($live | Where-Object { $_.Status -eq 'open' -or $_.Done -eq $today })

    switch -Regex ($View) {
        '^inbox$' {
            foreach ($t in $shown) {
                if ($t.Container -eq 'inbox' -and -not $t.When -and -not $t.Someday) { & $task $t '' }
            }
        }
        '^today$' {
            $mine = @($shown | Where-Object {
                    ($_.When -and $_.When -le $today) -or
                    ($_.Due -and $_.Due -le $today -and -not $_.Someday)
                })
            foreach ($t in $mine) { if (-not $t.Evening) { & $task $t (Get-TendContext $t) } }
            $eve = @($mine | Where-Object { $_.Evening })
            if ($eve.Count) { & $header 'This Evening'; foreach ($t in $eve) { & $task $t (Get-TendContext $t) } }
        }
        '^upcoming$' {
            $byDay = @{}
            foreach ($t in $live) {
                if ($t.Status -ne 'open') { continue }
                $day = $null
                if ($t.When -and $t.When -gt $today) { $day = $t.When }
                elseif (-not $t.When -and $t.Due -and $t.Due -gt $today) { $day = $t.Due }
                if (-not $day) { continue }
                if (-not $byDay.ContainsKey($day)) { $byDay[$day] = New-Object System.Collections.ArrayList }
                [void]$byDay[$day].Add($t)
            }
            foreach ($day in ($byDay.Keys | Sort-Object)) {
                & $header (Format-TendDayHeader $day)
                foreach ($t in $byDay[$day]) { & $task $t (Get-TendContext $t) }
            }
        }
        '^anytime$' {
            $mine = @($shown | Where-Object {
                    -not $_.Someday -and -not ($_.When -and $_.When -gt $today) -and
                    -not $somedayProj[$_.File] -and ($_.Container -ne 'inbox' -or $_.When)
                })
            foreach ($t in $mine) { if (-not $t.Project -and -not $t.Area) { & $task $t '' } }
            $group = {
                param($title, $items)
                if (@($items).Count) { & $header $title; foreach ($t in $items) { & $task $t '' } }
            }
            foreach ($p in ($Store.Projects | Where-Object { -not $_.Area })) {
                & $group $p.Name @($mine | Where-Object { $_.File -eq $p.File })
            }
            foreach ($a in $Store.Areas) {
                & $group $a.Name @($mine | Where-Object { $_.Container -eq 'area' -and $_.Area -eq $a.Name })
                foreach ($p in ($Store.Projects | Where-Object { $_.Area -eq $a.Name })) {
                    & $group ($a.Name + ' ' + [char]0x203A + ' ' + $p.Name) @($mine | Where-Object { $_.File -eq $p.File })
                }
            }
        }
        '^someday$' {
            foreach ($t in $shown) { if ($t.Someday) { & $task $t (Get-TendContext $t) } }
            $sp = @($Store.Projects | Where-Object { $_.Status -eq 'someday' })
            if ($sp.Count) { & $header 'Projects'; foreach ($p in $sp) { & $proj $p } }
        }
        '^logbook$' {
            $items = New-Object System.Collections.ArrayList
            foreach ($t in $Store.Tasks) {
                if ($t.Container -ne 'trash' -and $t.Status -ne 'open') {
                    [void]$items.Add(@{ Date = ('' + $t.Done); Task = $t })
                }
            }
            foreach ($p in $Store.Projects) {
                if ($closed[$p.File]) { [void]$items.Add(@{ Date = ('' + $p.Completed); Project = $p }) }
            }
            $last = $null
            foreach ($it in ($items | Sort-Object -Property @{ Expression = { $_.Date }; Descending = $true })) {
                $label = 'Earlier'
                if ($it.Date) {
                    $d = ConvertTo-TendDate $it.Date
                    $delta = ((ConvertTo-TendDate $today) - $d).Days
                    if ($delta -eq 0) { $label = 'Today' }
                    elseif ($delta -eq 1) { $label = 'Yesterday' }
                    else { $label = $d.ToString('MMMM yyyy', $script:Inv) }
                }
                if ($label -ne $last) { & $header $label; $last = $label }
                if ($it.Task) { & $task $it.Task (Get-TendContext $it.Task) } else { & $proj $it.Project }
            }
        }
        '^trash$' {
            foreach ($t in $Store.Tasks) { if ($t.Container -eq 'trash') { & $task $t '' } }
        }
        '^project:(.*)$' {
            $file = $Matches[1]
            $p = $Store.Projects | Where-Object { $_.File -eq $file } | Select-Object -First 1
            if (-not $p) { break }
            # A finished project shows everything it held, done or not.
            $mine = @($shown | Where-Object { $_.File -eq $file })
            if ($closed[$file]) { $mine = @($Store.Tasks | Where-Object { $_.File -eq $file }) }
            foreach ($t in $mine) { if (-not $t.Heading) { & $task $t '' } }
            foreach ($h in $p.Headings) {
                & $header $h
                foreach ($t in $mine) { if ($t.Heading -eq $h) { & $task $t '' } }
            }
        }
        '^area:(.*)$' {
            $name = $Matches[1]
            foreach ($t in $shown) { if ($t.Container -eq 'area' -and $t.Area -eq $name) { & $task $t '' } }
            $ps = @($Store.Projects | Where-Object { $_.Area -eq $name -and -not $closed[$_.File] })
            if ($ps.Count) { & $header 'Projects'; foreach ($p in $ps) { & $proj $p } }
        }
        '^areaall:(.*)$' {
            # Everything in the area at once: its own to-dos, then each project
            # followed by the to-dos inside it (their heading shown alongside).
            $name = $Matches[1]
            foreach ($t in $shown) { if ($t.Container -eq 'area' -and $t.Area -eq $name) { & $task $t '' } }
            foreach ($p in ($Store.Projects | Where-Object { $_.Area -eq $name -and -not $closed[$_.File] })) {
                if ($rows.Count) { [void]$rows.Add(@{ Kind = 'gap' }) }
                & $proj $p
                foreach ($t in $shown) { if ($t.File -eq $p.File) { & $task $t ('' + $t.Heading) } }
            }
        }
        '^search:(.*)$' {
            $q = $Matches[1].Trim()
            if ($q -eq '') { break }
            $hits = @($Store.Tasks | Where-Object { $_.Container -ne 'trash' -and (Test-TendFilter $_ $q) })
            foreach ($t in $hits) { if ($t.Status -eq 'open') { & $task $t (Get-TendContext $t) } }
            $old = @($hits | Where-Object { $_.Status -ne 'open' })
            if ($old.Count) { & $header 'Completed'; foreach ($t in $old) { & $task $t (Get-TendContext $t) } }
        }
        '^section:(.*)$' {
            # Every filter pinned in the section, one group each.
            $name = $Matches[1]
            $sec = $Store.Sections | Where-Object { $_.Name -eq $name } | Select-Object -First 1
            if (-not $sec) { break }
            foreach ($f in $sec.Filters) {
                & $header $f
                foreach ($t in $shown) { if (Test-TendFilter $t $f) { & $task $t (Get-TendContext $t) } }
            }
        }
        '^tags$' {
            foreach ($tag in (Get-TendTags $Store)) {
                & $header "#$($tag.Name)"
                foreach ($t in $shown) { if ($t.Tags -contains $tag.Name) { & $task $t (Get-TendContext $t) } }
            }
        }
    }
    # Within each group, finished to-dos sink below the open ones (keeping their
    # order otherwise). This is only how the list is shown; the file isn't touched.
    # The Trash is left in file order.
    if ($View -ne 'trash') {
        $out = New-Object System.Collections.ArrayList
        $done = New-Object System.Collections.ArrayList
        foreach ($r in $rows) {
            if ($r.Kind -eq 'task') {
                if ($r.Task.Status -eq 'open') { [void]$out.Add($r) } else { [void]$done.Add($r) }
                continue
            }
            foreach ($d in $done) { [void]$out.Add($d) }
            $done.Clear()
            [void]$out.Add($r)
        }
        foreach ($d in $done) { [void]$out.Add($d) }
        $rows = $out
    }
    return , $rows.ToArray()
}

function Get-TendTaskParts {
    # The display pieces of a to-do, shared by the CLI listing and the TUI.
    param($Task, [string]$View)

    $today = Get-TendToday
    $mark = [string][char]0x25CB                                  # open circle
    if ($Task.Status -eq 'done') { $mark = [string][char]0x25CF }       # filled circle
    elseif ($Task.Status -eq 'canceled') { $mark = [string][char]0xD7 } # multiplication sign

    $extra = ''
    if ($Task.Checklist.Count) {
        $n = @($Task.Checklist | Where-Object { $_.Done }).Count
        $extra += " ($n/$($Task.Checklist.Count))"
    }
    if ($Task.Notes.Count) { $extra += ' ' + [char]0xB6 }               # pilcrow: has notes
    if ($Task.Repeat) { $extra += " ~$($Task.Repeat)" }

    $when = ''
    if ($Task.Status -ne 'open') { if ($Task.Done -ne $today) { $when = Format-TendDate $Task.Done } }
    elseif ($Task.Someday) { if ($View -ne 'someday') { $when = 'Someday' } }
    elseif ($Task.When) {
        if ($Task.When -le $today) {
            if ($View -ne 'today') { $when = '* Today' }
            elseif ($Task.When -lt $today) { $when = Format-TendDate $Task.When }
        } elseif ($View -ne 'upcoming') { $when = Format-TendDate $Task.When }
    }

    $due = ''; $late = $false
    if ($Task.Due -and $Task.Status -eq 'open') {
        $due = 'due ' + (Format-TendDate $Task.Due)
        $late = ($Task.Due -le $today)
    }
    return @{
        Mark = $mark; Title = $Task.Title; Extra = $extra
        Tags = (@($Task.Tags | ForEach-Object { "#$_" }) -join ' ')
        When = $when; Due = $due; Late = $late
    }
}
