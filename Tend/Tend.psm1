# Tend - a keyboard-driven to-do app whose database is a folder of markdown.

Set-StrictMode -Off
foreach ($part in 'Dates', 'Store', 'Filters', 'Views', 'Commands', 'Tui') {
    . (Join-Path (Join-Path $PSScriptRoot 'src') "$part.ps1")
}

Update-TypeData -TypeName 'Tend.Task' -DefaultDisplayPropertySet Status, Title, When, Due, Tags, Project, Area -Force
Update-TypeData -TypeName 'Tend.Project' -DefaultDisplayPropertySet Name, Area, Status, Open, Due -Force

Set-Alias -Name tend -Value Invoke-Tend

Export-ModuleMember -Alias tend -Function @(
    'Invoke-Tend', 'Start-Tend',
    'Get-TendTask', 'Add-TendTask', 'Set-TendTask', 'Complete-TendTask', 'Move-TendTask', 'Remove-TendTask',
    'New-TendProject', 'New-TendArea'
)
