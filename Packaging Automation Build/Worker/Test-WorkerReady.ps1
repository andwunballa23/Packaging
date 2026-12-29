<#
    Run this on the packaging machine as the packaging service account before connecting anything to Copilot Studio.
    It checks every folder, share, tool and SCCM right the automation needs. It does not create or change anything in SCCM.
#>
param([string]$ConfigPath = 'C:\PackagingAutomation\config.psd1')

$results = New-Object System.Collections.ArrayList
function Test-Item {
    param([string]$Name, [scriptblock]$Check, [string]$Fix)
    try {
        $value = & $Check
        $ok = [bool]$value
        $note = if ($ok) { '' } else { $Fix }
    } catch { $ok = $false; $note = "$Fix ($($_.Exception.Message))" }
    $null = $results.Add([pscustomobject]@{ Check = $Name; Result = $(if ($ok) { 'PASS' } else { 'FAIL' }); Fix = $note })
}
function Test-WriteAccess {
    param([string]$Folder)
    $file = Join-Path $Folder "write-test-$([guid]::NewGuid()).txt"
    Set-Content -LiteralPath $file -Value 'test' -ErrorAction Stop
    Remove-Item -LiteralPath $file -Force -ErrorAction Stop
    $true
}

Import-Module (Join-Path $PSScriptRoot 'PackagingAutomation.psm1') -Force
$config = Import-PackagingConfig $ConfigPath
Write-Host "Running as $env:USERDOMAIN\$env:USERNAME"

Test-Item 'Windows PowerShell 5.1' { $PSVersionTable.PSVersion.Major -eq 5 } 'Run this in Windows PowerShell, not PowerShell 7.'
Test-Item 'Work folder is writable' { Test-WriteAccess $config.WorkRoot } 'Create the WorkRoot folder and give the service account modify rights.'
Test-Item 'PSADT template' { Test-Path -LiteralPath $config.TemplatePath -PathType Leaf } 'Copy the Template folder from the repo.'
Test-Item 'PSADT toolkit' { (Test-Path -LiteralPath (Join-Path $config.ToolkitRoot 'Invoke-AppDeployToolkit.exe')) -and (Test-Path -LiteralPath (Join-Path $config.ToolkitRoot 'PSAppDeployToolkit')) } 'Copy the full team toolkit folder to ToolkitRoot.'
Test-Item 'Toolkit logs go to the log folder' { (Get-Content -LiteralPath (Join-Path $config.ToolkitRoot 'Config\config.psd1') -Raw) -match ('(?im)^\s*LogPath\s*=\s*[''"]' + [regex]::Escape($config.LogFolder)) } "Set LogPath to $($config.LogFolder) in the toolkit's Config\config.psd1."
Test-Item '7-Zip' { Test-Path -LiteralPath $config.SevenZipPath } 'Install 7-Zip.'
Test-Item 'winget (Microsoft apps only)' { $config.WingetPath -and (Test-Path -LiteralPath $config.WingetPath) } 'Optional. Leave it blank if Microsoft installers will come through the intake share.'
Test-Item 'Patch My PC list is current' { ((Get-Date) - (Get-Item -LiteralPath $config.PatchMyPcList).LastWriteTime).TotalDays -le $config.PatchMyPcMaxAgeDays } 'Download the CSV from patchmypc.com/supported-products.'
Test-Item 'Intake share is readable' { $null = Get-ChildItem -LiteralPath $config.IntakeShare -ErrorAction Stop; $true } 'Give the service account read rights.'
Test-Item 'Source share is writable' { Test-WriteAccess $config.SourceShare } 'Give the service account modify rights.'
Test-Item 'SCCM connection' { Connect-Site $config; Pop-Location; $true } 'Install the SCCM console and give the service account its SCCM role.'
Test-Item 'Staged test collection' { Connect-Site $config; try { $c = Get-CMDeviceCollection -Name $config.StagedCollection } finally { Pop-Location }; $c -and $c.MemberCount -le $config.MaxStagedDevices } 'Check the collection name and size limit in the config.'
Test-Item 'Distribution point group' { Connect-Site $config; try { Get-CMDistributionPointGroup -Name $config.DistributionGroup } finally { Pop-Location } } 'Check the group name in the config.'

$results | Format-Table -AutoSize -Wrap
$failed = @($results | Where-Object { $_.Result -eq 'FAIL' -and $_.Check -notlike 'winget*' })
if ($failed.Count) { Write-Host "$($failed.Count) check(s) need fixing before you go on." -ForegroundColor Yellow } else { Write-Host 'This machine is ready.' -ForegroundColor Green }
