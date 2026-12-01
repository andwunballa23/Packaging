Param(
    [Switch]$Uninstall
)

[String[]]$uninstallKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

Function Get-SelEntries {
    Get-ItemProperty -Path $uninstallKeys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -and ($_.Publisher -like '*Schweitzer*' -or $_.DisplayName -like '*SEL*' -or $_.InstallLocation -like '*\SEL\*' -or $_.UninstallString -like '*\SEL\*') }
}

Write-Host ''
Write-Host '===== SEL entries in Add/Remove Programs =====' -ForegroundColor Cyan
ForEach ($entry in Get-SelEntries) {
    Write-Host ''
    Write-Host "DisplayName          : $($entry.DisplayName)" -ForegroundColor Yellow
    Write-Host "DisplayVersion       : $($entry.DisplayVersion)"
    Write-Host "Publisher            : $($entry.Publisher)"
    Write-Host "InstallLocation      : $($entry.InstallLocation)"
    Write-Host "UninstallString      : $($entry.UninstallString)"
    Write-Host "QuietUninstallString : $($entry.QuietUninstallString)"
    Write-Host "Registry key         : $($entry.PSPath -replace '^.*::','')"
}

[String]$hmiDir = 'C:\Program Files\SEL\AcSELerator\DiagramBuilder\hmi_runtimes'
[String]$hmiExe = "$hmiDir\uninstall.exe"

Write-Host ''
Write-Host '===== HMI runtime uninstaller =====' -ForegroundColor Cyan
If (Test-Path -LiteralPath $hmiExe -PathType Leaf) {
    $v = (Get-Item -LiteralPath $hmiExe).VersionInfo
    Write-Host "Path            : $hmiExe"
    Write-Host "FileDescription : $($v.FileDescription)"
    Write-Host "ProductName     : $($v.ProductName)"
    Write-Host "ProductVersion  : $($v.ProductVersion)"
    Write-Host "CompanyName     : $($v.CompanyName)"
    $bytes = [IO.File]::ReadAllBytes($hmiExe)
    $text  = [Text.Encoding]::ASCII.GetString($bytes)
    $found = 'Nullsoft','NSIS','Inno Setup','InstallShield','WixBundle','Advanced Installer' | Where-Object { $text -match [regex]::Escape($_) }
    Write-Host "Installer type  : $(If ($found) { $found -join ', ' } Else { 'not identified' })"
} Else {
    Write-Host "Not found: $hmiExe" -ForegroundColor Red
}

If ($Uninstall) {
    Write-Host ''
    Write-Host '===== Running HMI runtime uninstall (/S, waits) =====' -ForegroundColor Cyan
    $before = @(Get-SelEntries | Select-Object -ExpandProperty DisplayName)
    $proc   = Start-Process -FilePath $hmiExe -ArgumentList "/S _?=$hmiDir" -Wait -PassThru
    Write-Host "Exit code : $($proc.ExitCode)"
    $after  = @(Get-SelEntries | Select-Object -ExpandProperty DisplayName)
    $removed = $before | Where-Object { $_ -notin $after }
    Write-Host "Removed from Add/Remove Programs : $(If ($removed) { $removed -join ', ' } Else { 'nothing' })" -ForegroundColor Yellow
    Write-Host "hmi_runtimes folder still there  : $(Test-Path -LiteralPath $hmiDir)"
}
Write-Host ''
