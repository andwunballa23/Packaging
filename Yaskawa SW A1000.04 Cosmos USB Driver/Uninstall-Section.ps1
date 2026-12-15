[String]$logFile    = "C:\distrib\logs\Yaskawa_SW_A1000.04_Cosmos_USB_Driver_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$msiLogFile = "C:\distrib\logs\Yaskawa_SW_A1000.04_Cosmos_USB_Driver_MSI_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$installer  = "$($adtSession.DirFiles)\setup.msi"
[String]$appExe     = "${env:ProgramFiles(x86)}\Yaskawa\DriveWizard iQpump\YDWIQP.exe"
[String[]]$appKeys  = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\DriveWizard iQpump', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\DriveWizard iQpump'
[String]$brandKey   = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\Yaskawa_SW_A1000.04_Cosmos_USB_Driver_v1.0'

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
Write-UninstallLog "Starting Yaskawa SW A1000.04 Cosmos USB Driver uninstall."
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

    $appKey = $appKeys | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    If ($appKey) {
        [String]$uninstallString = (Get-ItemProperty -LiteralPath $appKey).UninstallString
        If ($uninstallString -notmatch '^"([^"]+\.exe)"') {
            Throw "Could not read the DriveWizard uninstall string: [$uninstallString]"
        }
        [String]$appUninstaller = $Matches[1]
        [String]$appArgs = '/s MODIFY=FALSE REMOVE=TRUE UNINSTALL=YES'
        Write-UninstallLog "Launching: [$appUninstaller] $appArgs"
        $appResult = Start-ADTProcess -FilePath $appUninstaller -ArgumentList $appArgs -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
        Write-UninstallLog "DriveWizard uninstall exit code: [$($appResult.ExitCode)]"

        [DateTime]$deadline = (Get-Date).AddMinutes(10)
        While ((Test-Path -LiteralPath $appKey) -or (Test-Path -LiteralPath $appExe)) {
            If ((Get-Date) -gt $deadline) {
                Throw "DriveWizard iQpump was not removed within 10 minutes. It may be waiting on a prompt."
            }
            Start-Sleep -Seconds 5
        }
        Write-UninstallLog "DriveWizard iQpump removed."
    } Else {
        Write-UninstallLog "DriveWizard iQpump not found. Skipping." -Level 'WARN'
    }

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

    $leftover = Get-ADTApplication -Name 'DriveWizard iQpump' -NameMatch 'Contains'
    If ($leftover) {
        Throw "DriveWizard iQpump is still in Add/Remove Programs. See MSI log: [$msiLogFile]"
    }

    $driverBlocks = (& pnputil.exe /enum-drivers | Out-String) -split '\r?\n\s*\r?\n' | Where-Object { $_ -match 'Original Name:\s+(cpusb32|cpusb64|jvop-181|yaskawadrive)\.inf' }
    If (-not $driverBlocks) {
        Write-UninstallLog "Yaskawa drivers not found in the driver store. Skipping." -Level 'WARN'
    }

    ForEach ($driverBlock in $driverBlocks) {
        If ($driverBlock -match 'Published Name:\s+(oem\d+\.inf)') {
            [String]$driverName = $Matches[1]
            Write-UninstallLog "Removing Yaskawa driver: [$driverName]"
            $driverResult = Start-ADTProcess -FilePath 'pnputil.exe' -ArgumentList "/delete-driver $driverName /uninstall" -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
            Write-UninstallLog "pnputil exit code: [$($driverResult.ExitCode)]"
            If ($driverResult.ExitCode -notin 0, 3010) {
                Throw "Could not remove driver [$driverName]. Exit code: [$($driverResult.ExitCode)]"
            }
        }
    }

    Write-UninstallLog "Removing branding key: [$brandKey]"
    Remove-ADTRegistryKey -Key $brandKey

    Write-UninstallLog "Yaskawa SW A1000.04 Cosmos USB Driver uninstall completed successfully."
    Write-UninstallLog "==========================================="

} Catch {
    Write-UninstallLog "Uninstall failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-UninstallLog "==========================================="
    Throw
}
