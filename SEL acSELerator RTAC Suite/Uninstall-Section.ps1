[String]$appVersion = 'X.X.X'
[String]$appTag     = "SEL_acSELerator_RTAC_Suite_$($appVersion)"
[String]$logFile    = "C:\distrib\logs\$($appTag)_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$brandKey   = "HKLM:\SOFTWARE\ConsumersEnergy\Applications\$($appTag)_v1.0"
[String[]]$appNames = @(
    'Diagram Builder'
    'Library Extension'
    'acSELerator RTAC'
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
Write-UninstallLog "Starting SEL acSELerator RTAC Suite $appVersion uninstall."
Write-UninstallLog "Running as: $env:USERNAME"
Write-UninstallLog "==========================================="

Try {
    $selProcs = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -like '*\SEL\*' }
    ForEach ($proc in $selProcs) {
        Write-UninstallLog "Stopping process: [$($proc.Name)] (PID $($proc.Id))."
        $proc | Stop-Process -Force -ErrorAction SilentlyContinue
    }

    $hmiApps = Get-ADTApplication | Where-Object { $_.UninstallString -like '*\hmi_runtimes\*' }

    If (-not $hmiApps) {
        Write-UninstallLog "[RTAC HMI Runtime] not found. Skipping." -Level 'WARN'
    }

    ForEach ($app in $hmiApps) {
        Write-UninstallLog "Removing [$($app.DisplayName)] version [$($app.DisplayVersion)]."

        If ($app.UninstallString -match '^"?([^"]+?\.exe)') {
            $hmiDir = Split-Path -Path $Matches[1] -Parent

            If ((Split-Path -Path $hmiDir -Leaf) -eq 'hmi_runtimes' -and (Test-Path -LiteralPath $hmiDir -PathType Container)) {
                Write-UninstallLog "Removing folder: [$hmiDir]"
                Remove-ADTFolder -Path $hmiDir
            }
        }

        Write-UninstallLog "Removing ARP key: [$($app.PSPath -replace '^.*::','')]"
        Remove-Item -LiteralPath $app.PSPath -Recurse -Force
    }

    ForEach ($appName in $appNames) {
        $apps = Get-ADTApplication -Name $appName -NameMatch 'Contains' | Sort-Object -Property WindowsInstaller

        If (-not $apps) {
            Write-UninstallLog "[$appName] not found. Skipping." -Level 'WARN'
            Continue
        }

        ForEach ($app in $apps) {
            Write-UninstallLog "Removing [$($app.DisplayName)] version [$($app.DisplayVersion)]."

            If ($app.WindowsInstaller) {
                $file = 'msiexec.exe'
                $productCode = $app.ProductCode.ToString().Trim('{}')
                $arguments = "/x {$productCode} /qn REBOOT=ReallySuppress"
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

    Write-UninstallLog "SEL acSELerator RTAC Suite $appVersion uninstall completed successfully."
    Write-UninstallLog "==========================================="

} Catch {
    Write-UninstallLog "Uninstall failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-UninstallLog "==========================================="
    Throw
}
