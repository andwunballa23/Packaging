[String]$logFile    = "C:\distrib\logs\Yaskawa_SW_A1000.04_Cosmos_USB_Driver_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$msiLogFile = "C:\distrib\logs\Yaskawa_SW_A1000.04_Cosmos_USB_Driver_MSI_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$installer  = "$($adtSession.DirFiles)\setup.msi"
[String]$driverInf  = "$($adtSession.DirFiles)\CpUSB64.inf"
[String]$appExe     = "${env:ProgramFiles(x86)}\Yaskawa\DriveWizard iQpump\YDWIQP.exe"
[String]$brandKey   = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\Yaskawa_SW_A1000.04_Cosmos_USB_Driver_v1.0'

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
Write-InstallLog "Starting Yaskawa SW A1000.04 Cosmos USB Driver install."
Write-InstallLog "Running as: $env:USERNAME"
Write-InstallLog "Source files: $($adtSession.DirFiles)"
Write-InstallLog "==========================================="

Try {
    If (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
        Throw "Installer not found: [$installer]"
    }
    If (-not (Test-Path -LiteralPath $driverInf -PathType Leaf)) {
        Throw "Driver not found: [$driverInf]"
    }

    $certFiles = @(Get-ChildItem -LiteralPath $adtSession.DirFiles -File | Where-Object { $_.Name -like 'Yaskawa*.cer' })
    If ($certFiles.Count -lt 3) {
        Throw "Expected 3 Yaskawa certificates in [$($adtSession.DirFiles)] but found [$($certFiles.Count)]."
    }

    ForEach ($certFile in $certFiles) {
        Write-InstallLog "Adding certificate to TrustedPublisher: [$($certFile.Name)]"
        $certResult = Start-ADTProcess -FilePath 'certutil.exe' -ArgumentList "-addstore -f TrustedPublisher `"$($certFile.FullName)`"" -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
        Write-InstallLog "certutil exit code: [$($certResult.ExitCode)]"
        If ($certResult.ExitCode -ne 0) {
            Throw "Could not add certificate: [$($certFile.Name)]. Exit code: [$($certResult.ExitCode)]"
        }
    }

    $msiInfo = Get-ADTMsiTableProperty -LiteralPath $installer -Table 'Property'
    [String]$productCode = $msiInfo.ProductCode
    [String]$realCode = $msiInfo.ProductCodeInherited
    If (-not $productCode -or -not $realCode) {
        Throw "Could not read the product codes from: [$installer]"
    }
    Write-InstallLog "MSI: [$($msiInfo.ProductName)] version [$($msiInfo.ProductVersion)] ProductCode [$productCode]"

    [String]$arguments = "/i `"$installer`" /qn ALLUSERS=1 REBOOT=ReallySuppress /L*v `"$msiLogFile`""
    Write-InstallLog "Launching: [msiexec.exe] $arguments"
    $result = Start-ADTProcess -FilePath 'msiexec.exe' -ArgumentList $arguments -WorkingDirectory $adtSession.DirFiles -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
    Write-InstallLog "Installer exit code: [$($result.ExitCode)]"

    If ($result.ExitCode -ne 0 -and $result.ExitCode -ne 3010) {
        Throw "Installer exited with code: [$($result.ExitCode)]. See MSI log: [$msiLogFile]"
    }

    If ($result.ExitCode -eq 3010) {
        Write-InstallLog "Installer returned 3010 (reboot required, suppressed)." -Level 'WARN'
    }

    [String]$realKey32 = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$realCode"
    [String]$realKey64 = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$realCode"
    [DateTime]$startTime = Get-Date
    [DateTime]$deadline = $startTime.AddMinutes(15)
    Write-InstallLog "setup.msi started the DriveWizard installer in the background. Waiting for it to finish."

    While ($true) {
        $running = Get-Process -Name $realCode, 'x64DPInst' -ErrorAction SilentlyContinue
        If (-not $running) {
            If (((Test-Path -LiteralPath $realKey32) -or (Test-Path -LiteralPath $realKey64)) -and (Test-Path -LiteralPath $appExe -PathType Leaf)) {
                Break
            }
            If ((Get-Date) -gt $startTime.AddMinutes(2)) {
                Throw "The DriveWizard installer stopped but DriveWizard iQpump is not installed. See MSI log: [$msiLogFile]"
            }
        }
        If ((Get-Date) -gt $deadline) {
            Throw "The DriveWizard installer did not finish within 15 minutes. It may be waiting on a prompt."
        }
        Start-Sleep -Seconds 5
    }
    Write-InstallLog "DriveWizard iQpump is installed: [$appExe]"

    [String]$driverArgs = "/add-driver `"$driverInf`" /install"
    Write-InstallLog "Launching: [pnputil.exe] $driverArgs"
    $driverResult = Start-ADTProcess -FilePath 'pnputil.exe' -ArgumentList $driverArgs -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
    Write-InstallLog "pnputil exit code: [$($driverResult.ExitCode)]"

    If ($driverResult.ExitCode -notin 0, 259, 3010) {
        Throw "Driver install exited with code: [$($driverResult.ExitCode)]"
    }

    If ((& pnputil.exe /enum-drivers | Out-String) -notmatch 'Original Name:\s+cpusb64\.inf') {
        Throw "pnputil returned [$($driverResult.ExitCode)] but the COSMOS USB driver is not in the driver store."
    }
    Write-InstallLog "COSMOS USB driver is in the driver store."

    $now = Get-Date
    Write-InstallLog "Writing branding key: [$brandKey]"
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductName'      -Value 'Yaskawa_SW_A1000.04_Cosmos_USB_Driver_v1.0' -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductVersion'   -Value 'A1000.04'                                           -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationDate' -Value $now.ToShortDateString()                             -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationTime' -Value $now.ToShortTimeString()                             -Type String

    Write-InstallLog "Yaskawa SW A1000.04 Cosmos USB Driver install completed successfully."
    Write-InstallLog "==========================================="

} Catch {
    Write-InstallLog "Install failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-InstallLog "==========================================="
    Throw
}
