[String]$logFile    = "C:\distrib\logs\Beckwith_TapTalk_01.08.06_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$msiLogFile = "C:\distrib\logs\Beckwith_TapTalk_01.08.06_MSI_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$installer  = "$($adtSession.DirFiles)\TapTalkSetup.msi"
[String]$transform  = "$($adtSession.DirFiles)\Beckwith_TapTalk_01.08.06_v1.0.Mst"
[String]$brandKey   = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\Beckwith_TapTalk_01.08.06_v1.0'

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
Write-InstallLog "Starting Beckwith TapTalk 01.08.06 install."
Write-InstallLog "Running as: $env:USERNAME"
Write-InstallLog "Source files: $($adtSession.DirFiles)"
Write-InstallLog "==========================================="

Try {
    If (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
        Throw "Installer not found: [$installer]"
    }

    If (-not (Test-Path -LiteralPath $transform -PathType Leaf)) {
        Throw "Transform not found: [$transform]"
    }

    $msiInfo = Get-ADTMsiTableProperty -LiteralPath $installer -TransformPath $transform -Table 'Property'
    [String]$productCode = $msiInfo.ProductCode
    If (-not $productCode) {
        Throw "Could not read ProductCode from: [$installer]"
    }
    Write-InstallLog "MSI: [$($msiInfo.ProductName)] version [$($msiInfo.ProductVersion)] ProductCode [$productCode]"

    [String]$arguments = "/i `"$installer`" TRANSFORMS=`"$transform`" /qn ALLUSERS=1 REBOOT=ReallySuppress /L*v `"$msiLogFile`""
    Write-InstallLog "Launching: [msiexec.exe] $arguments"
    $result = Start-ADTProcess -FilePath 'msiexec.exe' -ArgumentList $arguments -WorkingDirectory $adtSession.DirFiles -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
    Write-InstallLog "Installer exit code: [$($result.ExitCode)]"

    If ($result.ExitCode -ne 0 -and $result.ExitCode -ne 3010) {
        Throw "Installer exited with code: [$($result.ExitCode)]. See MSI log: [$msiLogFile]"
    }

    If ($result.ExitCode -eq 3010) {
        Write-InstallLog "Installer returned 3010 (reboot required, suppressed)." -Level 'WARN'
    }

    [String]$key64 = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$productCode"
    [String]$key32 = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$productCode"
    If (-not (Test-Path -LiteralPath $key64) -and -not (Test-Path -LiteralPath $key32)) {
        Throw "Installer returned [$($result.ExitCode)] but the product is not registered. See MSI log: [$msiLogFile]"
    }

    $now = Get-Date
    Write-InstallLog "Writing branding key: [$brandKey]"
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductName'      -Value 'Beckwith_TapTalk_01.08.06_v1.0' -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductVersion'   -Value '01.08.06'                       -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationDate' -Value $now.ToShortDateString()         -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationTime' -Value $now.ToShortTimeString()         -Type String

    Write-InstallLog "Beckwith TapTalk 01.08.06 install completed successfully."
    Write-InstallLog "==========================================="

} Catch {
    Write-InstallLog "Install failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-InstallLog "==========================================="
    Throw
}
