[String]$appVersion  = 'X.X.X'
[String]$appTag      = "SEL_acSELerator_RTAC_Suite_$($appVersion)"
[String]$logFile     = "C:\distrib\logs\$($appTag)_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$installArgs = '/S'
[String]$brandKey    = "HKLM:\SOFTWARE\ConsumersEnergy\Applications\$($appTag)_v1.0"

[Object[]]$installers = @(
    @{ Name = 'acSELerator RTAC';        File = 'Setup-RTAC.exe' }
    @{ Name = 'RTAC Library Extensions'; File = 'LibraryExtensions.exe' }
    @{ Name = 'Diagram Builder';         File = 'DiagramBuilderSetup.exe' }
    @{ Name = 'RTAC HMI Runtime';        File = 'RTACHMIRuntimeSetup.exe' }
)

Function Write-InstallLog {
    Param(
        [String]$Message,
        [ValidateSet('INFO','WARN','ERROR')][String]$Level = 'INFO'
    )
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`t[$Level]`t$Message" | Out-File -FilePath $logFile -Append -Encoding UTF8
    $severity = Switch ($Level) { 'INFO' {1} 'WARN' {2} 'ERROR' {3} }
    Write-ADTLogEntry -Message $Message -Severity $severity
}

Write-InstallLog "==========================================="
Write-InstallLog "Starting SEL acSELerator RTAC Suite $appVersion install."
Write-InstallLog "Running as: $env:USERNAME"
Write-InstallLog "Source files: $($adtSession.DirFiles)"
Write-InstallLog "==========================================="

Try {
    ForEach ($item in $installers) {
        [String]$installer = "$($adtSession.DirFiles)\$($item.File)"
        If (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
            Throw "Installer not found: [$installer]"
        }
    }

    ForEach ($item in $installers) {
        [String]$installer = "$($adtSession.DirFiles)\$($item.File)"

        Write-InstallLog "Installing [$($item.Name)]."
        Write-InstallLog "Launching: [$installer] $installArgs"
        $result = Start-ADTProcess -FilePath $installer -ArgumentList $installArgs -WorkingDirectory $adtSession.DirFiles -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
        Write-InstallLog "[$($item.Name)] exit code: [$($result.ExitCode)]"

        If ($result.ExitCode -ne 0 -and $result.ExitCode -ne 3010) {
            Throw "[$($item.Name)] exited with code: [$($result.ExitCode)]"
        }

        If ($result.ExitCode -eq 3010) {
            Write-InstallLog "[$($item.Name)] returned 3010 (reboot required, suppressed)." -Level 'WARN'
        }
    }

    $now = Get-Date
    Write-InstallLog "Writing branding key: [$brandKey]"
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductName'      -Value "$($appTag)_v1.0"          -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductVersion'   -Value $appVersion                -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationDate' -Value $now.ToShortDateString()   -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationTime' -Value $now.ToShortTimeString()   -Type String

    Write-InstallLog "SEL acSELerator RTAC Suite $appVersion install completed successfully."
    Write-InstallLog "==========================================="

} Catch {
    Write-InstallLog "Install failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-InstallLog "==========================================="
    Throw
}
