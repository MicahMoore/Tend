# Installs the Tend module for your user so `tend` works in every new session.
#
#   ./install.ps1
#
# Run it from PowerShell 7 (pwsh) or Windows PowerShell - either way, on
# Windows it installs for both, since each looks in its own folder:
#   Documents\PowerShell\Modules          PowerShell 7
#   Documents\WindowsPowerShell\Modules   Windows PowerShell 5.1
# On macOS and Linux it goes into PowerShell 7's user module folder.

$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot 'Tend'
if (-not (Test-Path -LiteralPath (Join-Path $source 'Tend.psd1'))) {
    throw "Can't find the Tend folder next to this script ($source)."
}

$targets = @()
if ($env:OS -eq 'Windows_NT') {
    $documents = [Environment]::GetFolderPath('MyDocuments')
    if (-not $documents) { $documents = Join-Path $HOME 'Documents' }
    $targets += Join-Path (Join-Path $documents 'PowerShell') 'Modules'
    $targets += Join-Path (Join-Path $documents 'WindowsPowerShell') 'Modules'
} else {
    $targets += ($env:PSModulePath -split [System.IO.Path]::PathSeparator)[0]
}

foreach ($modules in $targets) {
    $target = Join-Path $modules 'Tend'
    if (-not (Test-Path -LiteralPath $modules)) { New-Item -ItemType Directory -Path $modules -Force | Out-Null }
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
    Copy-Item -LiteralPath $source -Destination $target -Recurse
    # Files from a downloaded zip are marked as coming from the internet; clear that so they load.
    if ($env:OS -eq 'Windows_NT') {
        try { Get-ChildItem -LiteralPath $target -Recurse -File | Unblock-File } catch { }
    }
    Write-Host "Installed to $target"
}

# Make sure the shell running this script will actually find it.
$found = Get-Module -ListAvailable -Name Tend | Select-Object -First 1
if ($found) {
    Write-Host ''
    Write-Host "Tend $($found.Version) is ready (PowerShell $($PSVersionTable.PSVersion))."
    Write-Host 'Open a new PowerShell window and run:  tend'
} else {
    Write-Warning "Copied, but this PowerShell does not look in that folder. Its module folders are:"
    $env:PSModulePath -split [System.IO.Path]::PathSeparator | ForEach-Object { Write-Host "  $_" }
}
Write-Host ''
Write-Host 'Your to-dos will live in ~/Tend. To keep them elsewhere, add a line like this to your $PROFILE:'
Write-Host '    $env:TEND_HOME = "C:\path\to\folder"'
