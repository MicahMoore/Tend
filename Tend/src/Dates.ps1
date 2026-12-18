# Date helpers. Dates are carried around as ISO strings (yyyy-MM-dd) so they
# compare correctly as plain strings and round-trip to markdown unchanged.

$script:Inv = [System.Globalization.CultureInfo]::InvariantCulture

function Get-TendToday {
    # TEND_TODAY lets tests (and the curious) pin "today".
    if ($env:TEND_TODAY) { return $env:TEND_TODAY }
    return (Get-Date).ToString('yyyy-MM-dd', $script:Inv)
}

function ConvertTo-TendDate([string]$Iso) {
    return [datetime]::ParseExact($Iso, 'yyyy-MM-dd', $script:Inv)
}

function ConvertTo-TendIso([datetime]$Date) {
    return $Date.ToString('yyyy-MM-dd', $script:Inv)
}

function Test-TendIso([string]$Text) {
    $out = [datetime]::MinValue
    return [datetime]::TryParseExact($Text, 'yyyy-MM-dd', $script:Inv,
        [System.Globalization.DateTimeStyles]::None, [ref]$out)
}

function Add-TendInterval([string]$Iso, [string]$Spec) {
    # Spec is <n><d|w|m|y>, e.g. 3d, 2w, 1m.
    if ($Spec -notmatch '^(\d+)([dwmy])$') { throw "Bad interval '$Spec'" }
    $n = [int]$Matches[1]
    $d = ConvertTo-TendDate $Iso
    switch ($Matches[2]) {
        'd' { $d = $d.AddDays($n) }
        'w' { $d = $d.AddDays(7 * $n) }
        'm' { $d = $d.AddMonths($n) }
        'y' { $d = $d.AddYears($n) }
    }
    return ConvertTo-TendIso $d
}

function Resolve-TendDate {
    <#
      Turns what a person types into a date. Returns $null if it can't, else
      @{ Date = 'yyyy-MM-dd' or $null; Someday = bool; Evening = bool; Clear = bool }
      Understands: today, tonight, tomorrow, someday, none, mon..sun, weekend,
      next week, next month, +3d / 2w / 1m / 1y, dec 25, 25 dec, 2026-12-25.
    #>
    param([string]$Text)

    $t = ('' + $Text).Trim().ToLowerInvariant()
    $r = @{ Date = $null; Someday = $false; Evening = $false; Clear = $false }
    if ($t -eq '') { return $null }
    $today = ConvertTo-TendDate (Get-TendToday)

    if ($t -match '^(today|tod|now)$') { $r.Date = ConvertTo-TendIso $today; return $r }
    if ($t -match '^(tonight|evening|eve|this evening)$') {
        $r.Date = ConvertTo-TendIso $today; $r.Evening = $true; return $r
    }
    if ($t -match '^(tomorrow|tom|tmr|tmrw)$') { $r.Date = ConvertTo-TendIso $today.AddDays(1); return $r }
    if ($t -eq 'someday') { $r.Someday = $true; return $r }
    if ($t -match '^(none|clear|anytime|-)$') { $r.Clear = $true; return $r }

    if ($t -match '^\d{4}-\d{2}-\d{2}$') {
        if (Test-TendIso $t) { $r.Date = $t; return $r }
        return $null
    }
    if ($t -match '^\+?(\d+)\s*([dwmy])(?:ays?|eeks?|onths?|ears?)?$') {
        $r.Date = Add-TendInterval (ConvertTo-TendIso $today) ($Matches[1] + $Matches[2]); return $r
    }
    if ($t -eq 'next week') {
        $d = $today.AddDays(1)
        while ($d.DayOfWeek -ne [System.DayOfWeek]::Monday) { $d = $d.AddDays(1) }
        $r.Date = ConvertTo-TendIso $d; return $r
    }
    if ($t -eq 'next month') {
        $d = (New-Object datetime $today.Year, $today.Month, 1).AddMonths(1)
        $r.Date = ConvertTo-TendIso $d; return $r
    }
    if ($t -eq 'weekend') { $t = 'sat' }

    $days = @('sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat')
    if ($t -match '^(?:next )?(sun|mon|tue|wed|thu|fri|sat)[a-z]*$') {
        $want = [array]::IndexOf($days, $Matches[1])
        $d = $today.AddDays(1)
        while ([int]$d.DayOfWeek -ne $want) { $d = $d.AddDays(1) }
        $r.Date = ConvertTo-TendIso $d; return $r
    }

    $months = @('jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec')
    $mon = $null; $day = $null
    if ($t -match '^([a-z]{3})[a-z]*\.?[ \-]?(\d{1,2})$') { $mon = $Matches[1]; $day = [int]$Matches[2] }
    elseif ($t -match '^(\d{1,2})[ \-]?([a-z]{3})[a-z]*\.?$') { $mon = $Matches[2]; $day = [int]$Matches[1] }
    if ($mon) {
        $mi = [array]::IndexOf($months, $mon)
        if ($mi -lt 0) { return $null }
        try {
            $d = New-Object datetime $today.Year, ($mi + 1), $day
            if ($d -lt $today) { $d = $d.AddYears(1) }
            $r.Date = ConvertTo-TendIso $d; return $r
        } catch { return $null }
    }
    return $null
}

function Format-TendDate([string]$Iso) {
    # Short, relative where that is clearer: Today, Tomorrow, Wed, 12 Dec, 3 Jan 2027.
    if (-not $Iso) { return '' }
    $today = ConvertTo-TendDate (Get-TendToday)
    $d = ConvertTo-TendDate $Iso
    $delta = ($d - $today).Days
    if ($delta -eq 0) { return 'Today' }
    if ($delta -eq 1) { return 'Tomorrow' }
    if ($delta -eq -1) { return 'Yesterday' }
    if ($delta -gt 1 -and $delta -lt 7) { return $d.ToString('ddd', $script:Inv) }
    if ($d.Year -eq $today.Year) { return $d.ToString('d MMM', $script:Inv) }
    return $d.ToString('d MMM yyyy', $script:Inv)
}

function Format-TendDayHeader([string]$Iso) {
    $today = ConvertTo-TendDate (Get-TendToday)
    $d = ConvertTo-TendDate $Iso
    $fmt = 'ddd d MMM'
    if ($d.Year -ne $today.Year) { $fmt = 'ddd d MMM yyyy' }
    $text = $d.ToString($fmt, $script:Inv)
    $delta = ($d - $today).Days
    if ($delta -eq 0) { return "Today  $text" }
    if ($delta -eq 1) { return "Tomorrow  $text" }
    if ($delta -eq -1) { return "Yesterday  $text" }
    return $text
}

function Format-TendToday {
    return (ConvertTo-TendDate (Get-TendToday)).ToString('ddd d MMM yyyy', $script:Inv)
}
