[String]$logFile    = "C:\distrib\logs\Basler_BESTCOMS_for_DECS400_2.1.0.307_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$msiLogFile = "C:\distrib\logs\Basler_BESTCOMS_for_DECS400_2.1.0.307_MSI_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$installer  = "$($adtSession.DirFiles)\Package_x64.msi"
[String]$cabFile    = "$($adtSession.DirFiles)\MediaAll.cab"
[String]$brandKey   = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\Basler_BESTCOMS_for_DECS400_2.1.0.307_v1.0'
[String]$arpKey     = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Basler_BESTCOMS_for_DECS400_2.1.0.307'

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
    If (-not (Test-Path -LiteralPath $cabFile -PathType Leaf)) {
        Throw "Cab file not found: [$cabFile]"
    }

    [String]$arguments = "/i `"$installer`" /qn BEINGRUNFROMGUI=1 REBOOT=ReallySuppress /L*v `"$msiLogFile`""
    Write-InstallLog "Launching: [msiexec.exe] $arguments"
    $result = Start-ADTProcess -FilePath 'msiexec.exe' -ArgumentList $arguments -WorkingDirectory $adtSession.DirFiles -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
    Write-InstallLog "Installer exit code: [$($result.ExitCode)]"

    If ($result.ExitCode -ne 0 -and $result.ExitCode -ne 3010) {
        Throw "Installer exited with code: [$($result.ExitCode)]. See MSI log: [$msiLogFile]"
    }

    If ($result.ExitCode -eq 3010) {
        Write-InstallLog "Installer returned 3010 (reboot required, suppressed)." -Level 'WARN'
    }

    $productCode = (Get-ADTMsiTableProperty -LiteralPath $installer -Table 'Property').ProductCode
    If (-not $productCode) {
        Throw "Could not read ProductCode from: [$installer]"
    }
    Write-InstallLog "MSI ProductCode: [$productCode]"

    Write-InstallLog "Registering in Add/Remove Programs: [$arpKey]"
    Set-ADTRegistryKey -Key $arpKey -Name 'DisplayName'          -Value 'BESTCOMS for DECS400 64-bit (v2.1.0)'                                        -Type String
    Set-ADTRegistryKey -Key $arpKey -Name 'DisplayVersion'       -Value '2.1.0.307'                                                                   -Type String
    Set-ADTRegistryKey -Key $arpKey -Name 'Publisher'            -Value 'Basler Electric'                                                             -Type String
    Set-ADTRegistryKey -Key $arpKey -Name 'UninstallString'      -Value "MsiExec.exe /X$productCode BEINGRUNFROMGUI=1 REBOOT=ReallySuppress"          -Type String
    Set-ADTRegistryKey -Key $arpKey -Name 'QuietUninstallString' -Value "MsiExec.exe /X$productCode /qn BEINGRUNFROMGUI=1 REBOOT=ReallySuppress"      -Type String
    Set-ADTRegistryKey -Key $arpKey -Name 'NoModify'             -Value 1                                                                             -Type DWord
    Set-ADTRegistryKey -Key $arpKey -Name 'NoRepair'             -Value 1                                                                             -Type DWord
    Set-ADTRegistryKey -Key $arpKey -Name 'InstallDate'          -Value (Get-Date -Format 'yyyyMMdd')                                                 -Type String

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
