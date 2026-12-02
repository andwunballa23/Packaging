[String]$logFile        = "C:\distrib\logs\Basler_BESTCOMS_for_DECS400_2.1.0.307_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$setupLogFile   = "C:\distrib\logs\Basler_BESTCOMS_for_DECS400_2.1.0.307_Setup_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$installer      = "$($adtSession.DirFiles)\BESTCOMS_DECS400_20100.exe"
[String]$uninstallArgs  = "-s -m:uninstall -norestart -f:`"$setupLogFile`""
[String]$brandKey       = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\Basler_BESTCOMS_for_DECS400_2.1.0.307_v1.0'

Function Write-UninstallLog {
    Param(
        [String]$Message,
        [ValidateSet('INFO','WARN','ERROR')][String]$Level = 'INFO'
    )
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`t[$Level]`t$Message" | Out-File -FilePath $logFile -Append -Encoding UTF8
    $severity = Switch ($Level) { 'INFO' {1} 'WARN' {2} 'ERROR' {3} }
    Write-ADTLogEntry -Message $Message -Severity $severity
}

Write-UninstallLog "==========================================="
Write-UninstallLog "Starting Basler BESTCOMS for DECS400 2.1.0.307 uninstall."
Write-UninstallLog "Running as: $env:USERNAME"
Write-UninstallLog "==========================================="

Try {
    If (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
        Throw "Installer not found: [$installer]"
    }

    Write-UninstallLog "Launching: [$installer] $uninstallArgs"
    $result = Start-ADTProcess -FilePath $installer -ArgumentList $uninstallArgs -WorkingDirectory $adtSession.DirFiles -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
    Write-UninstallLog "Uninstall exit code: [$($result.ExitCode)]"

    If ($result.ExitCode -notin 0, 1605, 3010) {
        Throw "Uninstall exited with code: [$($result.ExitCode)]. See setup log: [$setupLogFile]"
    }

    If ($result.ExitCode -eq 3010) {
        Write-UninstallLog "Uninstall returned 3010 (reboot required, suppressed)." -Level 'WARN'
    }

    Write-UninstallLog "Removing branding key: [$brandKey]"
    Remove-ADTRegistryKey -Key $brandKey

    Write-UninstallLog "Basler BESTCOMS for DECS400 2.1.0.307 uninstall completed successfully."
    Write-UninstallLog "==========================================="

} Catch {
    Write-UninstallLog "Uninstall failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-UninstallLog "==========================================="
    Throw
}
