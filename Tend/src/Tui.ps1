# The full-screen app: a sidebar of lists on the left, the to-dos on the right.
#
# All drawing goes through $S.Write and all input through $S.ReadKey, so the
# whole interface can be driven by a script (see tests/) as well as a terminal.

# --------------------------------------------------------------- state -----

function New-TendUiState([string]$Root) {
    return @{
        Root = $Root; Store = $null; Sig = ''
        Sidebar = @(); SideIndex = 1; SideKey = ''; SideScroll = 0
        View = 'today'; Back = $null; Searched = $false; Rows = @(); RowIndex = 0; Scroll = 0
        Focus = 'list'; Expanded = @{}; Folded = (Read-TendUiFolded $Root)
        Message = ''; Prompt = $null; Overlay = $null; Quit = $false
        Interactive = $true
        Style = (Get-TendStyle)
        ReadKey = { [Console]::ReadKey($true) }
        KeyAvailable = { [Console]::KeyAvailable }
        Write = { param($text) [Console]::Out.Write($text) }
        Size = { @{ W = [Console]::WindowWidth; H = [Console]::WindowHeight } }
    }
}

function Get-TendUiFoldFile([string]$Root) { return (Join-Path (Join-Path $Root '.tend') 'folded.txt') }

function Read-TendUiFolded([string]$Root) {
    # Which sidebar headings are folded shut, remembered between runs.
    $folded = @{}
    $file = Get-TendUiFoldFile $Root
    if (Test-Path -LiteralPath $file) {
        foreach ($line in [System.IO.File]::ReadAllLines($file)) { if ($line) { $folded[$line] = $true } }
    }
    return $folded
}

function Save-TendUiFolded($S) {
    $file = Get-TendUiFoldFile $S.Root
    $dir = Split-Path -Parent $file
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllLines($file, [string[]]@($S.Folded.Keys | Sort-Object), $script:Utf8NoBom)
}

function Open-TendUiFold($S, [string]$Key) {
    # Unfolds a heading, e.g. because something was just put under it.
    if ($S.Folded[$Key]) { $S.Folded.Remove($Key); Save-TendUiFolded $S }
}

function Get-TendUiKey($Row) {
    # A stable name for a row, used to keep the cursor on it across reloads.
    if (-not $Row) { return '' }
    switch ($Row.Kind) {
        'task' { return "t|$($Row.Task.File)|$($Row.Task.Title)" }
        'check' { return "c|$($Row.Task.File)|$($Row.Task.Title)|$($Row.Index)" }
        'project' { return "p|$($Row.Project.File)" }
    }
    return ''
}

function Test-TendUiSelectable($Row) {
    return ($Row -and ($Row.Kind -eq 'task' -or $Row.Kind -eq 'check' -or $Row.Kind -eq 'project'))
}

function Sync-TendUi {
    # Reloads the markdown, then rebuilds the sidebar and the current list.
    param($S, [string]$SelectKey)

    if (-not $SelectKey) { $SelectKey = Get-TendUiKey $S.Rows[$S.RowIndex] }
    $S.Store = Get-TendStore -Root $S.Root
    $S.Sig = Get-TendSignature $S.Root
    $store = $S.Store

    $count = {
        param($view)
        $r = Get-TendRows -Store $store -View $view
        @($r | Where-Object { $_.Kind -eq 'task' -and $_.Task.Status -eq 'open' }).Count
    }
    $side = New-Object System.Collections.ArrayList
    $add = {
        param($kind, $label, $view, $indent, $n, $extra)
        $item = @{ Kind = $kind; Label = $label; View = $view; Indent = $indent; Count = $n; Key = "$kind|$view"
                   Bold = ($kind -eq 'area' -or $kind -eq 'section' -or $kind -eq 'tags') }
        if ($extra) { foreach ($name in $extra.Keys) { $item[$name] = $extra[$name] } }
        [void]$side.Add($item)
    }
    $gap = { [void]$side.Add(@{ Kind = 'gap' }) }
    & $add 'smart' 'Inbox' 'inbox' 0 (& $count 'inbox')
    & $add 'smart' 'Today' 'today' 0 (& $count 'today')
    & $add 'smart' 'Upcoming' 'upcoming' 0 0
    & $add 'smart' 'Anytime' 'anytime' 0 0
    & $add 'smart' 'Someday' 'someday' 0 0
    & $add 'smart' 'Logbook' 'logbook' 0 0
    & $add 'smart' 'Trash' 'trash' 0 0

    # Below the built-in lists the sidebar has three zones, each under a labelled
    # rule: pinned filters, projects, tags. A heading inside a zone can be folded.
    $rule = { param($label) & $gap; [void]$side.Add(@{ Kind = 'rule'; Label = $label }) }
    $head = {
        # adds a foldable heading; returns $true when its items should be listed
        param($kind, $label, $view, $hidden, $extra)
        $x = @{ Folded = [bool]$S.Folded["$kind|$view"]; Hidden = $hidden }
        if ($extra) { foreach ($name in $extra.Keys) { $x[$name] = $extra[$name] } }
        & $add $kind $label $view 0 0 $x
        return (-not $x.Folded)
    }

    # pinned filters, in the sections and order Filters.md gives them
    $open = @(Get-TendLiveTasks $store | Where-Object { $_.Status -eq 'open' })
    if ($store.Sections.Count) { & $rule 'Filters' }
    foreach ($sec in $store.Sections) {
        if (-not (& $head 'section' $sec.Name "section:$($sec.Name)" $sec.Filters.Count @{ Section = $sec.Name })) { continue }
        foreach ($f in $sec.Filters) {
            $n = @($open | Where-Object { Test-TendFilter $_ $f }).Count
            & $add 'filter' $f "search:$f" 1 $n @{ Section = $sec.Name; Query = $f; Key = "filter|$($sec.Name)|$f" }
        }
    }

    $live = @($store.Projects | Where-Object { $_.Status -eq 'active' -or $_.Status -eq 'someday' })
    $loose = @($live | Where-Object { -not $_.Area })
    if ($loose.Count -or $store.Areas.Count) { & $rule 'Projects' }
    foreach ($p in $loose) { & $add 'project' $p.Name "project:$($p.File)" 0 $p.Open }
    foreach ($a in $store.Areas) {
        $mine = @($live | Where-Object { $_.Area -eq $a.Name })
        if (-not (& $head 'area' $a.Name "area:$($a.Name)" $mine.Count)) { continue }
        foreach ($p in $mine) { & $add 'project' $p.Name "project:$($p.File)" 1 $p.Open }
    }

    # every tag in use
    $tags = @(Get-TendTags $store)
    if ($tags.Count) {
        & $rule 'Tags'
        if (& $head 'tags' 'All tags' 'tags' $tags.Count) {
            foreach ($t in $tags) { & $add 'tag' "#$($t.Name)" "search:#$($t.Name)" 1 $t.Count }
        }
    }
    $S.Sidebar = $side.ToArray()

    # If the list being shown has vanished (file renamed or deleted), fall back.
    if ($S.View -match '^project:(.*)$') {
        $file = $Matches[1]
        if (-not ($store.Projects | Where-Object { $_.File -eq $file })) { $S.View = 'today' }
    } elseif ($S.View -match '^area:(.*)$') {
        $name = $Matches[1]
        if (-not ($store.Areas | Where-Object { $_.Name -eq $name })) { $S.View = 'today' }
    } elseif ($S.View -match '^section:(.*)$') {
        $name = $Matches[1]
        if (-not ($store.Sections | Where-Object { $_.Name -eq $name })) { $S.View = 'today' }
    } elseif ($S.View -eq 'tags' -and $tags.Count -eq 0) { $S.View = 'today' }
    Set-TendUiSideIndex $S

    Update-TendUiRows $S $SelectKey
}

function Update-TendUiRows {
    # Builds the visible rows: the view's rows plus gaps and any expanded details.
    param($S, [string]$SelectKey)

    # An area can be shown as a summary or, after v, with every project's to-dos listed.
    $view = $S.View
    if ($view -match '^area:(.*)$' -and $S.Folded['view|area-all']) { $view = "areaall:$($Matches[1])" }
    $base = Get-TendRows -Store $S.Store -View $view
    $rows = New-Object System.Collections.ArrayList
    foreach ($r in $base) {
        if ($r.Kind -eq 'header' -and $rows.Count -gt 0) { [void]$rows.Add(@{ Kind = 'gap' }) }
        [void]$rows.Add($r)
        if ($r.Kind -ne 'task') { continue }
        $t = $r.Task
        if (-not $S.Expanded["$($t.File)|$($t.Title)"]) { continue }
        foreach ($n in $t.Notes) { [void]$rows.Add(@{ Kind = 'note'; Text = $n }) }
        for ($i = 0; $i -lt $t.Checklist.Count; $i++) {
            [void]$rows.Add(@{ Kind = 'check'; Task = $t; Index = $i; Item = $t.Checklist[$i] })
        }
        if ($t.Notes.Count -eq 0 -and $t.Checklist.Count -eq 0) {
            [void]$rows.Add(@{ Kind = 'note'; Text = 'No notes yet.  N adds a note, c a checklist item, o opens the file.' })
        }
    }
    $S.Rows = $rows.ToArray()

    $index = -1
    if ($SelectKey) {
        # a to-do can appear under several groups: take the copy nearest the cursor
        for ($i = 0; $i -lt $S.Rows.Count; $i++) {
            if ((Get-TendUiKey $S.Rows[$i]) -ne $SelectKey) { continue }
            if ($index -lt 0 -or [Math]::Abs($i - $S.RowIndex) -lt [Math]::Abs($index - $S.RowIndex)) { $index = $i }
        }
    }
    if ($index -lt 0) {
        # Stay near where the cursor was: first selectable row at or after it, else before it.
        $start = [Math]::Max(0, [Math]::Min($S.RowIndex, $S.Rows.Count - 1))
        for ($i = $start; $i -lt $S.Rows.Count; $i++) { if (Test-TendUiSelectable $S.Rows[$i]) { $index = $i; break } }
        if ($index -lt 0) { for ($i = $start; $i -ge 0; $i--) { if (Test-TendUiSelectable $S.Rows[$i]) { $index = $i; break } } }
    }
    if ($index -lt 0) { $index = 0 }
    $S.RowIndex = $index
}

function Set-TendUiSideIndex($S) {
    # Points the sidebar cursor at the entry for the current view. Two entries
    # can show the same view (a tag and a pinned copy of it), so the entry's
    # own key is tried first.
    $S.SideIndex = -1
    for ($i = 0; $i -lt $S.Sidebar.Count; $i++) {
        $it = $S.Sidebar[$i]
        if ($it.View -and $it.Key -eq $S.SideKey -and $it.View -eq $S.View) { $S.SideIndex = $i; return }
    }
    for ($i = 0; $i -lt $S.Sidebar.Count; $i++) {
        if ($S.Sidebar[$i].View -eq $S.View) { $S.SideIndex = $i; $S.SideKey = $S.Sidebar[$i].Key; return }
    }
    $S.SideKey = ''
}

function Set-TendUiView($S, [string]$View, [string]$SelectKey, [string]$SideKey) {
    if ($View -ne $S.View) { $S.Back = $S.View; $S.Scroll = 0; $S.RowIndex = 0 }
    $S.View = $View
    $S.Searched = $false
    $S.SideKey = $SideKey
    Set-TendUiSideIndex $S
    Update-TendUiRows $S $SelectKey
}

function Get-TendUiSideItem($S) {
    if ($S.SideIndex -ge 0 -and $S.SideIndex -lt $S.Sidebar.Count) { return $S.Sidebar[$S.SideIndex] }
    return $null
}

function Read-TendUiSection {
    # Asks which sidebar section to use; offers to make a new one.
    param($S, [string]$Title, [string]$Except)
    $opts = New-Object System.Collections.ArrayList
    $names = @($S.Store.Sections | ForEach-Object { $_.Name })
    # "Pinned" is always on offer, even while it is empty and so not in the sidebar
    if ($names -notcontains $script:DefaultSection) { $names = @($script:DefaultSection) + $names }
    foreach ($name in $names) {
        if ($name -ne $Except) { [void]$opts.Add(@{ Label = $name; Value = $name }) }
    }
    [void]$opts.Add(@{ Label = 'New section...'; Value = '*new*' })
    $pick = Read-TendUiChoice $S $Title $opts.ToArray()
    if ($pick -eq '*new*') { $pick = Read-TendUiLine $S 'New section' }
    return $pick
}

function Move-TendUiCursor($S, [int]$Delta) {
    if ($S.Focus -eq 'side') {
        $i = $S.SideIndex
        $step = 1; if ($Delta -lt 0) { $step = -1 }
        for ($n = 0; $n -lt [Math]::Abs($Delta); $n++) {
            $j = $i + $step
            while ($j -ge 0 -and $j -lt $S.Sidebar.Count -and -not $S.Sidebar[$j].View) { $j += $step }
            if ($j -lt 0 -or $j -ge $S.Sidebar.Count) { break }
            $i = $j
        }
        if ($i -ge 0 -and $i -ne $S.SideIndex) { Set-TendUiView $S $S.Sidebar[$i].View '' $S.Sidebar[$i].Key }
        return
    }
    $i = $S.RowIndex
    $step = 1; if ($Delta -lt 0) { $step = -1 }
    for ($n = 0; $n -lt [Math]::Abs($Delta); $n++) {
        $j = $i + $step
        while ($j -ge 0 -and $j -lt $S.Rows.Count -and -not (Test-TendUiSelectable $S.Rows[$j])) { $j += $step }
        if ($j -lt 0 -or $j -ge $S.Rows.Count) { break }
        $i = $j
    }
    $S.RowIndex = $i
}

# ------------------------------------------------------------- drawing -----

function Format-TendFit([string]$Text, [int]$Width) {
    if ($Width -le 0) { return '' }
    if ($Text.Length -gt $Width) { return $Text.Substring(0, $Width - 1) + [char]0x2026 }
    return $Text.PadRight($Width)
}

function Format-TendSegments {
    # Joins (text, style) pairs into one styled string no wider than $Width.
    param($Segs, [int]$Width, $Style, [switch]$Plain)
    $sb = New-Object System.Text.StringBuilder
    $used = 0
    foreach ($seg in $Segs) {
        $text = [string]$seg[0]
        if ($text.Length -eq 0) { continue }
        $room = $Width - $used
        if ($room -le 0) { break }
        $cut = $false
        if ($text.Length -gt $room) { $text = $text.Substring(0, $room - 1) + [char]0x2026; $cut = $true }
        if ($Plain -or -not $seg[1]) { [void]$sb.Append($text) }
        else { [void]$sb.Append($seg[1]).Append($text).Append($Style.Reset) }
        $used += $text.Length
        if ($cut) { break }
    }
    return @{ Text = $sb.ToString(); Length = $used }
}

function Get-TendUiRowLine {
    # One line of the list pane, exactly $Width columns wide.
    param($S, $Row, [int]$Width, [bool]$Selected)

    $st = $S.Style
    $kind = ($S.View -split ':')[0]
    $left = New-Object System.Collections.ArrayList
    $right = New-Object System.Collections.ArrayList

    switch ($Row.Kind) {
        'gap' { return ''.PadRight($Width) }
        'header' { [void]$left.Add(@($Row.Text, ($st.Bold + $st.Cyan))) }
        'empty' { [void]$left.Add(@("  $($Row.Text)", $st.Dim)) }
        'note' { [void]$left.Add(@("      $($Row.Text)", $st.Dim)) }
        'check' {
            $m = [char]0x25E6; $c = ''
            if ($Row.Item.Done) { $m = [char]0x2022; $c = $st.Dim }
            [void]$left.Add(@("      $m $($Row.Item.Text)", $c))
        }
        'project' {
            $p = $Row.Project
            $name = $p.Name
            if ($p.Area -and $kind -ne 'area') { $name = $p.Area + ' ' + [char]0x203A + ' ' + $p.Name }
            [void]$left.Add(@("  $([char]0xBB) $name", $st.Bold))
            $note = "$($p.Open) open"
            if ($p.Status -ne 'active') { $note = $p.Status }
            [void]$right.Add(@($note, $st.Dim))
        }
        'task' {
            $t = $Row.Task
            $p = Get-TendTaskParts -Task $t -View $kind
            $c = ''; if ($t.Status -ne 'open') { $c = $st.Dim }
            [void]$left.Add(@("  $($p.Mark) $($p.Title)", $c))
            if ($p.Extra) { [void]$left.Add(@($p.Extra, $st.Dim)) }
            if ($p.Tags) { [void]$left.Add(@("  $($p.Tags)", $st.Blue)) }
            if ($Row.Context) { [void]$right.Add(@($Row.Context, $st.Dim)) }
            if ($p.When) { [void]$right.Add(@($p.When, $st.Yellow)) }
            if ($p.Due) { $dc = $st.Dim; if ($p.Late) { $dc = $st.Red }; [void]$right.Add(@($p.Due, $dc)) }
        }
    }

    # Right-hand details get two spaces between them and give way to the title.
    $rlen = 0
    foreach ($seg in $right) { $rlen += ([string]$seg[0]).Length + 2 }
    if ($rlen -gt 0 -and $rlen -gt [int]($Width / 2) -and $Row.Context) {
        $right.RemoveAt(0)
        $rlen = 0; foreach ($seg in $right) { $rlen += ([string]$seg[0]).Length + 2 }
    }
    if ($rlen -gt $Width - 12) { $right.Clear(); $rlen = 0 }

    $l = Format-TendSegments -Segs $left -Width ($Width - $rlen) -Style $st -Plain:$Selected
    $line = $l.Text + ''.PadRight($Width - $rlen - $l.Length)
    foreach ($seg in $right) {
        if ($Selected -or -not $seg[1]) { $line += '  ' + $seg[0] }
        else { $line += '  ' + $seg[1] + $seg[0] + $st.Reset }
    }
    if ($Selected) { return $st.Rev + $line + $st.Reset }
    return $line
}

function Get-TendUiHints($S) {
    if ($S.Prompt) { return ' enter save   esc cancel' }
    if ($S.Overlay) { return ' ' + $S.Overlay.Hint }
    $item = Get-TendUiSideItem $S
    $kind = ''; if ($item) { $kind = $item.Kind }
    if ($S.Focus -eq 'side') {
        if ($kind -eq 'filter') { return ' ? help   p unpin   J/K reorder   m move to section   r edit   S new section   q quit' }
        if ($kind -eq 'section') { return ' ? help   space fold   J/K reorder   r rename   D delete section   S new section   q quit' }
        if ($kind -eq 'area') { return ' ? help   v every to-do / summary   space fold   r rename   D delete   n new to-do   P new project   q quit' }
        if ($kind -eq 'project') { return ' ? help   r rename   m move to area   D delete   enter open   n new to-do   P new project   q quit' }
        if ($kind -eq 'tags') { return ' ? help   space fold   enter open   n new to-do   P new project   A new area   / search   q quit' }
        if ($kind -eq 'tag') { return ' ? help   p pin to the top   enter open   S new section   / search   q quit' }
        return ' ? help   up/down choose list   enter open   n new to-do   P new project   A new area   / search   q quit'
    }
    if ($S.View -like 'area:*') { return ' ? help   v every to-do / summary   n new   space done   t today   w when   m move   r edit   q quit' }
    if ($S.View -like 'search:*' -and $kind -ne 'filter') { return ' ? help   p pin this filter   n new   space done   t today   w when   d deadline   m move   r edit   q quit' }
    return ' ? help   n new   space done   t today   e evening   w when   d deadline   m move   r edit   q quit'
}

function Get-TendFrame {
    # Renders the whole screen as an array of lines.
    param($S)

    $st = $S.Style
    $size = & $S.Size
    $W = [int]$size.W - 1          # leave the last column alone: no accidental wrapping
    $H = [int]$size.H
    if ($W -lt 50 -or $H -lt 10) { return @('Tend needs a window of at least 51 x 10.') }

    $SW = [Math]::Max(20, [Math]::Min(30, [int]($W / 4)))
    $LW = $W - $SW - 3
    $wide = [bool]($S.Overlay -and $S.Overlay.Wide)      # the help page takes the whole width
    if ($wide) { $LW = $W }
    $bodyH = $H - 4
    $lines = New-Object 'System.Collections.Generic.List[string]'

    # title bar
    $date = Format-TendToday
    $shown = $S.Root
    if ($HOME -and $shown.StartsWith($HOME)) { $shown = '~' + $shown.Substring($HOME.Length) }
    $rootText = Format-TendFit ('  ' + $shown) ($W - 6 - $date.Length - 1)
    $lines.Add($st.Bold + ' Tend' + $st.Reset + $st.Dim + $rootText + ' ' + $date + $st.Reset)
    $lines.Add($st.Dim + ''.PadRight($W, [char]0x2500) + $st.Reset)

    # sidebar
    if ($S.SideIndex -ge 0) {
        if ($S.SideIndex -lt $S.SideScroll) { $S.SideScroll = $S.SideIndex }
        if ($S.SideIndex -ge $S.SideScroll + $bodyH) { $S.SideScroll = $S.SideIndex - $bodyH + 1 }
    }
    $S.SideScroll = [Math]::Max(0, [Math]::Min($S.SideScroll, [Math]::Max(0, $S.Sidebar.Count - $bodyH)))
    $sideLines = New-Object 'System.Collections.Generic.List[string]'
    for ($r = 0; $r -lt $bodyH; $r++) {
        $i = $S.SideScroll + $r
        if ($i -lt $S.Sidebar.Count -and $S.Sidebar[$i].Kind -eq 'rule') {
            $dash = [string][char]0x2500
            $text = (' ' + $dash + $dash + ' ' + $S.Sidebar[$i].Label + ' ').PadRight($SW, [char]0x2500)
            $sideLines.Add($st.Dim + (Format-TendFit $text $SW) + $st.Reset); continue
        }
        if ($i -ge $S.Sidebar.Count -or -not $S.Sidebar[$i].View) { $sideLines.Add(''.PadRight($SW)); continue }
        $it = $S.Sidebar[$i]
        $n = ''; if ($it.Count -gt 0) { $n = "$($it.Count) " }
        if ($it.Folded -and $it.Hidden -gt 0) { $n = "+ $($it.Hidden) " }
        $label = Format-TendFit (' ' + ('  ' * $it.Indent) + $it.Label) ($SW - $n.Length - 1)
        $sel = ($i -eq $S.SideIndex)
        if ($sel -and $S.Focus -eq 'side') { $sideLines.Add($st.Rev + $label + ' ' + $n + $st.Reset) }
        elseif ($sel) { $sideLines.Add($st.Bold + $st.Cyan + $label + $st.Reset + ' ' + $st.Dim + $n + $st.Reset) }
        elseif ($it.Bold) { $sideLines.Add($st.Bold + $label + $st.Reset + ' ' + $st.Dim + $n + $st.Reset) }
        else { $sideLines.Add($label + ' ' + $st.Dim + $n + $st.Reset) }
    }

    # list pane: a title, a blank line, then the rows (or an overlay)
    $pane = New-Object 'System.Collections.Generic.List[string]'
    $viewH = $bodyH - 2
    if ($S.Overlay) {
        $otitle = $S.Overlay.Title; if ($wide) { $otitle = ' ' + $otitle }
        $pane.Add($st.Bold + (Format-TendFit $otitle $LW) + $st.Reset)
        $pane.Add(''.PadRight($LW))
        $items = @($S.Overlay.Lines)
        $top = 0
        if ($S.Overlay.Top) { $top = [Math]::Max(0, [Math]::Min([int]$S.Overlay.Top, $items.Count - $viewH)); $S.Overlay.Top = $top }
        elseif ($S.Overlay.Index -ge $viewH) { $top = $S.Overlay.Index - $viewH + 1 }
        for ($r = 0; $r -lt $viewH; $r++) {
            $i = $top + $r
            if ($i -ge $items.Count) { $pane.Add(''.PadRight($LW)); continue }
            $text = Format-TendFit ('  ' + $items[$i]) $LW
            if ($i -eq $S.Overlay.Index) { $pane.Add($st.Rev + $text + $st.Reset) }
            elseif ($wide -and $items[$i] -match '^\S') { $pane.Add($st.Bold + $st.Cyan + $text + $st.Reset) }      # a section title
            else { $pane.Add($text) }
        }
    } else {
        $title = Get-TendViewTitle $S.Store $S.View
        $sub = ''
        if ($S.View -like 'area:*') {
            $sub = 'summary  (v shows every to-do)'
            if ($S.Folded['view|area-all']) { $sub = 'every to-do  (v shows the summary)' }
        }
        if ($S.View -match '^project:(.*)$') {
            $file = $Matches[1]
            $p = $S.Store.Projects | Where-Object { $_.File -eq $file } | Select-Object -First 1
            if ($p) {
                if ($p.Area) { $sub = $p.Area }
                if ($p.Status -ne 'active') { $sub = ($sub + '   ' + $p.Status).Trim() }
                if ($p.Due) { $sub = ($sub + '   due ' + (Format-TendDate $p.Due)).Trim() }
            }
        }
        $head = Format-TendSegments -Segs @(@($title, $st.Bold), @("   $sub", $st.Dim)) -Width $LW -Style $st
        $pane.Add($head.Text + ''.PadRight($LW - $head.Length))
        $pane.Add(''.PadRight($LW))

        $rows = $S.Rows
        if ($rows.Count -eq 0) {
            $none = 'Nothing here.  Press n to add a to-do.'
            if ($S.View -like 'section:*') { $none = 'No filters here yet.  Open a tag and press p, or move a pinned filter here with m.' }
            $rows = @(@{ Kind = 'empty'; Text = $none })
        }
        # keep the cursor in view, and any header just above it
        if ($S.RowIndex -lt $S.Scroll) { $S.Scroll = $S.RowIndex }
        if ($S.RowIndex -ge $S.Scroll + $viewH) { $S.Scroll = $S.RowIndex - $viewH + 1 }
        while ($S.Scroll -gt 0 -and -not (Test-TendUiSelectable $rows[$S.Scroll - 1]) -and ($S.RowIndex - $S.Scroll + 1) -lt $viewH) { $S.Scroll-- }
        $S.Scroll = [Math]::Max(0, [Math]::Min($S.Scroll, [Math]::Max(0, $rows.Count - 1)))
        for ($r = 0; $r -lt $viewH; $r++) {
            $i = $S.Scroll + $r
            if ($i -ge $rows.Count) { $pane.Add(''.PadRight($LW)); continue }
            $sel = ($i -eq $S.RowIndex -and $S.Focus -eq 'list' -and (Test-TendUiSelectable $rows[$i]))
            $pane.Add((Get-TendUiRowLine -S $S -Row $rows[$i] -Width $LW -Selected $sel))
        }
    }

    $bar = $st.Dim + ' ' + [char]0x2502 + ' ' + $st.Reset
    for ($r = 0; $r -lt $bodyH; $r++) {
        if ($wide) { $lines.Add($pane[$r]) } else { $lines.Add($sideLines[$r] + $bar + $pane[$r]) }
    }

    # status / prompt line, then key hints
    if ($S.Prompt) {
        $label = ' ' + $S.Prompt.Label + ': '
        $text = $S.Prompt.Text
        $room = $W - $label.Length - 1
        $pos = $S.Prompt.Pos
        $from = 0
        if ($pos -ge $room) { $from = $pos - $room + 1 }      # scroll long input sideways
        $vis = $text.Substring($from, [Math]::Min($room, $text.Length - $from))
        $c = $pos - $from
        $under = ' '; $after = ''
        if ($c -lt $vis.Length) { $under = $vis.Substring($c, 1); $after = $vis.Substring($c + 1) }
        $lines.Add($st.Bold + $label + $st.Reset + $vis.Substring(0, $c) + $st.Rev + $under + $st.Reset + $after)
    } else {
        $lines.Add($st.Yellow + (Format-TendFit (' ' + $S.Message) $W) + $st.Reset)
    }
    $lines.Add($st.Dim + (Format-TendFit (Get-TendUiHints $S) $W) + $st.Reset)
    return $lines.ToArray()
}

function Write-TendFrame($S) {
    $e = [string][char]27
    $lines = Get-TendFrame $S
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("$e[H")
    for ($i = 0; $i -lt $lines.Count; $i++) {
        [void]$sb.Append($lines[$i]).Append("$e[0m$e[K")
        if ($i -lt $lines.Count - 1) { [void]$sb.Append("`r`n") }
    }
    [void]$sb.Append("$e[J")
    & $S.Write $sb.ToString()
}

# --------------------------------------------------------------- input -----

function Read-TendUiLine {
    # A one-line editor on the status line. Returns the text, or $null on Esc.
    param($S, [string]$Label, [string]$Initial = '')

    $text = $Initial
    $pos = $text.Length
    try {
        while ($true) {
            $S.Prompt = @{ Label = $Label; Text = $text; Pos = $pos }
            Write-TendFrame $S
            $k = & $S.ReadKey
            $ctrl = (($k.Modifiers -band [ConsoleModifiers]::Control) -ne 0)
            switch ($k.Key) {
                'Enter' { return $text.Trim() }
                'Escape' { return $null }
                'Backspace' { if ($pos -gt 0) { $text = $text.Remove($pos - 1, 1); $pos-- }; continue }
                'Delete' { if ($pos -lt $text.Length) { $text = $text.Remove($pos, 1) }; continue }
                'LeftArrow' { if ($pos -gt 0) { $pos-- }; continue }
                'RightArrow' { if ($pos -lt $text.Length) { $pos++ }; continue }
                'Home' { $pos = 0; continue }
                'End' { $pos = $text.Length; continue }
            }
            if ($ctrl) {
                if ($k.Key -eq 'U') { $text = $text.Substring($pos); $pos = 0 }
                elseif ($k.Key -eq 'A') { $pos = 0 }
                elseif ($k.Key -eq 'E') { $pos = $text.Length }
                elseif ($k.Key -eq 'C') { return $null }
                continue
            }
            if ([int]$k.KeyChar -ge 32 -and [int]$k.KeyChar -ne 127) { $text = $text.Insert($pos, [string]$k.KeyChar); $pos++ }
        }
    } finally { $S.Prompt = $null }
}

function Read-TendUiChoice {
    # A type-to-filter picker shown over the list. $Options: @{ Label; Value }.
    param($S, [string]$Title, $Options)

    $query = ''; $index = 0
    try {
        while ($true) {
            $shown = @($Options | Where-Object { $_.Label.IndexOf($query, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 })
            if ($index -ge $shown.Count) { $index = [Math]::Max(0, $shown.Count - 1) }
            $S.Overlay = @{
                Title = "$Title  $query"; Index = $index
                Lines = @($shown | ForEach-Object { $_.Label })
                Hint = 'type to filter   up/down choose   enter confirm   esc cancel'
            }
            Write-TendFrame $S
            $k = & $S.ReadKey
            switch ($k.Key) {
                'Enter' { if ($shown.Count) { return $shown[$index].Value }; return $null }
                'Escape' { return $null }
                'UpArrow' { if ($index -gt 0) { $index-- }; continue }
                'DownArrow' { if ($index -lt $shown.Count - 1) { $index++ }; continue }
                'Backspace' { if ($query.Length) { $query = $query.Substring(0, $query.Length - 1) }; $index = 0; continue }
            }
            if ((($k.Modifiers -band [ConsoleModifiers]::Control) -ne 0)) { if ($k.Key -eq 'C') { return $null }; continue }
            if ([int]$k.KeyChar -ge 32 -and [int]$k.KeyChar -ne 127) { $query += [string]$k.KeyChar; $index = 0 }
        }
    } finally { $S.Overlay = $null }
}

function Get-TendUiHelpLines {
    # Every key the app understands. Keep this in step with Invoke-TendUiKey,
    # Read-TendUiLine and Read-TendUiChoice: the tests check the common ones.
    return @(
        'Moving around'
        '  up / down, j / k       move the cursor'
        '  PgUp / PgDn            move ten rows'
        '  Home / End             first / last row'
        '  tab                    switch between the sidebar and the list'
        '  left / right, h / l    go to the sidebar / go to the list'
        '  enter                  in the sidebar: go into the list'
        '                         on a to-do: show or hide its notes and checklist'
        '                         on a project row: open the project'
        '  esc                    in a list: to the sidebar; after a search: go back'
        '  1 - 7                  Inbox Today Upcoming Anytime Someday Logbook Trash'
        '  /                      search; #tag finds a tag, #a #b to-dos with both'
        '  ctrl+r, ctrl+l, F5     reload the files'
        '  ?                      this page                q, ctrl+c    quit'
        ''
        'To-dos  (cursor on a to-do in the list)'
        '  n                      new to-do in the list being shown'
        '                         e.g. Call Sam #phone when:fri due:dec-20 repeat:1w'
        '  space, x               complete / reopen'
        '  X                      cancel'
        '  r                      edit title, tags and dates in one line'
        '  t / e                  do it today / this evening'
        '  s / a                  someday / anytime (no date)'
        '  w                      when: tomorrow, fri, +3d, dec 25, someday, none ...'
        '  d                      deadline (none clears it)'
        '  R                      repeat: 1d, 2w, 1m, 1y, none'
        '  m                      move to another list (type to filter)'
        '  J / K                  move down / up among its neighbours'
        '  N / c                  add a note / add a checklist item'
        '  o                      open the markdown file in $EDITOR at this to-do'
        '  D, delete              delete (to the Trash; from the Trash, for good)'
        ''
        'Checklist items  (press enter on a to-do to show them)'
        '  space, x, enter        tick / untick'
        '  r                      reword'
        '  D, delete              remove, for good'
        ''
        'Projects and areas'
        '  P / A                  new project (in the area being shown) / new area'
        '  C                      complete or reopen the project being shown'
        '  v                      in an area: summary <-> every to-do in its projects'
        '  With the sidebar cursor on a project or area (or on a project row):'
        '    r                    rename'
        '    m                    move a project to another area, or to no area'
        '    D, delete            delete (moved to the .trash folder, not destroyed)'
        ''
        'Tags and pinned filters'
        '  A filter is one or more #tags (#home #weekend = both) and optional words.'
        '  p                      pin the tag or search being shown / unpin it'
        '  S                      new sidebar section (plain s works in the sidebar)'
        '  space, x               on a sidebar heading: fold / unfold'
        '  With the sidebar cursor on a pinned filter:'
        '    J / K                move down / up (hops sections at the edge)'
        '    m                    move to another section'
        '    r                    edit the filter'
        '    p, D, delete         unpin'
        '  With the sidebar cursor on a section name:'
        '    J / K                move the section down / up'
        '    r                    rename'
        '    D, delete            delete the section and unpin its filters'
        ''
        'While typing  (new to-do, search, rename ...)'
        '  enter / esc            save / cancel'
        '  left / right           move within the text     Home / End   start / end'
        '  backspace / delete     erase'
        '  ctrl+u                 erase back to the start'
        '  ctrl+a / ctrl+e        jump to the start / end'
        '  In a picker (move to ...): type to filter, up / down to choose, enter, esc'
    )
}

function Show-TendUiHelp($S) {
    # The help page takes the whole width and scrolls; the title says how much
    # more there is, so nobody has to guess that it continues.
    $lines = Get-TendUiHelpLines
    $top = 0
    try {
        while ($true) {
            $size = & $S.Size
            $page = [Math]::Max(1, [int]$size.H - 6)             # rows of help that fit
            $max = [Math]::Max(0, $lines.Count - $page)
            $top = [Math]::Max(0, [Math]::Min($top, $max))
            $title = "Keys   lines $($top + 1)-$([Math]::Min($lines.Count, $top + $page)) of $($lines.Count)"
            if ($top -lt $max) { $title += '   -- more below: press down or PgDn --' }
            elseif ($max -gt 0) { $title += '   -- end --' }
            $S.Overlay = @{
                Title = $title; Index = -1; Wide = $true
                Lines = @($lines | Select-Object -Skip $top)
                Hint = 'down / up, PgDn / PgUp, space, Home / End scroll   any other key closes'
            }
            Write-TendFrame $S
            $k = & $S.ReadKey
            $c = [string]$k.KeyChar
            if ($k.Key -eq 'DownArrow' -or $c -ceq 'j') { $top++ }
            elseif ($k.Key -eq 'UpArrow' -or $c -ceq 'k') { $top-- }
            elseif ($k.Key -eq 'PageDown' -or $k.Key -eq 'Spacebar') { $top += $page - 1 }
            elseif ($k.Key -eq 'PageUp') { $top -= $page - 1 }
            elseif ($k.Key -eq 'Home') { $top = 0 }
            elseif ($k.Key -eq 'End') { $top = $max }
            else { break }
        }
    } finally { $S.Overlay = $null }
}

function Get-TendUiNewTarget($S) {
    # Where "n" puts a new to-do, and which date it gets, depends on the list.
    $root = $S.Root
    $t = @{ File = (Join-Path $root 'Inbox.md'); Heading = $null; TitleIfNew = $null; Set = @{} }
    $tasks = (Join-Path $root 'Tasks.md')
    switch -Regex ($S.View) {
        '^today$' { $t.File = $tasks; $t.Set = @{ When = (Get-TendToday) } }
        '^upcoming$' { $t.File = $tasks; $t.Set = @{ When = (Add-TendInterval (Get-TendToday) '1d') } }
        '^anytime$' { $t.File = $tasks }
        '^someday$' { $t.File = $tasks; $t.Set = @{ Someday = $true } }
        '^project:(.*)$' {
            $t.File = $Matches[1]
            $row = $S.Rows[$S.RowIndex]
            if ($row -and $row.Task -and $S.Focus -eq 'list') { $t.Heading = $row.Task.Heading }
        }
        '^area:(.*)$' {
            $name = $Matches[1]
            $a = $S.Store.Areas | Where-Object { $_.Name -eq $name } | Select-Object -First 1
            if ($a) { $t.File = $a.File; $t.TitleIfNew = $a.Name }
            # With every to-do showing, a new one joins the project the cursor is in.
            $row = $S.Rows[$S.RowIndex]
            if ($S.Folded['view|area-all'] -and $S.Focus -eq 'list' -and $row) {
                if ($row.Task -and $row.Task.Project) { $t.File = $row.Task.File; $t.Heading = $row.Task.Heading; $t.TitleIfNew = $null }
                elseif ($row.Kind -eq 'project') { $t.File = $row.Project.File; $t.TitleIfNew = $null }
            }
        }
    }
    return $t
}

function Get-TendUiMoveOptions($S) {
    $sep = ' ' + [char]0x203A + ' '
    $opts = New-Object System.Collections.ArrayList
    [void]$opts.Add(@{ Label = 'Inbox'; Value = @{ File = (Join-Path $S.Root 'Inbox.md') } })
    [void]$opts.Add(@{ Label = 'No Project'; Value = @{ File = (Join-Path $S.Root 'Tasks.md') } })
    $addProject = {
        param($p)
        $name = $p.Name; if ($p.Area) { $name = $p.Area + $sep + $p.Name }
        [void]$opts.Add(@{ Label = $name; Value = @{ File = $p.File } })
        foreach ($h in $p.Headings) { [void]$opts.Add(@{ Label = $name + $sep + $h; Value = @{ File = $p.File; Heading = $h } }) }
    }
    $live = @($S.Store.Projects | Where-Object { $_.Status -eq 'active' -or $_.Status -eq 'someday' })
    foreach ($p in ($live | Where-Object { -not $_.Area })) { & $addProject $p }
    foreach ($a in $S.Store.Areas) {
        [void]$opts.Add(@{ Label = $a.Name; Value = @{ File = $a.File; TitleIfNew = $a.Name } })
        foreach ($p in ($live | Where-Object { $_.Area -eq $a.Name })) { & $addProject $p }
    }
    return $opts.ToArray()
}

function Invoke-TendUiEditor($S, [string]$File, [int]$Line) {
    $e = [string][char]27
    if ($S.Interactive) {
        & $S.Write "$e[?25h$e[?1049l"
        [Console]::TreatControlCAsInput = $false
    }
    try { Open-TendEditor -File $File -Line $Line }
    finally {
        if ($S.Interactive) {
            [Console]::TreatControlCAsInput = $true
            & $S.Write "$e[?1049h$e[?25l$e[2J"
        }
    }
}

function Invoke-TendUiUnpin($S, $Item) {
    Remove-TendFilter -Root $S.Root -Query $Item.Query -Section $Item.Section
    $left = Get-TendFilters -Root $S.Root
    if (Find-TendFilterSection $left $Item.Section) {
        $S.View = "section:$($Item.Section)"; $S.SideKey = "section|section:$($Item.Section)"
    } else {
        # its section went with it: stay on the same to-dos, with the cursor on the tag under Tags
        $S.View = "search:$($Item.Query)"; $S.SideKey = ''
    }
    Sync-TendUi $S
    if ($S.SideIndex -lt 0) { Set-TendUiView $S 'today' }
    $S.Message = "Unpinned $($Item.Query)."
}

function Invoke-TendUiKey {
    # Handles one key press in the main screen.
    param($S, [System.ConsoleKeyInfo]$K)

    $S.Message = ''
    $ctrl = (($K.Modifiers -band [ConsoleModifiers]::Control) -ne 0)
    $ch = [string]$K.KeyChar
    if ($ctrl) { $ch = '' }
    $row = $null
    if ($S.Focus -eq 'list' -and $S.Rows.Count) { $row = $S.Rows[$S.RowIndex] }
    $task = $null
    if ($row -and ($row.Kind -eq 'task' -or $row.Kind -eq 'check')) { $task = $row.Task }
    $taskKey = ''
    if ($task) { $taskKey = "t|$($task.File)|$($task.Title)" }
    $today = Get-TendToday
    $needTask = { if (-not $task) { $S.Message = 'Select a to-do first (tab switches to the list).'; return $false }; return $true }

    try {
        # ---- keys that work everywhere
        switch ($K.Key) {
            'UpArrow' { Move-TendUiCursor $S -1; return }
            'DownArrow' { Move-TendUiCursor $S 1; return }
            'PageUp' { Move-TendUiCursor $S -10; return }
            'PageDown' { Move-TendUiCursor $S 10; return }
            'Home' { Move-TendUiCursor $S -100000; return }
            'End' { Move-TendUiCursor $S 100000; return }
            'Tab' { if ($S.Focus -eq 'side') { $S.Focus = 'list' } else { $S.Focus = 'side' }; return }
            'LeftArrow' { $S.Focus = 'side'; if ($S.SideIndex -lt 0) { Set-TendUiView $S 'today' }; return }
            'RightArrow' { $S.Focus = 'list'; return }
            'F5' { Sync-TendUi $S; $S.Message = 'Reloaded.'; return }
            'Escape' {
                if ($S.Searched -and $S.Back) { Set-TendUiView $S $S.Back }
                elseif ($S.Focus -eq 'list') { $S.Focus = 'side'; if ($S.SideIndex -lt 0) { Set-TendUiView $S 'today' } }
                return
            }
            'Enter' {
                if ($S.Focus -eq 'side') { $S.Focus = 'list'; return }
                if (-not $row) { return }
                if ($row.Kind -eq 'project') { Set-TendUiView $S "project:$($row.Project.File)"; return }
                if ($row.Kind -eq 'check') { Switch-TendChecklistItem -Task $task -Index $row.Index; Sync-TendUi $S; return }
                if ($row.Kind -eq 'task') {
                    $key = "$($task.File)|$($task.Title)"
                    if ($S.Expanded[$key]) { $S.Expanded.Remove($key) } else { $S.Expanded[$key] = $true }
                    Update-TendUiRows $S $taskKey
                }
                return
            }
            'Delete' { $ch = 'D' }
            'Spacebar' { $ch = 'x' }
        }
        if ($ctrl) {
            if ($K.Key -eq 'C') { $S.Quit = $true }
            elseif ($K.Key -eq 'R' -or $K.Key -eq 'L') { Sync-TendUi $S; $S.Message = 'Reloaded.' }
            return
        }

        switch -CaseSensitive ($ch) {
            'q' { $S.Quit = $true; return }
            'j' { Move-TendUiCursor $S 1; return }
            'k' { Move-TendUiCursor $S -1; return }
            'h' { $S.Focus = 'side'; if ($S.SideIndex -lt 0) { Set-TendUiView $S 'today' }; return }
            'l' { $S.Focus = 'list'; return }
            '?' { Show-TendUiHelp $S; return }
            { $_ -match '^[1-7]$' } {
                Set-TendUiView $S @('inbox', 'today', 'upcoming', 'anytime', 'someday', 'logbook', 'trash')[[int]$ch - 1]
                return
            }
            'v' {
                if ($S.View -notlike 'area:*') { $S.Message = 'v is for areas: it switches between a summary and every to-do in the area''s projects.'; return }
                if ($S.Folded['view|area-all']) { $S.Folded.Remove('view|area-all') } else { $S.Folded['view|area-all'] = $true }
                Save-TendUiFolded $S
                $S.Scroll = 0
                Update-TendUiRows $S (Get-TendUiKey $S.Rows[$S.RowIndex])
                return
            }
            '/' {
                $q = Read-TendUiLine $S 'Search'
                if ($q) { Set-TendUiView $S "search:$q"; $S.Focus = 'list'; $S.Searched = $true }
                return
            }

            # ---- creating things
            'n' {
                $text = Read-TendUiLine $S 'New to-do'
                if (-not $text) { return }
                $m = ConvertFrom-TendQuickEntry $text
                $target = Get-TendUiNewTarget $S
                if (-not $m.When -and -not $m.Someday) { foreach ($name in $target.Set.Keys) { $m[$name] = $target.Set[$name] } }
                if ($S.View -match '^search:(.*)$' -and (Test-TendTagFilter $Matches[1])) {
                    # a to-do made while looking at a tag gets that tag
                    $have = New-Object 'System.Collections.Generic.List[string]'
                    foreach ($tag in $m.Tags) { $have.Add($tag) }
                    foreach ($w in ($Matches[1].Trim() -split '\s+')) {
                        $tag = $w.TrimStart('#')
                        if ($m.Tags -notcontains $tag) { $have.Add($tag) }
                    }
                    $m.Tags = $have.ToArray()
                }
                $file = $target.File
                if ($file -eq (Join-Path $S.Root 'Inbox.md') -and ($m.When -or $m.Someday)) { $file = Join-Path $S.Root 'Tasks.md' }
                Add-TendTaskBlock -File $file -Meta $m -Heading $target.Heading -TitleIfNew $target.TitleIfNew
                $S.Focus = 'list'
                Sync-TendUi $S "t|$file|$($m.Title)"
                if ((Get-TendUiKey $S.Rows[$S.RowIndex]) -ne "t|$file|$($m.Title)") { $S.Message = "Added '$($m.Title)' (it belongs in another list)." }
                return
            }
            'P' {
                $name = Read-TendUiLine $S 'New project'
                if (-not $name) { return }
                $area = $null
                if ($S.View -match '^area:(.*)$') { $area = $Matches[1] }
                elseif ($S.View -match '^project:(.*)$') {
                    $file = $Matches[1]
                    $area = ($S.Store.Projects | Where-Object { $_.File -eq $file } | Select-Object -First 1).Area
                }
                $new = New-TendProjectFile -Name $name -Area $area -Root $S.Root
                if ($area) { Open-TendUiFold $S "area|area:$area" }
                $S.View = "project:$new"; $S.Focus = 'list'
                Sync-TendUi $S
                return
            }
            'A' {
                $name = Read-TendUiLine $S 'New area'
                if (-not $name) { return }
                $dir = New-TendAreaDir -Name $name -Root $S.Root
                $S.View = "area:$(Split-Path -Leaf $dir)"
                Sync-TendUi $S
                return
            }
            'C' {
                if ($S.View -notmatch '^project:(.*)$') { $S.Message = 'Open a project first.'; return }
                $file = $Matches[1]
                $p = $S.Store.Projects | Where-Object { $_.File -eq $file } | Select-Object -First 1
                if ($p.Status -eq 'completed' -or $p.Status -eq 'canceled') {
                    Set-TendProjectStatus -Project $p -Status 'active'; $S.Message = "$($p.Name) reopened."
                } else {
                    Set-TendProjectStatus -Project $p -Status 'completed'
                    $S.Message = "$($p.Name) completed - find it in the Logbook. C reopens it."
                }
                Sync-TendUi $S
                return
            }
        }

        $item = Get-TendUiSideItem $S
        $kind = ''; if ($item) { $kind = $item.Kind }

        # ---- renaming and deleting projects and areas: with the sidebar cursor on
        # one, or on a project row in the list
        $proj = $null; $area = $null
        if ($S.Focus -eq 'side' -and $kind -eq 'project') {
            $proj = $S.Store.Projects | Where-Object { "project:$($_.File)" -eq $item.View } | Select-Object -First 1
        } elseif ($S.Focus -eq 'side' -and $kind -eq 'area') {
            $area = $S.Store.Areas | Where-Object { "area:$($_.Name)" -eq $item.View } | Select-Object -First 1
        } elseif ($row -and $row.Kind -eq 'project') { $proj = $row.Project }
        $confirm = {
            param($question)
            $S.Message = "$question  y / n"
            Write-TendFrame $S
            $answer = & $S.ReadKey
            $S.Message = ''
            return ([string]$answer.KeyChar -eq 'y')
        }
        if ($proj -and $ch -ceq 'r') {
            $in = Read-TendUiLine $S 'Project name' $proj.Name
            if (-not $in -or $in -ceq $proj.Name) { return }
            $new = Rename-TendProjectFile -Project $proj -NewName $in -Root $S.Root
            if ($S.View -eq "project:$($proj.File)") { $S.View = "project:$new" }
            if ($S.Focus -eq 'side') { $S.SideKey = "project|project:$new" }
            Sync-TendUi $S "p|$new"
            $S.Message = "Renamed to $([System.IO.Path]::GetFileNameWithoutExtension($new))."
            return
        }
        if ($proj -and $ch -ceq 'm') {
            $opts = New-Object System.Collections.ArrayList
            foreach ($a in $S.Store.Areas) {
                if ($a.Name -ne $proj.Area) { [void]$opts.Add(@{ Label = $a.Name; Value = $a.Dir }) }
            }
            if ($proj.Area) { [void]$opts.Add(@{ Label = 'No area'; Value = '*none*' }) }
            if ($opts.Count -eq 0) { $S.Message = 'There is no other area to move it to yet. A adds one.'; return }
            $pick = Read-TendUiChoice $S "Move project '$($proj.Name)' to:" $opts.ToArray()
            if (-not $pick) { return }
            $dir = $pick; $where = 'no area'
            if ($pick -eq '*none*') { $dir = $null } else { $where = Split-Path -Leaf $pick }
            $new = Move-TendProjectFile -Project $proj -AreaDir $dir -Root $S.Root
            if ($dir) { Open-TendUiFold $S "area|area:$where" }
            if ($S.View -eq "project:$($proj.File)") { $S.View = "project:$new" }
            if ($S.Focus -eq 'side') { $S.SideKey = "project|project:$new" }
            Sync-TendUi $S "p|$new"
            $S.Message = "Moved $($proj.Name) to $where."
            return
        }
        if ($proj -and $ch -ceq 'D') {
            $what = "Delete project '$($proj.Name)'"
            if ($proj.Total) { $what += " and its $($proj.Total) to-do(s)" }
            if (-not (& $confirm "${what}?")) { return }
            [void](Move-TendToTrash -Path $proj.File -Root $S.Root)
            if ($S.View -eq "project:$($proj.File)") {
                $S.View = 'today'; $S.SideKey = ''
                if ($proj.Area) { $S.View = "area:$($proj.Area)"; $S.SideKey = "area|area:$($proj.Area)" }
            }
            Sync-TendUi $S
            $S.Message = "Deleted $($proj.Name). It is in the .trash folder if you want it back."
            return
        }
        if ($area -and $ch -ceq 'r') {
            $in = Read-TendUiLine $S 'Area name' $area.Name
            if (-not $in -or $in -ceq $area.Name) { return }
            $dir = Rename-TendAreaDir -Area $area -NewName $in -Root $S.Root
            $name = Split-Path -Leaf $dir
            if ($S.Folded[$item.Key]) { $S.Folded.Remove($item.Key); $S.Folded["area|area:$name"] = $true; Save-TendUiFolded $S }
            $S.View = "area:$name"; $S.SideKey = "area|area:$name"
            Sync-TendUi $S
            $S.Message = "Renamed to $name."
            return
        }
        if ($area -and $ch -ceq 'D') {
            $inside = @($S.Store.Projects | Where-Object { $_.Area -eq $area.Name })
            $todos = @($S.Store.Tasks | Where-Object { $_.Area -eq $area.Name }).Count
            $what = "Delete area '$($area.Name)'"
            if ($inside.Count -or $todos) { $what += " with its $($inside.Count) project(s) and $todos to-do(s)" }
            if (-not (& $confirm "${what}?")) { return }
            [void](Move-TendToTrash -Path $area.Dir -Root $S.Root)
            if ($S.Folded[$item.Key]) { $S.Folded.Remove($item.Key); Save-TendUiFolded $S }
            $S.View = 'today'; $S.SideKey = ''
            Sync-TendUi $S
            $S.Message = "Deleted $($area.Name). It is in the .trash folder if you want it back."
            return
        }

        # ---- tags and pinned filters
        # Lowercase s means "someday" for a to-do; with the cursor in the sidebar (or on an
        # empty section) there is no to-do to act on, so it adds a section there too.
        $noTodo = (-not $task -and ($S.Focus -eq 'side' -or $S.View -like 'section:*'))
        if ($ch -ceq 'S' -or ($ch -ceq 's' -and $noTodo)) {
            $name = Read-TendUiLine $S 'New section'
            if (-not $name) { return }
            $name = New-TendFilterSection -Root $S.Root -Name $name
            $S.View = "section:$name"; $S.SideKey = "section|section:$name"; $S.Focus = 'side'
            Sync-TendUi $S
            $S.Message = "Section '$name' added. Open a tag and press p to pin it; m moves a pinned filter here."
            return
        }
        if ($ch -ceq 'p') {
            if ($kind -eq 'filter') {
                Invoke-TendUiUnpin $S $item
                return
            }
            if ($S.View -notmatch '^search:(.+)$') { $S.Message = 'Open a tag (under Tags, or with / #tag) and press p to pin it.'; return }
            $q = Format-TendFilter $Matches[1]
            # Straight into Pinned, unless you have sections of your own to choose from.
            $section = $null
            if (@($S.Store.Sections | Where-Object { $_.Name -ne $script:DefaultSection }).Count) {
                $section = Read-TendUiSection $S "Pin $q in:"
                if (-not $section) { return }
            }
            $section = Add-TendFilter -Root $S.Root -Query $q -Section $section
            Open-TendUiFold $S "section|section:$section"
            $S.View = "search:$q"; $S.SideKey = "filter|$section|$q"; $S.Searched = $false
            Sync-TendUi $S
            $S.Message = "Pinned $q under $section."
            return
        }
        if ($S.Focus -eq 'side' -and $ch -ceq 'x' -and ($kind -eq 'section' -or $kind -eq 'area' -or $kind -eq 'tags')) {
            # space (or x) on a heading folds it away, or opens it again
            if ($S.Folded[$item.Key]) { $S.Folded.Remove($item.Key) } else { $S.Folded[$item.Key] = $true }
            Save-TendUiFolded $S
            Sync-TendUi $S
            return
        }
        if ($S.Focus -eq 'side' -and $kind -eq 'filter') {
            switch -CaseSensitive ($ch) {
                { $_ -ceq 'J' -or $_ -ceq 'K' } {
                    $step = 1; if ($ch -ceq 'K') { $step = -1 }
                    $where = Move-TendFilter -Root $S.Root -Section $item.Section -Query $item.Query -Step $step
                    Open-TendUiFold $S "section|section:$where"
                    $S.SideKey = "filter|$where|$($item.Query)"
                    Sync-TendUi $S; return
                }
                'm' {
                    $to = Read-TendUiSection $S "Move $($item.Query) to:" $item.Section
                    if (-not $to) { return }
                    Set-TendFilterSection -Root $S.Root -Section $item.Section -Query $item.Query -To $to
                    Open-TendUiFold $S "section|section:$(Get-TendSafeName $to)"
                    $S.SideKey = "filter|$(Get-TendSafeName $to)|$($item.Query)"
                    Sync-TendUi $S; return
                }
                'r' {
                    $in = Read-TendUiLine $S 'Filter' $item.Query
                    if (-not $in) { return }
                    $q = Rename-TendFilter -Root $S.Root -Section $item.Section -Query $item.Query -NewQuery $in
                    $S.View = "search:$q"; $S.SideKey = "filter|$($item.Section)|$q"
                    Sync-TendUi $S; return
                }
                'D' {
                    Invoke-TendUiUnpin $S $item
                    return
                }
            }
        }
        if ($S.Focus -eq 'side' -and $kind -eq 'section') {
            switch -CaseSensitive ($ch) {
                { $_ -ceq 'J' -or $_ -ceq 'K' } {
                    $step = 1; if ($ch -ceq 'K') { $step = -1 }
                    Move-TendFilterSection -Root $S.Root -Name $item.Section -Step $step
                    Sync-TendUi $S; return
                }
                'r' {
                    $in = Read-TendUiLine $S 'Section name' $item.Section
                    if (-not $in) { return }
                    $name = Rename-TendFilterSection -Root $S.Root -Name $item.Section -NewName $in
                    if ($S.Folded[$item.Key]) { $S.Folded.Remove($item.Key); $S.Folded["section|section:$name"] = $true; Save-TendUiFolded $S }
                    $S.View = "section:$name"; $S.SideKey = "section|section:$name"
                    Sync-TendUi $S; return
                }
                'D' {
                    $sec = $S.Store.Sections | Where-Object { $_.Name -eq $item.Section } | Select-Object -First 1
                    if ($sec -and $sec.Filters.Count) {
                        $S.Message = "Delete section '$($item.Section)' and unpin its $($sec.Filters.Count) filter(s)? y / n"
                        Write-TendFrame $S
                        $answer = & $S.ReadKey
                        $S.Message = ''
                        if ([string]$answer.KeyChar -ne 'y') { return }
                    }
                    Remove-TendFilterSection -Root $S.Root -Name $item.Section
                    $S.View = 'today'; $S.SideKey = ''
                    Sync-TendUi $S
                    $S.Message = "Section '$($item.Section)' deleted."
                    return
                }
            }
        }

        # ---- a checklist item under the cursor: D and r act on the item, not on its to-do
        if ($row -and $row.Kind -eq 'check' -and $ch -ceq 'D') {
            Edit-TendChecklistItem -Task $task -Index $row.Index -Remove
            Sync-TendUi $S
            $S.Message = "Removed checklist item: $($row.Item.Text)"
            return
        }
        if ($row -and $row.Kind -eq 'check' -and $ch -ceq 'r') {
            $in = Read-TendUiLine $S 'Checklist item' $row.Item.Text
            if (-not $in -or $in -ceq $row.Item.Text) { return }
            Edit-TendChecklistItem -Task $task -Index $row.Index -Text $in
            Sync-TendUi $S
            return
        }

        # ---- keys that act on the selected to-do
        switch -CaseSensitive ($ch) {
            'x' {
                if (-not (& $needTask)) { return }
                if ($row.Kind -eq 'check') { Switch-TendChecklistItem -Task $task -Index $row.Index; Sync-TendUi $S; return }
                $status = 'done'; if ($task.Status -ne 'open') { $status = 'open' }
                Update-TendTask -Task $task -Set @{ Status = $status } -Root $S.Root
                Sync-TendUi $S $taskKey
                if ($status -eq 'done' -and $task.Repeat) { $S.Message = 'Done. The next one is scheduled.' }
                return
            }
            'X' {
                if (-not (& $needTask)) { return }
                Update-TendTask -Task $task -Set @{ Status = 'canceled' } -Root $S.Root
                Sync-TendUi $S $taskKey; return
            }
            't' {
                if (-not (& $needTask)) { return }
                Update-TendTask -Task $task -Set @{ When = $today; Someday = $false; Evening = $false } -Triage -Root $S.Root
                Sync-TendUi $S; $S.Message = "Today: $($task.Title)"; return
            }
            'e' {
                if (-not (& $needTask)) { return }
                Update-TendTask -Task $task -Set @{ When = $today; Someday = $false; Evening = $true } -Triage -Root $S.Root
                Sync-TendUi $S; $S.Message = "This evening: $($task.Title)"; return
            }
            's' {
                if (-not (& $needTask)) { return }
                Update-TendTask -Task $task -Set @{ When = $null; Someday = $true } -Triage -Root $S.Root
                Sync-TendUi $S; $S.Message = "Someday: $($task.Title)"; return
            }
            'a' {
                if (-not (& $needTask)) { return }
                Update-TendTask -Task $task -Set @{ When = $null; Someday = $false } -Triage -Root $S.Root
                Sync-TendUi $S; $S.Message = "Anytime: $($task.Title)"; return
            }
            'w' {
                if (-not (& $needTask)) { return }
                $in = Read-TendUiLine $S 'When (today, tomorrow, fri, +3d, dec 25, someday, none)'
                if (-not $in) { return }
                $r = Resolve-TendDate $in
                if (-not $r) { $S.Message = "Can't read '$in' as a date."; return }
                Update-TendTask -Task $task -Set @{ When = $r.Date; Someday = $r.Someday; Evening = $r.Evening } -Triage -Root $S.Root
                Sync-TendUi $S
                $label = 'Anytime'; if ($r.Someday) { $label = 'Someday' } elseif ($r.Date) { $label = Format-TendDate $r.Date }
                $S.Message = "${label}: $($task.Title)"; return
            }
            'd' {
                if (-not (& $needTask)) { return }
                $in = Read-TendUiLine $S 'Deadline (fri, +2w, dec 25, none)'
                if (-not $in) { return }
                $r = Resolve-TendDate $in
                if (-not $r -or $r.Someday) { $S.Message = "Can't read '$in' as a date."; return }
                Update-TendTask -Task $task -Set @{ Due = $r.Date } -Root $S.Root
                Sync-TendUi $S $taskKey; return
            }
            'R' {
                if (-not (& $needTask)) { return }
                $in = Read-TendUiLine $S 'Repeat every (1d, 2w, 1m, 1y, none)' ('' + $task.Repeat)
                if ($null -eq $in) { return }
                if ($in -match '^(none|off|-)?$') { $rep = $null }
                elseif ($in -match '^\d+[dwmy]$') { $rep = $in.ToLowerInvariant() }
                else { $S.Message = 'Repeat looks like 3d, 2w, 1m or 1y.'; return }
                Update-TendTask -Task $task -Set @{ Repeat = $rep } -Root $S.Root
                Sync-TendUi $S $taskKey; return
            }
            'r' {
                if (-not (& $needTask)) { return }
                $now = @{ Title = $task.Title; Tags = $task.Tags; When = $task.When; Someday = $task.Someday
                          Evening = $task.Evening; Due = $task.Due; Repeat = $task.Repeat; Status = 'open' }
                $in = Read-TendUiLine $S 'Edit' (ConvertTo-TendText $now)
                if (-not $in) { return }
                $m = ConvertFrom-TendQuickEntry $in
                $triage = [bool]($m.When -or $m.Someday)
                Update-TendTask -Task $task -Text $in -Triage:$triage -Root $S.Root
                if ($S.Expanded["$($task.File)|$($task.Title)"]) { $S.Expanded["$($task.File)|$($m.Title)"] = $true }
                Sync-TendUi $S "t|$($task.File)|$($m.Title)"; return
            }
            'm' {
                if (-not (& $needTask)) { return }
                $dest = Read-TendUiChoice $S "Move '$($task.Title)' to:" (Get-TendUiMoveOptions $S)
                if (-not $dest) { return }
                Move-TendTaskBlock -Task $task -File $dest.File -Heading $dest.Heading -TitleIfNew $dest.TitleIfNew
                Sync-TendUi $S; $S.Message = "Moved: $($task.Title)"; return
            }
            'N' {
                if (-not (& $needTask)) { return }
                $in = Read-TendUiLine $S 'Note'
                if (-not $in) { return }
                Add-TendChildLine -Task $task -Text $in
                $S.Expanded["$($task.File)|$($task.Title)"] = $true
                Sync-TendUi $S $taskKey; return
            }
            'c' {
                if (-not (& $needTask)) { return }
                $in = Read-TendUiLine $S 'Checklist item'
                if (-not $in) { return }
                Add-TendChildLine -Task $task -Text $in -Checklist
                $S.Expanded["$($task.File)|$($task.Title)"] = $true
                Sync-TendUi $S $taskKey; return
            }
            'o' {
                if (-not (& $needTask)) { return }
                Invoke-TendUiEditor $S $task.File ($task.Line + 1)
                Sync-TendUi $S $taskKey; return
            }
            'D' {
                if (-not (& $needTask)) { return }
                if ($task.Container -eq 'trash') {
                    $S.Message = "Delete '$($task.Title)' for good? y / n"
                    Write-TendFrame $S
                    $answer = & $S.ReadKey
                    $S.Message = ''
                    if ([string]$answer.KeyChar -ne 'y') { return }
                }
                Remove-TendTaskBlock -Task $task -Root $S.Root
                Sync-TendUi $S
                if ($task.Container -ne 'trash') { $S.Message = "Deleted: $($task.Title)  (it is in the Trash)" }
                return
            }
            { $_ -ceq 'J' -or $_ -ceq 'K' } {
                if (-not (& $needTask)) { return }
                $step = 1; if ($ch -ceq 'K') { $step = -1 }
                # the neighbouring to-do, skipping this one's own notes and checklist rows
                $i = $S.RowIndex
                while ($i -ge 0 -and $S.Rows[$i].Kind -ne 'task') { $i-- }
                $j = $i + $step
                while ($j -ge 0 -and $j -lt $S.Rows.Count -and ($S.Rows[$j].Kind -eq 'note' -or $S.Rows[$j].Kind -eq 'check')) { $j += $step }
                $other = $null
                if ($j -ge 0 -and $j -lt $S.Rows.Count -and $S.Rows[$j].Kind -eq 'task') { $other = $S.Rows[$j].Task }
                if (-not $other -or $other.File -ne $task.File -or $other.Heading -ne $task.Heading) {
                    $S.Message = 'It can only be reordered among its neighbours in the same list.'; return
                }
                if (($other.Status -eq 'open') -ne ($task.Status -eq 'open')) {
                    $S.Message = 'Completed to-dos stay at the bottom of the list.'; return
                }
                if ($step -gt 0) { Switch-TendTaskOrder -Upper $task -Lower $other } else { Switch-TendTaskOrder -Upper $other -Lower $task }
                Sync-TendUi $S $taskKey; return
            }
        }
    } catch {
        $S.Message = $_.Exception.Message
        try { Sync-TendUi $S } catch { }
    }
}

# ---------------------------------------------------------------- loop -----

function Start-Tend {
    <#
    .SYNOPSIS
      Opens the full-screen to-do app. Press ? inside it for the keys.
    #>
    [CmdletBinding()]
    param([string]$Root = (Get-TendRoot))

    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        throw 'The full-screen app needs an interactive terminal. Try: tend help'
    }
    $S = New-TendUiState $Root
    $e = [string][char]27
    $oldCtrlC = [Console]::TreatControlCAsInput
    $oldEncoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        [Console]::TreatControlCAsInput = $true
        [Console]::Out.Write("$e[?1049h$e[?25l$e[2J")
        Sync-TendUi $S
        $size = & $S.Size
        $dirty = $true
        $idle = 0
        while (-not $S.Quit) {
            if ($dirty) { Write-TendFrame $S; $dirty = $false }
            if (& $S.KeyAvailable) {
                Invoke-TendUiKey $S (& $S.ReadKey)
                $dirty = $true; $idle = 0
                continue
            }
            Start-Sleep -Milliseconds 25
            $idle++
            $now = & $S.Size
            if ($now.W -ne $size.W -or $now.H -ne $size.H) { $size = $now; [Console]::Out.Write("$e[2J"); $dirty = $true }
            # About once a second, pick up edits made to the files by other programs.
            if ($idle % 40 -eq 0 -and (Get-TendSignature $S.Root) -ne $S.Sig) { Sync-TendUi $S; $dirty = $true }
        }
    } finally {
        [Console]::Out.Write("$e[0m$e[?25h$e[?1049l")
        [Console]::TreatControlCAsInput = $oldCtrlC
        [Console]::OutputEncoding = $oldEncoding
    }
}
