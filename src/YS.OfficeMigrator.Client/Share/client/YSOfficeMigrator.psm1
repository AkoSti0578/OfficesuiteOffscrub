# Loads the client library. All functions are internal to this module; Start-YSMigration.ps1 is the only entry point.
Set-StrictMode -Version 2.0

foreach ($file in 'Common', 'Platform', 'Inventory', 'Plan', 'Source', 'Removal', 'Install', 'UserSession', 'Report', 'Workflow') {
    . (Join-Path $PSScriptRoot ('lib\{0}.ps1' -f $file).Replace('\', [IO.Path]::DirectorySeparatorChar))
}

Export-ModuleMember -Function 'Start-YSWorkflow', 'New-YSContext'
