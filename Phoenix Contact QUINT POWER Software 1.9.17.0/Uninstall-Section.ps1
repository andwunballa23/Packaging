[String]$logFile    = "C:\distrib\logs\Phoenix_Contact_QUINT_POWER_Software_1.9.17.0_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$msiLogFile = "C:\distrib\logs\Phoenix_Contact_QUINT_POWER_Software_1.9.17.0_MSI_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$installer  = "$($adtSession.DirFiles)\QUINT POWER Software.msi"
[String]$brandKey   = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\Phoenix_Contact_QUINT_POWER_Software_1.9.17.0_v1.0'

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
Write-UninstallLog "Starting Phoenix Contact QUINT POWER Software 1.9.17.0 uninstall."
Write-UninstallLog "Running as: $env:USERNAME"
Write-UninstallLog "==========================================="

Try {
    If (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
        Throw "MSI not found: [$installer]"
    }

    [String]$productCode = (Get-ADTMsiTableProperty -LiteralPath $installer -Table 'Property').ProductCode
    If (-not $productCode) {
        Throw "Could not read ProductCode from: [$installer]"
    }
    Write-UninstallLog "MSI ProductCode: [$productCode]"

    [String]$arguments = "/x $productCode /qn REBOOT=ReallySuppress /L*v `"$msiLogFile`""
    Write-UninstallLog "Launching: [msiexec.exe] $arguments"
    $result = Start-ADTProcess -FilePath 'msiexec.exe' -ArgumentList $arguments -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
    Write-UninstallLog "Uninstall exit code: [$($result.ExitCode)]"

    If ($result.ExitCode -notin 0, 1605, 3010) {
        Throw "Uninstall exited with code: [$($result.ExitCode)]. See MSI log: [$msiLogFile]"
    }

    If ($result.ExitCode -eq 1605) {
        Write-UninstallLog "Product was not installed. Nothing to remove." -Level 'WARN'
    }

    If ($result.ExitCode -eq 3010) {
        Write-UninstallLog "Uninstall returned 3010 (reboot required, suppressed)." -Level 'WARN'
    }

    $driverApps = Get-ADTApplication -Name 'Windows Driver Package - Elatec' -NameMatch 'Contains'
    ForEach ($driverApp in $driverApps) {
        If ("$($driverApp.UninstallString)" -match '^"?(.+?\.exe)"?\s+(.+)$') {
            [String]$driverFile = $Matches[1]
            [String]$driverArgs = "$($Matches[2].Trim()) /S"
            If ($driverArgs -match '([A-Za-z]:\\[^"]+?\.inf)' -and (Test-Path -LiteralPath $Matches[1])) {
                Write-UninstallLog "Removing [$($driverApp.DisplayName)]: [$driverFile] $driverArgs"
                $driverResult = Start-ADTProcess -FilePath $driverFile -ArgumentList $driverArgs -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
                Write-UninstallLog "Driver package exit code: [$($driverResult.ExitCode)]"
            } Else {
                Write-UninstallLog "Driver files for [$($driverApp.DisplayName)] are already gone."
            }
        }
    }

    $driverBlocks = (& pnputil.exe /enum-drivers | Out-String) -split '\r?\n\s*\r?\n' | Where-Object { $_ -match 'Provider Name:\s+Elatec' }
    If (-not $driverBlocks) {
        Write-UninstallLog "No Elatec driver left in the driver store."
    }

    ForEach ($driverBlock in $driverBlocks) {
        If ($driverBlock -match 'Published Name:\s+(oem\d+\.inf)') {
            [String]$driverInf = $Matches[1]
            Write-UninstallLog "Removing Elatec driver: [$driverInf]"
            $driverResult = Start-ADTProcess -FilePath 'pnputil.exe' -ArgumentList "/delete-driver $driverInf /uninstall" -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
            Write-UninstallLog "pnputil exit code: [$($driverResult.ExitCode)]"
            If ($driverResult.ExitCode -notin 0, 3010) {
                Throw "Could not remove driver [$driverInf]. Exit code: [$($driverResult.ExitCode)]"
            }
        }
    }

    $driverLeft = (& pnputil.exe /enum-drivers | Out-String) -match 'Provider Name:\s+Elatec'
    If ($driverLeft) {
        Throw "Elatec driver is still in the driver store."
    }

    $arpRoots = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    $driverEntries = Get-ChildItem -LiteralPath $arpRoots | Where-Object { "$($_.GetValue('DisplayName'))" -like 'Windows Driver Package - Elatec*' }
    ForEach ($driverEntry in $driverEntries) {
        Write-UninstallLog "Removing leftover Programs and Features entry: [$($driverEntry.Name)]"
        Remove-Item -LiteralPath $driverEntry.PSPath -Recurse -Force -ErrorAction Stop
    }

    Write-UninstallLog "Removing branding key: [$brandKey]"
    Remove-ADTRegistryKey -Key $brandKey

    Write-UninstallLog "Phoenix Contact QUINT POWER Software 1.9.17.0 uninstall completed successfully."
    Write-UninstallLog "==========================================="

} Catch {
    Write-UninstallLog "Uninstall failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-UninstallLog "==========================================="
    Throw
}
