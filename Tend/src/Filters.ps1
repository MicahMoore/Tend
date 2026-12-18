# Tags and pinned filters.
#
# A filter is a saved search: one or more #tags (a to-do must have all of
# them), optionally followed by words to look for.  Pinned filters live in
# <root>/Filters.md, grouped under headings that become sidebar sections:
#
#   ## Pinned              <- the default section; it goes away when it is empty
#   - #errand
#
#   ## Contexts
#   - #phone
#   - #home #weekend
#
# The order in the file is the order in the sidebar.

$script:DefaultSection = 'Pinned'

function Get-TendFiltersFile([string]$Root) { return (Join-Path $Root 'Filters.md') }

function Format-TendFilter([string]$Query) {
    # Canonical spelling: single spaces, tags first (deduplicated), then the words.
    $tags = New-Object 'System.Collections.Generic.List[string]'
    $words = New-Object 'System.Collections.Generic.List[string]'
    foreach ($w in (('' + $Query).Trim() -split '\s+')) {
        if ($w -eq '') { continue }
        if ($w -match '^#(.+)$') {
            $known = $false
            foreach ($t in $tags) { if ($t -eq $w) { $known = $true } }
            if (-not $known) { $tags.Add($w) }
        } else { $words.Add($w) }
    }
    return ((@($tags) + @($words)) -join ' ')
}

function Get-TendFilters {
    # Returns the sections in file order: @{ Name; Filters = List[string] }.
    param([string]$Root = (Get-TendRoot))

    $sections = New-Object System.Collections.ArrayList
    $file = Get-TendFiltersFile $Root
    if (-not (Test-Path -LiteralPath $file)) { return , $sections }
    $find = {
        param($name)
        foreach ($s in $sections) { if ($s.Name -eq $name) { return $s } }
        $new = @{ Name = $name; Filters = (New-Object 'System.Collections.Generic.List[string]') }
        [void]$sections.Add($new)
        return $new
    }
    $cur = $null
    $doc = Read-TendFile $file
    for ($i = (Get-TendBodyStart $doc.Lines); $i -lt $doc.Lines.Count; $i++) {
        $line = $doc.Lines[$i]
        if ($line -match $script:HeadingRx) { $cur = & $find $Matches[1]; continue }
        if ($line -match '^\s*[-*+]\s+(?:\[.\]\s+)?(\S.*)$') {
            $q = Format-TendFilter $Matches[1]
            if (-not $q) { continue }
            if (-not $cur) { $cur = & $find $script:DefaultSection }
            if (-not $cur.Filters.Contains($q)) { $cur.Filters.Add($q) }
        }
    }
    # "Pinned" only exists while something is pinned in it; sections you made stay, even empty.
    foreach ($s in @($sections)) {
        if ($s.Name -eq $script:DefaultSection -and $s.Filters.Count -eq 0) { $sections.Remove($s) }
    }
    return , $sections
}

function Save-TendFilters {
    param([string]$Root = (Get-TendRoot), $Sections)
    $file = Get-TendFiltersFile $Root
    $doc = Read-TendFile $file
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add('# Filters')
    foreach ($s in $Sections) {
        if ($s.Name -eq $script:DefaultSection -and $s.Filters.Count -eq 0) { continue }
        $lines.Add('')
        $lines.Add("## $($s.Name)")
        foreach ($f in $s.Filters) { $lines.Add("- $f") }
    }
    $doc.Lines = $lines
    Write-TendFile $doc
}

function Find-TendFilterSection($Sections, [string]$Name) {
    foreach ($s in $Sections) { if ($s.Name -eq $Name) { return $s } }
    return $null
}

function Add-TendFilter {
    # Pins a filter. Returns the name of the section it ended up in.
    param([string]$Root = (Get-TendRoot), [string]$Query, [string]$Section)

    $q = Format-TendFilter $Query
    if (-not $q) { throw 'Pin what? Give a tag, e.g. #errand' }
    if (-not $Section) { $Section = $script:DefaultSection }
    $Section = Get-TendSafeName $Section
    $sections = Get-TendFilters -Root $Root
    $s = Find-TendFilterSection $sections $Section
    if (-not $s) {
        $s = @{ Name = $Section; Filters = (New-Object 'System.Collections.Generic.List[string]') }
        [void]$sections.Add($s)
    }
    if ($s.Filters.Contains($q)) { throw "'$q' is already pinned in $($s.Name)." }
    $s.Filters.Add($q)
    Save-TendFilters -Root $Root -Sections $sections
    return $s.Name
}

function Remove-TendFilter {
    # Unpins a filter from one section, or (no -Section) from wherever it is.
    param([string]$Root = (Get-TendRoot), [string]$Query, [string]$Section)
    $q = Format-TendFilter $Query
    $sections = Get-TendFilters -Root $Root
    $hit = $false
    foreach ($s in $sections) {
        if ($Section -and $s.Name -ne $Section) { continue }
        if ($s.Filters.Remove($q)) { $hit = $true }
    }
    if (-not $hit) { throw "'$q' is not pinned." }
    Save-TendFilters -Root $Root -Sections $sections
}

function Move-TendFilter {
    # Moves a pinned filter one step up (-1) or down (+1). At the edge of its
    # section it hops into the neighbouring section.
    param([string]$Root = (Get-TendRoot), [string]$Section, [string]$Query, [int]$Step)
    $sections = Get-TendFilters -Root $Root
    $s = Find-TendFilterSection $sections $Section
    if (-not $s) { throw "No section '$Section'." }
    $i = $s.Filters.IndexOf($Query)
    if ($i -lt 0) { throw "'$Query' is not pinned in $Section." }
    $j = $i + $Step
    $where = $s.Name
    if ($j -ge 0 -and $j -lt $s.Filters.Count) {
        $s.Filters.RemoveAt($i); $s.Filters.Insert($j, $Query)
    } else {
        $si = $sections.IndexOf($s) + $Step
        if ($si -lt 0 -or $si -ge $sections.Count) { return $where }       # already at the very top / bottom
        $other = $sections[$si]
        if ($other.Filters.Contains($Query)) { throw "'$Query' is already pinned in $($other.Name)." }
        $s.Filters.RemoveAt($i)
        if ($Step -lt 0) { $other.Filters.Add($Query) } else { $other.Filters.Insert(0, $Query) }
        $where = $other.Name
    }
    Save-TendFilters -Root $Root -Sections $sections
    return $where
}

function Set-TendFilterSection {
    # Moves a pinned filter to the end of another section (created if new).
    param([string]$Root = (Get-TendRoot), [string]$Section, [string]$Query, [string]$To)
    $To = Get-TendSafeName $To
    if ($To -eq $Section) { return }
    $sections = Get-TendFilters -Root $Root
    $from = Find-TendFilterSection $sections $Section
    if (-not $from -or -not $from.Filters.Contains($Query)) { throw "'$Query' is not pinned in $Section." }
    $dest = Find-TendFilterSection $sections $To
    if (-not $dest) {
        $dest = @{ Name = $To; Filters = (New-Object 'System.Collections.Generic.List[string]') }
        [void]$sections.Add($dest)
    }
    if ($dest.Filters.Contains($Query)) { throw "'$Query' is already pinned in $($dest.Name)." }
    [void]$from.Filters.Remove($Query)
    $dest.Filters.Add($Query)
    Save-TendFilters -Root $Root -Sections $sections
}

function Rename-TendFilter {
    # Changes what a pinned filter searches for, keeping its place.
    param([string]$Root = (Get-TendRoot), [string]$Section, [string]$Query, [string]$NewQuery)
    $q = Format-TendFilter $NewQuery
    if (-not $q) { throw 'A filter needs at least one tag or word.' }
    $sections = Get-TendFilters -Root $Root
    $s = Find-TendFilterSection $sections $Section
    $i = -1; if ($s) { $i = $s.Filters.IndexOf($Query) }
    if ($i -lt 0) { throw "'$Query' is not pinned in $Section." }
    if ($q -ne $Query -and $s.Filters.Contains($q)) { throw "'$q' is already pinned in $($s.Name)." }
    $s.Filters[$i] = $q
    Save-TendFilters -Root $Root -Sections $sections
    return $q
}

function New-TendFilterSection {
    param([string]$Root = (Get-TendRoot), [string]$Name)
    $name = Get-TendSafeName $Name
    if ($name -eq $script:DefaultSection) { throw "'$name' appears by itself whenever something is pinned without a section." }
    $sections = Get-TendFilters -Root $Root
    if (Find-TendFilterSection $sections $name) { throw "There is already a section called '$name'." }
    [void]$sections.Add(@{ Name = $name; Filters = (New-Object 'System.Collections.Generic.List[string]') })
    Save-TendFilters -Root $Root -Sections $sections
    return $name
}

function Rename-TendFilterSection {
    param([string]$Root = (Get-TendRoot), [string]$Name, [string]$NewName)
    $new = Get-TendSafeName $NewName
    $sections = Get-TendFilters -Root $Root
    $s = Find-TendFilterSection $sections $Name
    if (-not $s) { throw "No section '$Name'." }
    $clash = Find-TendFilterSection $sections $new
    if ($clash -and $clash -ne $s) { throw "There is already a section called '$new'." }
    $s.Name = $new
    Save-TendFilters -Root $Root -Sections $sections
    return $new
}

function Remove-TendFilterSection {
    # Removes a section and unpins the filters in it.
    param([string]$Root = (Get-TendRoot), [string]$Name)
    $sections = Get-TendFilters -Root $Root
    $s = Find-TendFilterSection $sections $Name
    if (-not $s) { throw "No section '$Name'." }
    $sections.Remove($s)
    Save-TendFilters -Root $Root -Sections $sections
}

function Move-TendFilterSection {
    # Moves a whole section up (-1) or down (+1) among the sections.
    param([string]$Root = (Get-TendRoot), [string]$Name, [int]$Step)
    $sections = Get-TendFilters -Root $Root
    $s = Find-TendFilterSection $sections $Name
    if (-not $s) { throw "No section '$Name'." }
    $i = $sections.IndexOf($s)
    $j = $i + $Step
    if ($j -lt 0 -or $j -ge $sections.Count) { return }
    $sections.RemoveAt($i); $sections.Insert($j, $s)
    Save-TendFilters -Root $Root -Sections $sections
}

# ------------------------------------------------------------ matching -----

function Test-TendFilter($Task, [string]$Query) {
    # Every #tag in the query must be on the to-do; any other words must
    # appear, as typed, in its title, notes or tags.
    $words = New-Object 'System.Collections.Generic.List[string]'
    foreach ($w in ($Query.Trim() -split '\s+')) {
        if ($w -match '^#(.+)$') { if ($Task.Tags -notcontains $Matches[1]) { return $false } }
        elseif ($w -ne '') { $words.Add($w) }
    }
    if ($words.Count -eq 0) { return $true }
    $hay = $Task.Title + "`n" + ($Task.Notes -join "`n") + "`n" + ($Task.Tags -join ' ')
    return ($hay.IndexOf(($words -join ' '), [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
}

function Test-TendTagFilter([string]$Query) {
    # True when the filter is made of tags only.
    $q = ('' + $Query).Trim()
    return ($q -ne '' -and $q -notmatch '(^|\s)[^#\s]')
}

function Get-TendLiveTasks($Store) {
    # To-dos still in play: not in the trash and not inside a finished project.
    $closed = @{}
    foreach ($p in $Store.Projects) {
        if ($p.Status -eq 'completed' -or $p.Status -eq 'canceled') { $closed[$p.File] = $true }
    }
    return @($Store.Tasks | Where-Object { $_.Container -ne 'trash' -and -not $closed[$_.File] })
}

function Get-TendTags($Store) {
    # Every tag on an open to-do, alphabetically, with how many carry it.
    $counts = @{}
    foreach ($t in (Get-TendLiveTasks $Store)) {
        if ($t.Status -ne 'open') { continue }
        foreach ($tag in $t.Tags) {
            $key = $tag.ToLowerInvariant()
            if (-not $counts.ContainsKey($key)) { $counts[$key] = @{ Name = $tag; Count = 0 } }
            $counts[$key].Count++
        }
    }
    return @($counts.Keys | Sort-Object | ForEach-Object { $counts[$_] })
}
