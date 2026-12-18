@{
    RootModule        = 'Tend.psm1'
    ModuleVersion     = '1.0.0'
    GUID              = '6f0f2c1e-3a54-4e0b-9a55-2f3b7f5f0d11'
    Author            = 'Tend contributors'
    Copyright         = '(c) 2026 Tend contributors. MIT License.'
    Description       = 'A keyboard-driven to-do app for the terminal. Your to-dos live in plain markdown files and folders.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Invoke-Tend', 'Start-Tend',
        'Get-TendTask', 'Add-TendTask', 'Set-TendTask', 'Complete-TendTask', 'Move-TendTask', 'Remove-TendTask',
        'New-TendProject', 'New-TendArea'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @('tend')
    PrivateData       = @{
        PSData = @{
            Tags       = @('todo', 'tasks', 'markdown', 'tui', 'productivity')
            ProjectUri = 'https://github.com/MicahMoore/Tend'
            LicenseUri = 'https://github.com/MicahMoore/Tend/blob/main/LICENSE'
        }
    }
}
