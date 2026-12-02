[String]$logFile    = "C:\distrib\logs\Basler_BESTCOMS_for_DECS400_2.1.0.307_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$msiLogFile = "C:\distrib\logs\Basler_BESTCOMS_for_DECS400_2.1.0.307_MSI_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$brandKey   = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\Basler_BESTCOMS_for_DECS400_2.1.0.307_v1.0'
[String]$appName    = 'BESTCOMS for DECS400'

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
    $apps = Get-ADTApplication -Name $appName -NameMatch 'Contains' | Where-Object { $_.WindowsInstaller }

    If (-not $apps) {
        Write-UninstallLog "[$appName] not found. Skipping." -Level 'WARN'
    }

    ForEach ($app in $apps) {
        Write-UninstallLog "Removing [$($app.DisplayName)] version [$($app.DisplayVersion)]."
        $productCode = $app.ProductCode.ToString().Trim('{}')
        [String]$arguments = "/x {$productCode} /qn REBOOT=ReallySuppress /L*v `"$msiLogFile`""

        Write-UninstallLog "Launching: [msiexec.exe] $arguments"
        $result = Start-ADTProcess -FilePath 'msiexec.exe' -ArgumentList $arguments -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
        Write-UninstallLog "[$($app.DisplayName)] exit code: [$($result.ExitCode)]"

        If ($result.ExitCode -notin 0, 1605, 3010) {
            Throw "[$($app.DisplayName)] uninstall exited with code: [$($result.ExitCode)]. See MSI log: [$msiLogFile]"
        }

        If ($result.ExitCode -eq 3010) {
            Write-UninstallLog "[$($app.DisplayName)] returned 3010 (reboot required, suppressed)." -Level 'WARN'
        }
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
