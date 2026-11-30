[String]$logFile  = "C:\distrib\logs\SEL_AcSELerator_QuickSet_6.8.2.0_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$brandKey = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\SEL_AcSELerator_Quickset_6.8.2.0_v1.0'
[String[]]$appNames = @(
    'SEL SynchroWAVe Event'
    'AcSELerator Bay Screen Builder'
    'SEL Commissioning Assistant'
    'SEL-5025 Secure Port Service'
    'AcSELerator QuickSet'
    'SEL Compass'
    'AcSELerator Database ODBC Driver'
    'AcSELerator Database'
    'FabulaTechx64Installer'
)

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
Write-UninstallLog "Starting SEL AcSELerator QuickSet 6.8.2.0 uninstall."
Write-UninstallLog "Running as: $env:USERNAME"
Write-UninstallLog "==========================================="

Try {
    ForEach ($appName in $appNames) {
        $apps = Get-ADTApplication -Name $appName -NameMatch 'Exact' | Sort-Object -Property WindowsInstaller

        If (-not $apps) {
            Write-UninstallLog "[$appName] not found. Skipping." -Level 'WARN'
            Continue
        }

        ForEach ($app in $apps) {
            Write-UninstallLog "Removing [$($app.DisplayName)] version [$($app.DisplayVersion)]."

            If ($app.WindowsInstaller) {
                $file = 'msiexec.exe'
                $productCode = $app.ProductCode.ToString().Trim('{}')
                $arguments = "/x {$productCode} /qn /norestart"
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

                If (-not $app.QuietUninstallString) {
                    $arguments = "$arguments /S".Trim()
                }
            }

            Write-UninstallLog "Launching: [$file] $arguments"
            $processParams = @{
                FilePath        = $file
                WindowStyle     = 'Hidden'
                PassThru        = $true
                IgnoreExitCodes = '*'
            }
            If ($arguments) { $processParams.ArgumentList = $arguments }

            $result = Start-ADTProcess @processParams

            $timeout = (Get-Date).AddMinutes(30)
            While ((Get-Process | Where-Object { $_.Path -like '*\~nsu*' }) -and ((Get-Date) -lt $timeout)) {
                Start-Sleep -Seconds 2
            }

            Write-UninstallLog "[$($app.DisplayName)] exit code: [$($result.ExitCode)]"

            If ($result.ExitCode -notin 0, 1605, 3010) {
                Throw "[$($app.DisplayName)] uninstall exited with code: [$($result.ExitCode)]"
            }

            If ($result.ExitCode -eq 3010) {
                Write-UninstallLog "[$($app.DisplayName)] returned 3010 (reboot required, suppressed)." -Level 'WARN'
            }
        }
    }

    Write-UninstallLog "Removing branding key: [$brandKey]"
    Remove-ADTRegistryKey -Key $brandKey

    Write-UninstallLog "SEL AcSELerator QuickSet 6.8.2.0 uninstall completed successfully."
    Write-UninstallLog "==========================================="

} Catch {
    Write-UninstallLog "Uninstall failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-UninstallLog "==========================================="
    Throw
}
