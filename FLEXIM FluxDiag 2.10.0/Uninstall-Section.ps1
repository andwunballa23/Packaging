[String]$logFile  = "C:\distrib\logs\FLEXIM_FluxDiag_2.10.0_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$brandKey = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\FLEXIM_FluxDiag_2.10.0_v1.0'
[String]$appName  = 'FluxDiag'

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
Write-UninstallLog "Starting FLEXIM FluxDiag 2.10.0 and FluxDiag Reader 2.40.1 uninstall."
Write-UninstallLog "Running as: $env:USERNAME"
Write-UninstallLog "==========================================="

Try {
    $apps = Get-ADTApplication -Name $appName -NameMatch 'Contains' | Sort-Object -Property WindowsInstaller

    If (-not $apps) {
        Write-UninstallLog "[$appName] not found. Skipping." -Level 'WARN'
    }

    ForEach ($app in $apps) {
        Write-UninstallLog "Removing [$($app.DisplayName)] version [$($app.DisplayVersion)]."
        [String]$appLogName = $app.DisplayName -replace '[^A-Za-z0-9.]', '_'

        If ($app.WindowsInstaller) {
            $file = 'msiexec.exe'
            $productCode = $app.ProductCode.ToString().Trim('{}')
            $msiLogFile = "C:\distrib\logs\FLEXIM_$($appLogName)_MSI_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
            $arguments = "/x {$productCode} /qn REBOOT=ReallySuppress /L*v `"$msiLogFile`""
        } Else {
            $cmd = If ($app.QuietUninstallString) { $app.QuietUninstallString } Else { $app.UninstallString }

            If ($cmd -match '^"([^"]+)"\s*(.*)$') {
                $file = $Matches[1]
                $arguments = $Matches[2].Trim()
            } ElseIf ($cmd -match '^(.+?\.exe)\s*(.*)$') {
                $file = $Matches[1]
                $arguments = $Matches[2].Trim()
            } Else {
                Throw "Could not read uninstall string for [$($app.DisplayName)]: [$cmd]"
            }

            If ($arguments -notmatch '/quiet') {
                $arguments = "$arguments /quiet".Trim()
            }
            If ($arguments -notmatch '/norestart') {
                $arguments = "$arguments /norestart"
            }
        }

        Write-UninstallLog "Launching: [$file] $arguments"
        $result = Start-ADTProcess -FilePath $file -ArgumentList $arguments -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
        Write-UninstallLog "[$($app.DisplayName)] exit code: [$($result.ExitCode)]"

        If ($result.ExitCode -notin 0, 1605, 3010) {
            Throw "[$($app.DisplayName)] uninstall exited with code: [$($result.ExitCode)]"
        }

        If ($result.ExitCode -eq 3010) {
            Write-UninstallLog "[$($app.DisplayName)] returned 3010 (reboot required, suppressed)." -Level 'WARN'
        }
    }

    Write-UninstallLog "Removing branding key: [$brandKey]"
    Remove-ADTRegistryKey -Key $brandKey

    Write-UninstallLog "FLEXIM FluxDiag 2.10.0 and FluxDiag Reader 2.40.1 uninstall completed successfully."
    Write-UninstallLog "==========================================="

} Catch {
    Write-UninstallLog "Uninstall failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-UninstallLog "==========================================="
    Throw
}
