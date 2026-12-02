[String]$logFile     = "C:\distrib\logs\Emerson_Engineering_Assistant_6.5.18.14_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$msiLogFile  = "C:\distrib\logs\Emerson_Engineering_Assistant_6.5.18.14_MSI_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$installer   = "$($adtSession.DirFiles)\setup.exe"
[String]$installArgs = "/S /v`"/qn REBOOT=ReallySuppress /L*v $msiLogFile`""
[String]$brandKey    = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\Emerson_Engineering_Assistant_6.5.18.14_v1.0'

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
Write-InstallLog "Starting Emerson Engineering Assistant 6.5.18.14 install."
Write-InstallLog "Running as: $env:USERNAME"
Write-InstallLog "Source files: $($adtSession.DirFiles)"
Write-InstallLog "==========================================="

Try {
    If (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
        Throw "Installer not found: [$installer]"
    }

    Write-InstallLog "Launching: [$installer] $installArgs"
    $result = Start-ADTProcess -FilePath $installer -ArgumentList $installArgs -WorkingDirectory $adtSession.DirFiles -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
    Write-InstallLog "Installer exit code: [$($result.ExitCode)]"

    If ($result.ExitCode -ne 0 -and $result.ExitCode -ne 3010) {
        Throw "Installer exited with code: [$($result.ExitCode)]. See MSI log: [$msiLogFile]"
    }

    If ($result.ExitCode -eq 3010) {
        Write-InstallLog "Installer returned 3010 (reboot required, suppressed)." -Level 'WARN'
    }

    $now = Get-Date
    Write-InstallLog "Writing branding key: [$brandKey]"
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductName'      -Value 'Emerson_Engineering_Assistant_6.5.18.14_v1.0' -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductVersion'   -Value '6.5.18.14'                                    -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationDate' -Value $now.ToShortDateString()                       -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationTime' -Value $now.ToShortTimeString()                       -Type String

    Write-InstallLog "Emerson Engineering Assistant 6.5.18.14 install completed successfully."
    Write-InstallLog "==========================================="

} Catch {
    Write-InstallLog "Install failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-InstallLog "==========================================="
    Throw
}
