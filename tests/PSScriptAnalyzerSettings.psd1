@{
    Severity     = @('Error', 'Warning', 'Information')
    ExcludeRules = @(
        # Admin scripts talk to a person at the console; that is what Write-Host is for since PowerShell 5.
        'PSAvoidUsingWriteHost'
    )
    Rules        = @{
        PSUseCompatibleSyntax = @{ Enable = $true; TargetVersions = @('5.1') }
    }
}
