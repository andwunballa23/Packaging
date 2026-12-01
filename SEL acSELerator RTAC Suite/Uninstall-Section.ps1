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

If (-not ('SelHmiDialog' -as [Type])) {
    [String[]]$selHmiDialogCode = @(
        'using System;'
        'using System.Collections.Generic;'
        'using System.Runtime.InteropServices;'
        'using System.Text;'
        ''
        'public static class SelHmiDialog'
        '{'
        '    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);'
        ''
        '    [DllImport("user32.dll")]'
        '    private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);'
        ''
        '    [DllImport("user32.dll")]'
        '    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);'
        ''
        '    [DllImport("user32.dll", CharSet = CharSet.Unicode)]'
        '    private static extern int GetClassName(IntPtr hWnd, StringBuilder className, int maxCount);'
        ''
        '    [DllImport("user32.dll", CharSet = CharSet.Unicode)]'
        '    private static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int maxCount);'
        ''
        '    [DllImport("user32.dll")]'
        '    public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);'
        ''
        '    public static List<IntPtr> GetDialogs(int processId)'
        '    {'
        '        List<IntPtr> dialogs = new List<IntPtr>();'
        '        EnumWindows(delegate (IntPtr hWnd, IntPtr lParam)'
        '        {'
        '            uint windowProcessId;'
        '            GetWindowThreadProcessId(hWnd, out windowProcessId);'
        '            if (windowProcessId == (uint)processId)'
        '            {'
        '                StringBuilder className = new StringBuilder(256);'
        '                GetClassName(hWnd, className, className.Capacity);'
        '                if (className.ToString() == "#32770")'
        '                {'
        '                    dialogs.Add(hWnd);'
        '                }'
        '            }'
        '            return true;'
        '        }, IntPtr.Zero);'
        '        return dialogs;'
        '    }'
        ''
        '    public static string GetTitle(IntPtr hWnd)'
        '    {'
        '        StringBuilder text = new StringBuilder(512);'
        '        GetWindowText(hWnd, text, text.Capacity);'
        '        return text.ToString();'
        '    }'
        '}'
    )
    Add-Type -TypeDefinition ($selHmiDialogCode -join [Environment]::NewLine)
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

        If ($app.UninstallString -notmatch '^"?([^"]+?\.exe)') {
            Throw "Could not read uninstall string for [$($app.DisplayName)]: [$($app.UninstallString)]"
        }
        $hmiExe  = $Matches[1]
        $hmiDir  = Split-Path -Path $hmiExe -Parent
        $hmiArgs = "/S _?=$hmiDir"

        Write-UninstallLog "Launching: [$hmiExe] $hmiArgs"
        $hmiProc = Start-Process -FilePath $hmiExe -ArgumentList $hmiArgs -PassThru
        $null = $hmiProc.Handle

        $answered = @{}
        $timeout  = (Get-Date).AddMinutes(10)
        While (-not $hmiProc.HasExited -and (Get-Date) -lt $timeout) {
            ForEach ($hwnd in [SelHmiDialog]::GetDialogs($hmiProc.Id)) {
                $key = $hwnd.ToInt64()
                If (-not $answered.ContainsKey($key)) {
                    Write-UninstallLog "Answering Yes to prompt: [$([SelHmiDialog]::GetTitle($hwnd))]"
                    $null = [SelHmiDialog]::PostMessage($hwnd, 0x0111, [IntPtr]6, [IntPtr]::Zero)
                    $answered[$key] = 1
                } ElseIf ($answered[$key] -eq 1) {
                    Write-UninstallLog "Answering OK to prompt: [$([SelHmiDialog]::GetTitle($hwnd))]"
                    $null = [SelHmiDialog]::PostMessage($hwnd, 0x0111, [IntPtr]1, [IntPtr]::Zero)
                    $answered[$key] = 2
                }
            }
            Start-Sleep -Seconds 1
        }

        If (-not $hmiProc.HasExited) {
            $hmiProc | Stop-Process -Force -ErrorAction SilentlyContinue
            Throw "[$($app.DisplayName)] uninstall did not finish within 10 minutes."
        }

        $hmiProc.WaitForExit()
        Write-UninstallLog "[$($app.DisplayName)] exit code: [$($hmiProc.ExitCode)]"

        If ($hmiProc.ExitCode -ne 0) {
            Throw "[$($app.DisplayName)] uninstall exited with code: [$($hmiProc.ExitCode)]"
        }

        If (Test-Path -LiteralPath $app.PSPath) {
            Throw "[$($app.DisplayName)] is still in Add/Remove Programs after uninstall."
        }

        If ((Split-Path -Path $hmiDir -Leaf) -eq 'hmi_runtimes' -and (Test-Path -LiteralPath $hmiDir -PathType Container)) {
            Write-UninstallLog "Removing leftover uninstaller folder: [$hmiDir]"
            Remove-ADTFolder -Path $hmiDir
        }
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
