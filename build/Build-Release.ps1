# Builds dist/tend-<version>.zip and dist/release-notes.md from the working tree.
#
#   pwsh ./build/Build-Release.ps1
#
# The version comes from Tend/Tend.psd1. The notes are that version's section
# of CHANGELOG.md. The release workflow runs this; it is safe to run by hand.

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$version = (Import-PowerShellDataFile (Join-Path $root 'Tend/Tend.psd1')).ModuleVersion
$dist = Join-Path $root 'dist'
$name = "tend-$version"
$stage = Join-Path $dist $name

if (Test-Path -LiteralPath $dist) { Remove-Item -LiteralPath $dist -Recurse -Force }
New-Item -ItemType Directory -Path $stage -Force | Out-Null

# What a person needs to install and use it; tests and build files stay in the repository.
Copy-Item -LiteralPath (Join-Path $root 'Tend') -Destination $stage -Recurse
foreach ($file in 'install.ps1', 'README.md', 'CHANGELOG.md', 'LICENSE') {
    $path = Join-Path $root $file
    if (Test-Path -LiteralPath $path) { Copy-Item -LiteralPath $path -Destination $stage }
}
Copy-Item -LiteralPath (Join-Path $root 'docs') -Destination $stage -Recurse     # the README's pictures

$zip = Join-Path $dist "$name.zip"
Compress-Archive -Path $stage -DestinationPath $zip
Remove-Item -LiteralPath $stage -Recurse -Force

# Release notes: the lines under "## <version>" up to the next "## " heading.
$notes = New-Object System.Collections.Generic.List[string]
$inside = $false
foreach ($line in [System.IO.File]::ReadAllLines((Join-Path $root 'CHANGELOG.md'))) {
    if ($line -match '^##\s+(\S+)') { $inside = ($Matches[1] -eq $version); continue }
    if ($inside) { $notes.Add($line) }
}
$text = ($notes -join "`n").Trim()
if (-not $text) { throw "CHANGELOG.md has no section for version $version. Add a '## $version' heading with the changes." }
[System.IO.File]::WriteAllText((Join-Path $dist 'release-notes.md'), $text + "`n")

Write-Host "Built $zip"
Write-Host "Notes: $(Join-Path $dist 'release-notes.md')"
"version=$version"
