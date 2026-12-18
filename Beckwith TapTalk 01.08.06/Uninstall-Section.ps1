[String]$logFile    = "C:\distrib\logs\Beckwith_TapTalk_01.08.06_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$msiLogFile = "C:\distrib\logs\Beckwith_TapTalk_01.08.06_MSI_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$installer  = "$($adtSession.DirFiles)\TapTalkSetup.msi"
[String]$transform  = "$($adtSession.DirFiles)\Beckwith_TapTalk_01.08.06_v1.0.Mst"
[String]$brandKey   = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\Beckwith_TapTalk_01.08.06_v1.0'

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
Write-UninstallLog "Starting Beckwith TapTalk 01.08.06 uninstall."
Write-UninstallLog "Running as: $env:USERNAME"
Write-UninstallLog "==========================================="

Try {
    If (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
        Throw "MSI not found: [$installer]"
    }

    If (-not (Test-Path -LiteralPath $transform -PathType Leaf)) {
        Throw "Transform not found: [$transform]"
    }

    [String]$productCode = (Get-ADTMsiTableProperty -LiteralPath $installer -TransformPath $transform -Table 'Property').ProductCode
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

    Write-UninstallLog "Removing branding key: [$brandKey]"
    Remove-ADTRegistryKey -Key $brandKey

    Write-UninstallLog "Beckwith TapTalk 01.08.06 uninstall completed successfully."
    Write-UninstallLog "==========================================="

} Catch {
    Write-UninstallLog "Uninstall failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-UninstallLog "==========================================="
    Throw
}
