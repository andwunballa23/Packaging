[String]$logFile  = "C:\distrib\logs\FLEXIM_FluxDiag_2.10.0_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$brandKey = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\FLEXIM_FluxDiag_2.10.0_v1.0'
[String[]]$msiFiles = @(
    'FluxDiag 2.10.0.msi'
    'FluxDiag Reader 2.40.1.msi'
)
[String[]]$desktopShortcuts = @(
    "$envCommonDesktop\FluxDiag 2.10.0.lnk"
    "$envCommonDesktop\FluxDiag Reader 2.40.1.lnk"
)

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
Write-InstallLog "Starting FLEXIM FluxDiag 2.10.0 and FluxDiag Reader 2.40.1 install."
Write-InstallLog "Running as: $env:USERNAME"
Write-InstallLog "Source files: $($adtSession.DirFiles)"
Write-InstallLog "==========================================="

Try {
    ForEach ($msiFile in $msiFiles) {
        [String]$msiPath    = "$($adtSession.DirFiles)\$msiFile"
        [String]$msiName    = [System.IO.Path]::GetFileNameWithoutExtension($msiFile) -replace ' ', '_'
        [String]$msiLogFile = "C:\distrib\logs\FLEXIM_$($msiName)_MSI_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"

        If (-not (Test-Path -LiteralPath $msiPath -PathType Leaf)) {
            Throw "Installer not found: [$msiPath]"
        }

        [String]$arguments = "/i `"$msiPath`" /qn REBOOT=ReallySuppress /L*v `"$msiLogFile`""
        Write-InstallLog "Launching: [msiexec.exe] $arguments"
        $result = Start-ADTProcess -FilePath 'msiexec.exe' -ArgumentList $arguments -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
        Write-InstallLog "[$msiFile] exit code: [$($result.ExitCode)]"

        If ($result.ExitCode -ne 0 -and $result.ExitCode -ne 3010) {
            Throw "[$msiFile] exited with code: [$($result.ExitCode)]. See MSI log: [$msiLogFile]"
        }

        If ($result.ExitCode -eq 3010) {
            Write-InstallLog "[$msiFile] returned 3010 (reboot required, suppressed)." -Level 'WARN'
        }
    }

    ForEach ($shortcut in $desktopShortcuts) {
        If (Test-Path -LiteralPath $shortcut -PathType Leaf) {
            Write-InstallLog "Removing desktop shortcut: [$shortcut]"
            Remove-ADTFile -Path $shortcut
        } Else {
            Write-InstallLog "Desktop shortcut not found, skipping: [$shortcut]" -Level 'WARN'
        }
    }

    $now = Get-Date
    Write-InstallLog "Writing branding key: [$brandKey]"
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductName'      -Value 'FLEXIM_FluxDiag_2.10.0_v1.0' -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductVersion'   -Value '2.10.0'                      -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationDate' -Value $now.ToShortDateString()      -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationTime' -Value $now.ToShortTimeString()      -Type String

    Write-InstallLog "FLEXIM FluxDiag 2.10.0 and FluxDiag Reader 2.40.1 install completed successfully."
    Write-InstallLog "==========================================="

} Catch {
    Write-InstallLog "Install failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-InstallLog "==========================================="
    Throw
}
