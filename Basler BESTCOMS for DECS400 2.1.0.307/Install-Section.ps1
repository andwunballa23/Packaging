[String]$logFile      = "C:\distrib\logs\Basler_BESTCOMS_for_DECS400_2.1.0.307_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$setupLogFile = "C:\distrib\logs\Basler_BESTCOMS_for_DECS400_2.1.0.307_Setup_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$installer    = "$($adtSession.DirFiles)\BESTCOMS_DECS400_20100.exe"
[String]$installArgs  = "-s -norestart -f:`"$setupLogFile`""
[String]$brandKey     = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\Basler_BESTCOMS_for_DECS400_2.1.0.307_v1.0'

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
Write-InstallLog "Starting Basler BESTCOMS for DECS400 2.1.0.307 install."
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
        Throw "Installer exited with code: [$($result.ExitCode)]. See setup log: [$setupLogFile]"
    }

    If ($result.ExitCode -eq 3010) {
        Write-InstallLog "Installer returned 3010 (reboot required, suppressed)." -Level 'WARN'
    }

    $now = Get-Date
    Write-InstallLog "Writing branding key: [$brandKey]"
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductName'      -Value 'Basler_BESTCOMS_for_DECS400_2.1.0.307_v1.0'  -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductVersion'   -Value '2.1.0.307'                                   -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationDate' -Value $now.ToShortDateString()                      -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationTime' -Value $now.ToShortTimeString()                      -Type String

    Write-InstallLog "Basler BESTCOMS for DECS400 2.1.0.307 install completed successfully."
    Write-InstallLog "==========================================="

} Catch {
    Write-InstallLog "Install failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-InstallLog "==========================================="
    Throw
}
