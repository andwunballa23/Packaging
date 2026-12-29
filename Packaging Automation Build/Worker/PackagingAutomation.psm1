#requires -Version 5.1
<#
    Packaging automation worker module.
    Runs on the packaging machine. Every step takes a request, does one job and returns one result object.
    Every step can be run again safely, because an interrupted runbook starts over from the top.
    Installer handling, SCCM steps and handoff files are based on PackageFoundry by Biggoan1.
#>

Set-StrictMode -Version 2.0

$script:Steps = 'CheckCatalog', 'Intake', 'Identify', 'Build', 'Verify', 'Import', 'CheckTesting'

# What an agent or person may change, and the step the package has to go back to when it changes.
$script:ChangeRules = @{
    PrimaryInstaller   = 'Identify'
    Route              = 'Identify'
    ProductName        = 'Build'
    Vendor             = 'Build'
    Version            = 'Build'
    SilentArguments    = 'Build'
    ArpName            = 'Build'
    UninstallArguments = 'Build'
    ProcessesToClose   = 'Build'
}
$script:Routes = 'Msi', 'InstallShieldMsi', 'InstallShieldScript', 'Inno', 'Nsis', 'Burn', 'CustomExe'
# Problems the exception agent can work on. Every other code goes straight to the team.
$script:AgentCodes = 'NoSilentSwitch', 'MissingDetails', 'MultipleInstallers', 'WrongRoute', 'UnsafeText', 'ArpNameTooShort', 'ChangeNotAllowed', 'TestFailed'
$script:SafeText = '^[A-Za-z0-9][A-Za-z0-9 ._+(),&/-]*$'

#region Helpers

function ConvertTo-Hashtable {
    param($InputObject)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $table = @{}
        foreach ($key in $InputObject.Keys) { $table[[string]$key] = ConvertTo-Hashtable $InputObject[$key] }
        return $table
    }
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $table = @{}
        foreach ($property in $InputObject.PSObject.Properties) { $table[$property.Name] = ConvertTo-Hashtable $property.Value }
        return $table
    }
    if ($InputObject -is [System.Collections.IEnumerable] -and $InputObject -isnot [string]) {
        $list = @(foreach ($item in $InputObject) { ConvertTo-Hashtable $item })
        return , $list
    }
    return $InputObject
}

function Get-Value {
    param([hashtable]$Table, [string]$Name, $Default = '')
    if ($null -ne $Table -and $Table.ContainsKey($Name) -and $null -ne $Table[$Name] -and "$($Table[$Name])" -ne '') { return $Table[$Name] }
    return $Default
}

function New-StepResult {
    param(
        [Parameter(Mandatory)][string]$Step,
        [Parameter(Mandatory)][ValidateSet('Continue', 'Review', 'Testing', 'NeedsDecision', 'NeedsTeam')][string]$Outcome,
        [string]$NextStep = '',
        [string]$Code = '',
        [Parameter(Mandatory)][string]$Message,
        [hashtable]$Details = @{},
        [hashtable]$Manifest
    )
    $package = @{}
    foreach ($name in 'ProductName', 'Vendor', 'Version', 'Architecture', 'Route', 'PrimaryInstaller', 'SilentArguments',
        'ArpName', 'ProductCode', 'ApplicationName', 'PackageFolder', 'SharePath') {
        $package[$name] = [string](Get-Value $Manifest $name '')
    }
    [pscustomobject]@{
        step     = $Step
        outcome  = $Outcome
        nextStep = $NextStep
        code     = $Code
        message  = $Message
        details  = [pscustomobject]$Details
        package  = [pscustomobject]$package
    }
}

# Stops the step and asks for a decision. Used for problems someone can act on, not for crashes.
function Stop-ForDecision {
    param([Parameter(Mandatory)][string]$Code, [Parameter(Mandatory)][string]$Message, [hashtable]$Details = @{})
    $exception = New-Object System.InvalidOperationException $Message
    $exception.Data['Code'] = $Code
    $exception.Data['Details'] = $Details
    throw $exception
}

function ConvertTo-PsLiteral {
    param([string]$Text)
    if ($Text -match '[\x00-\x1F]') { Stop-ForDecision 'UnsafeText' 'A value has a line break or control character in it. Use plain text.' }
    return "'" + [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($Text) + "'"
}

function Assert-SafeText {
    param([string]$Name, [string]$Text)
    if ($Text -notmatch $script:SafeText -or $Text.Length -gt 120) {
        Stop-ForDecision 'UnsafeText' "$Name [$Text] has characters that can't be used in a package. Use letters, numbers, spaces and . _ + - ( ) , & /"
    }
}

function Get-RequestFolder {
    param([hashtable]$Config, [string]$RequestId)
    if ($RequestId -notmatch '^[A-Za-z0-9-]{3,40}$') { throw "Request number [$RequestId] is not valid." }
    return (Join-Path $Config.WorkRoot $RequestId)
}

function Read-Manifest {
    param([hashtable]$Config, [string]$RequestId)
    $path = Join-Path (Get-RequestFolder $Config $RequestId) 'manifest.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return @{ RequestId = $RequestId } }
    return (ConvertTo-Hashtable (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json))
}

function Save-Manifest {
    param([hashtable]$Config, [hashtable]$Manifest)
    $folder = Get-RequestFolder $Config $Manifest.RequestId
    if (-not (Test-Path -LiteralPath $folder)) { $null = New-Item -Path $folder -ItemType Directory -Force }
    [pscustomobject]$Manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $folder 'manifest.json') -Encoding UTF8
}

function Get-FileList {
    param([string]$Folder)
    $root = (Get-Item -LiteralPath $Folder).FullName.TrimEnd('\', '/')
    @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force | Sort-Object FullName | ForEach-Object {
            @{ Path = $_.FullName.Substring($root.Length + 1).Replace('/', '\'); Hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }
        })
}

function Reset-Folder {
    param([hashtable]$Config, [string]$Folder)
    # Only ever clears folders inside the work area.
    $root = [System.IO.Path]::GetFullPath($Config.WorkRoot).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    $full = [System.IO.Path]::GetFullPath($Folder)
    if (-not $full.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) { throw "Refusing to clear [$full]. It is outside the work folder." }
    if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Recurse -Force }
    $null = New-Item -Path $full -ItemType Directory -Force
}

function Join-FilesPath {
    param([string]$Folder, [string]$Relative)
    return (Join-Path $Folder $Relative.Replace('\', [string][System.IO.Path]::DirectorySeparatorChar))
}

#endregion

#region Step 1: catalog check

function Get-CatalogKey {
    param([string]$Text)
    return (($Text -replace '(?i)\b(x64|x86|64-bit|32-bit|v?\d+(\.\d+)*)\b', ' ') -replace '[^A-Za-z0-9]+', ' ').Trim().ToLowerInvariant()
}

function Find-PatchMyPcMatch {
    param([hashtable]$Config, [string]$Name)
    if (-not (Test-Path -LiteralPath $Config.PatchMyPcList -PathType Leaf)) {
        Stop-ForDecision 'CatalogUnavailable' 'The Patch My PC product list is missing on the packaging machine, so the check could not run.'
    }
    $age = ((Get-Date) - (Get-Item -LiteralPath $Config.PatchMyPcList).LastWriteTime).TotalDays
    if ($age -gt $Config.PatchMyPcMaxAgeDays) {
        Stop-ForDecision 'CatalogUnavailable' "The Patch My PC product list is $([int]$age) days old. Download a fresh one before packaging."
    }
    $key = Get-CatalogKey $Name
    if ($key.Length -lt 3) { return @() }
    @(Get-Content -LiteralPath $Config.PatchMyPcList -Encoding UTF8 | ForEach-Object {
            $line = $_
            $first = ($line -split ',')[0].Trim('"', ' ')
            $lineKey = Get-CatalogKey $first
            if ($lineKey.Length -ge 3 -and ((" $lineKey ").Contains(" $key ") -or (" $key ").Contains(" $lineKey "))) { $first }
        } | Select-Object -Unique -First 10)
}

function Invoke-CheckCatalogStep {
    param([hashtable]$Config, [hashtable]$Request, [hashtable]$Manifest)
    $name = Get-Value $Request 'applicationName' (Get-Value $Request 'folderName' (Get-Value $Request 'wingetId'))
    $approvals = @(Get-Value $Request 'approvals' @())
    if ($approvals -notcontains 'PackageAnyway') {
        $found = @(Find-PatchMyPcMatch $Config $name)
        if ($found.Count -gt 0) {
            Stop-ForDecision 'InPatchMyPc' "Patch My PC may already cover this: $($found -join ', '). The team decides if we still package it." @{ matches = $found }
        }
    }
    New-StepResult -Step 'CheckCatalog' -Outcome Continue -NextStep 'Intake' -Message "Patch My PC does not cover [$name], or the team approved packaging it." -Manifest $Manifest
}

#endregion

#region Step 2: intake

function Save-WingetInstaller {
    param([hashtable]$Config, [string]$WingetId, [string]$Destination)
    if ($WingetId -notmatch '^[A-Za-z0-9][A-Za-z0-9.+-]*$') { Stop-ForDecision 'UnsafeText' "Winget ID [$WingetId] is not valid." }
    if (-not $Config.WingetPath -or -not (Test-Path -LiteralPath $Config.WingetPath)) {
        Stop-ForDecision 'WingetUnavailable' 'winget is not set up on the packaging machine. Put the Microsoft installer in the intake share instead.'
    }
    if ($WingetId -notlike 'Microsoft.*') {
        $show = & $Config.WingetPath show --id $WingetId --exact --accept-source-agreements --disable-interactivity | Out-String
        if ($show -notmatch '(?im)^\s*Publisher:\s*Microsoft\b') {
            Stop-ForDecision 'NotMicrosoft' "[$WingetId] is not a Microsoft app. winget is only used for Microsoft apps. Put the installer in the intake share."
        }
    }
    $output = & $Config.WingetPath download --id $WingetId --exact --download-directory $Destination --skip-license `
        --accept-source-agreements --accept-package-agreements --disable-interactivity | Out-String
    if ($LASTEXITCODE -ne 0) { Stop-ForDecision 'DownloadFailed' "winget could not download [$WingetId]. $($output.Trim())" }
}

function Expand-Installer {
    param([hashtable]$Config, [string]$Path, [string]$Destination)
    if (-not (Test-Path -LiteralPath $Config.SevenZipPath)) { Stop-ForDecision 'SevenZipMissing' '7-Zip is not installed on the packaging machine.' }
    $null = & $Config.SevenZipPath x $Path "-o$Destination" -y
    return ($LASTEXITCODE -eq 0)
}

function Invoke-IntakeStep {
    param([hashtable]$Config, [hashtable]$Request, [hashtable]$Manifest)
    $source = Join-Path (Get-RequestFolder $Config $Manifest.RequestId) 'Source'
    Reset-Folder $Config $source
    $wingetId = [string](Get-Value $Request 'wingetId')

    if ($wingetId) {
        Save-WingetInstaller $Config $wingetId $source
        $Manifest.SourceNote = "winget download, $wingetId"
    } else {
        $folderName = [string](Get-Value $Request 'folderName')
        if (-not $folderName) { Stop-ForDecision 'NoInstaller' 'No intake folder was given.' }
        if ($folderName -match '[\\/:*?"<>|]' -or $folderName -match '^\.+$') { Stop-ForDecision 'UnsafeText' "[$folderName] has to be a folder name, not a path." }
        $from = Join-Path $Config.IntakeShare $folderName
        if (-not (Test-Path -LiteralPath $from -PathType Container)) {
            Stop-ForDecision 'NoInstaller' "There is no folder named [$folderName] in the intake share."
        }
        Get-ChildItem -LiteralPath $from -Force | Copy-Item -Destination $source -Recurse -Force
        $Manifest.SourceNote = "Intake folder, $folderName"
    }

    $files = @(Get-ChildItem -LiteralPath $source -Recurse -File -Force)
    if ($files.Count -eq 0) { Stop-ForDecision 'NoInstaller' 'The intake folder is empty.' }
    if ($files.Count -eq 1 -and $files[0].Extension -match '^\.(zip|7z|rar)$') {
        $archive = $files[0].FullName
        if (-not (Expand-Installer $Config $archive $source)) { Stop-ForDecision 'BadArchive' "Could not open [$($files[0].Name)]. It may be damaged or have a password." }
        Remove-Item -LiteralPath $archive -Force
    }

    $Manifest.Files = Get-FileList $source
    New-StepResult -Step 'Intake' -Outcome Continue -NextStep 'Identify' -Message "Copied $(@($Manifest.Files).Count) files from the source." -Manifest $Manifest
}

#endregion

#region Step 3: identify the installer

function Get-MsiInfo {
    param([string]$Path, [string]$TransformPath)
    $installer = New-Object -ComObject WindowsInstaller.Installer
    $database = $installer.OpenDatabase($Path, 0)
    if ($TransformPath) { $database.ApplyTransform($TransformPath, 63) }
    $view = $database.OpenView('SELECT Property, Value FROM Property')
    $view.Execute()
    $info = @{}
    while ($null -ne ($record = $view.Fetch())) { $info[$record.StringData(1)] = $record.StringData(2) }
    $view.Close()
    $platform = [string]$installer.SummaryInformation($Path, 0).Property(7)
    $info['Architecture'] = if ($platform -match '(?i)arm64') { 'arm64' } elseif ($platform -match '(?i)x64|intel64|amd64') { 'x64' } else { 'x86' }
    foreach ($comObject in $view, $database, $installer) { $null = [System.Runtime.InteropServices.Marshal]::ReleaseComObject($comObject) }
    return $info
}

function Get-FileVersionInfo {
    param([string]$Path)
    $info = (Get-Item -LiteralPath $Path).VersionInfo
    @{
        ProductName      = "$($info.ProductName)".Trim()
        CompanyName      = "$($info.CompanyName)".Trim()
        ProductVersion   = "$($info.ProductVersion)".Trim()
        FileVersion      = "$($info.FileVersion)".Trim()
        OriginalFilename = "$($info.OriginalFilename)".Trim()
        Comments         = "$($info.Comments)".Trim()
    }
}

function Get-ExeType {
    param([string]$Path, [hashtable]$VersionInfo)
    $stream = [System.IO.File]::Open($Path, 'Open', 'Read', 'Read')
    try {
        $size = [int][Math]::Min($stream.Length, 8MB)
        $buffer = New-Object byte[] $size
        $read = 0
        while ($read -lt $size) {
            $count = $stream.Read($buffer, $read, $size - $read)
            if ($count -le 0) { break }
            $read += $count
        }
    } finally { $stream.Dispose() }
    $text = [System.Text.Encoding]::GetEncoding(28591).GetString($buffer, 0, $read)

    if ($text.Contains('.wixburn')) { return 'Burn' }
    if ($text.Contains('Inno Setup') -or $text.Contains('JR.Inno.Setup') -or $VersionInfo.Comments -match 'Inno Setup') { return 'Inno' }
    if ($text.Contains('Nullsoft.NSIS') -or $text.Contains('NullsoftInst')) { return 'Nsis' }
    if ($VersionInfo.OriginalFilename -match 'InstallShield' -or $text.Contains('InstallShield')) {
        $folder = Split-Path $Path -Parent
        $ini = Join-Path $folder 'setup.ini'
        $isScript = (Test-Path -LiteralPath (Join-Path $folder 'setup.inx')) -or
            ((Test-Path -LiteralPath $ini) -and (Get-Content -LiteralPath $ini -Raw) -match '(?im)^\s*ScriptDriven\s*=\s*[1-9]')
        if ($isScript) { return 'InstallShieldScript' }
        return 'InstallShieldMsi'
    }
    return 'Unknown'
}

function Select-PrimaryInstaller {
    param([string]$Source, [string]$Chosen)
    if ($Chosen) {
        $path = [System.IO.Path]::GetFullPath((Join-FilesPath $Source $Chosen))
        $root = [System.IO.Path]::GetFullPath($Source).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
        if (-not $path.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
            Stop-ForDecision 'NoInstaller' "[$Chosen] is not one of the source files."
        }
        if ($path -notmatch '(?i)\.(msi|exe)$') { Stop-ForDecision 'UnsupportedInstaller' "[$Chosen] is not an MSI or EXE." }
        return $path
    }
    $files = @(Get-ChildItem -LiteralPath $Source -File)
    if (-not ($files | Where-Object { $_.Extension -match '(?i)^\.(msi|exe)$' })) { $files = @(Get-ChildItem -LiteralPath $Source -File -Recurse) }
    $msi = @($files | Where-Object { $_.Extension -ieq '.msi' })
    $exe = @($files | Where-Object { $_.Extension -ieq '.exe' })
    if ($msi.Count -eq 1 -and $exe.Count -eq 0) { return $msi[0].FullName }
    if ($exe.Count -eq 1 -and $msi.Count -eq 0) { return $exe[0].FullName }
    if ($msi.Count -eq 1 -and $exe.Count -ge 1) {
        $setup = @($exe | Where-Object { $_.Name -ieq 'setup.exe' })
        if ($setup.Count -eq 1 -and (Get-ExeType $setup[0].FullName (Get-FileVersionInfo $setup[0].FullName)) -like 'InstallShield*') { return $setup[0].FullName }
        return $msi[0].FullName
    }
    if ($msi.Count + $exe.Count -eq 0) {
        Stop-ForDecision 'UnsupportedInstaller' 'There is no MSI or EXE in the source files.' @{ files = @($files | Select-Object -First 40 -ExpandProperty Name) }
    }
    Stop-ForDecision 'MultipleInstallers' 'There is more than one installer. Pick the main one, or hand it to the team if it needs several installed in order.' @{
        installers = @($msi + $exe | Select-Object -ExpandProperty Name)
    }
}

function Find-InnerMsi {
    param([hashtable]$Config, [string]$SetupPath, [string]$WorkFolder)
    $out = Join-Path $WorkFolder 'InnerMsi'
    Reset-Folder $Config $out
    $null = Expand-Installer $Config $SetupPath $out
    $found = @(Get-ChildItem -LiteralPath $out -Filter '*.msi' -Recurse -File -ErrorAction SilentlyContinue)
    if ($found.Count -eq 1) { return $found[0].FullName }

    if (-not $Config.AllowInstallerLaunch) {
        Stop-ForDecision 'NoInnerMsi' '7-Zip could not get one MSI out of this InstallShield EXE. The team needs to open it once on a test machine and add the MSI to the intake folder.'
    }
    # InstallShield drops its MSI in this folder as soon as it opens. The installer is closed before it can install.
    $cache = Join-Path $env:LOCALAPPDATA 'Downloaded Installations'
    $started = Get-Date
    $process = Start-Process -FilePath $SetupPath -PassThru -WindowStyle Hidden
    try {
        while (((Get-Date) - $started).TotalMinutes -lt 5) {
            Start-Sleep -Seconds 3
            $msi = Get-ChildItem -LiteralPath $cache -Filter '*.msi' -Recurse -File -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -ge $started -or $_.CreationTime -ge $started } | Select-Object -First 1
            if ($msi) {
                $length = $msi.Length
                Start-Sleep -Seconds 5
                if ((Get-Item -LiteralPath $msi.FullName).Length -eq $length) {
                    Copy-Item -LiteralPath $msi.FullName -Destination $out -Force
                    return (Join-Path $out $msi.Name)
                }
            }
        }
    } finally {
        Start-Process -FilePath 'taskkill.exe' -ArgumentList "/PID $($process.Id) /T /F" -Wait -WindowStyle Hidden
    }
    Stop-ForDecision 'NoInnerMsi' 'The InstallShield EXE never dropped an MSI. The team needs to look at this one.'
}

function Get-CleanProduct {
    param([string]$Name, [string]$Vendor, [string]$Version)
    $cleanVendor = ($Vendor -replace '(?i)[,\s]+(Incorporated|Inc|Corporation|Corp|LLC|Ltd|Limited|GmbH|Co)\.?\s*$', '').Trim(' ', ',')
    $cleanName = $Name -replace '[^\x20-\x7E]', ''
    if ($Version) { $cleanName = $cleanName -replace ('(?i)[\s-]*(version|ver\.?|v)?\s*' + [regex]::Escape($Version) + '\s*$'), '' }
    if ($cleanVendor -and $cleanName -match ('(?i)^' + [regex]::Escape($cleanVendor) + '\s+\S')) { $cleanName = $cleanName.Substring($cleanVendor.Length) }
    @{ Name = ($cleanName -replace '\s+', ' ').Trim(' ', '-'); Vendor = ($cleanVendor -replace '[^\x20-\x7E]', '').Trim() }
}

function Invoke-IdentifyStep {
    param([hashtable]$Config, [hashtable]$Request, [hashtable]$Manifest)
    $folder = Get-RequestFolder $Config $Manifest.RequestId
    $source = Join-Path $folder 'Source'
    $set = Get-Value $Manifest 'Set' @{}
    $path = Select-PrimaryInstaller $source ([string](Get-Value $set 'PrimaryInstaller'))
    $route = [string](Get-Value $set 'Route')
    $Manifest.ProductCode = ''
    $Manifest.Transform = ''
    $Manifest.ResponseFile = ''

    if ([System.IO.Path]::GetExtension($path) -ieq '.msi') { $route = 'Msi' }
    elseif (-not $route) { $route = Get-ExeType $path (Get-FileVersionInfo $path) }
    elseif ($route -eq 'Msi') { Stop-ForDecision 'WrongRoute' 'The route is Msi but the main installer is an EXE.' }

    if ($route -eq 'InstallShieldScript') {
        $iss = @(Get-ChildItem -LiteralPath (Split-Path $path -Parent) -Filter '*.iss' -File)
        if ($iss.Count -eq 1) {
            $Manifest.ResponseFile = $iss[0].Name
        } else {
            $inner = Find-InnerMsi $Config $path $folder
            $path = Join-Path $source ([System.IO.Path]::GetFileName($inner))
            Copy-Item -LiteralPath $inner -Destination $path -Force
            $Manifest.Files = Get-FileList $source
            $route = 'Msi'
        }
    }

    if ($route -eq 'Msi') {
        $mst = @(Get-ChildItem -LiteralPath (Split-Path $path -Parent) -Filter '*.mst' -File)
        $transform = if ($mst.Count -eq 1) { $mst[0].FullName } else { '' }
        $msi = Get-MsiInfo -Path $path -TransformPath $transform
        if (-not (Get-Value $msi 'ProductCode')) { Stop-ForDecision 'BadMsi' 'The MSI has no product code. It may be damaged.' }
        $raw = @{ Name = [string](Get-Value $msi 'ProductName'); Vendor = [string](Get-Value $msi 'Manufacturer'); Version = [string](Get-Value $msi 'ProductVersion') }
        $Manifest.ProductCode = $msi.ProductCode
        $Manifest.Architecture = $msi.Architecture
        if ($transform) { $Manifest.Transform = [System.IO.Path]::GetFileName($transform) }
    } else {
        $info = Get-FileVersionInfo $path
        $version = if ($info.ProductVersion) { $info.ProductVersion } else { $info.FileVersion }
        $raw = @{ Name = $info.ProductName; Vendor = $info.CompanyName; Version = $version }
        $Manifest.Architecture = ''
    }

    $clean = Get-CleanProduct $raw.Name $raw.Vendor $raw.Version
    $Manifest.DetectedName = $clean.Name
    $Manifest.DetectedVendor = $clean.Vendor
    $Manifest.DetectedVersion = ($raw.Version -replace ',\s*', '.').Trim()
    $sourceRoot = (Get-Item -LiteralPath $source).FullName.TrimEnd('\', '/')
    $Manifest.PrimaryInstaller = (Get-Item -LiteralPath $path).FullName.Substring($sourceRoot.Length + 1).Replace('/', '\')
    $Manifest.Route = $route
    New-StepResult -Step 'Identify' -Outcome Continue -NextStep 'Build' -Message "Main installer is [$($Manifest.PrimaryInstaller)], route is [$route]." -Manifest $Manifest
}

#endregion

#region Step 4: build the PSADT package

function Get-DefaultArguments {
    param([string]$Route, [string]$ResponseFile)
    switch ($Route) {
        'Msi'                 { '/qn ALLUSERS=1 REBOOT=ReallySuppress' }
        'InstallShieldMsi'    { '/S /v"/qn ALLUSERS=1 REBOOT=ReallySuppress /L*v {LOG}"' }
        'InstallShieldScript' { '/s /f1"{FILES}\' + $ResponseFile + '" /f2"{LOG}"' }
        'Inno'                { '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /LOG="{LOG}"' }
        'Nsis'                { '/S' }
        'Burn'                { '/quiet /norestart /log "{LOG}"' }
        default               { '' }
    }
}

function Get-DefaultUninstallArguments {
    param([string]$Route)
    switch ($Route) {
        'Inno'  { '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' }
        'Nsis'  { '/S' }
        'Burn'  { '/uninstall /quiet /norestart' }
        default { '' }
    }
}

$script:InstallTemplate = @'
[String]$logFile    = "@@LOGDIR@@\@@TOKEN@@_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$setupLog   = "@@LOGDIR@@\@@TOKEN@@_Setup_Install_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$installer  = Join-Path $adtSession.DirFiles @@INSTALLER@@
[String]$brandKey   = @@BRANDKEY@@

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
Write-InstallLog "Starting @@TITLE@@ install."
Write-InstallLog "Running as: $env:USERNAME"
Write-InstallLog "Source files: $($adtSession.DirFiles)"
Write-InstallLog "==========================================="

Try {
    If (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
        Throw "Installer not found: [$installer]"
    }

    [String[]]$desktopBefore = @(Get-ChildItem -LiteralPath $envCommonDesktop -Filter '*.lnk' -File | Select-Object -ExpandProperty Name)
@@RUN@@
    Write-InstallLog "Installer exit code: [$($result.ExitCode)]"

    If ($result.ExitCode -ne 0 -and $result.ExitCode -ne 3010) {
        Throw "Installer exited with code: [$($result.ExitCode)]. See setup log: [$setupLog]"
    }

    If ($result.ExitCode -eq 3010) {
        Write-InstallLog "Installer returned 3010 (reboot required, suppressed)." -Level 'WARN'
    }

@@CONFIRM@@

    ForEach ($shortcut in @(Get-ChildItem -LiteralPath $envCommonDesktop -Filter '*.lnk' -File)) {
        If ($desktopBefore -notcontains $shortcut.Name -or $shortcut.BaseName -like @@NAMELIKE@@) {
            Write-InstallLog "Removing desktop shortcut: [$($shortcut.FullName)]"
            Remove-ADTFile -LiteralPath $shortcut.FullName
        }
    }

    $now = Get-Date
    Write-InstallLog "Writing branding key: [$brandKey]"
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductName'      -Value @@BRANDNAME@@ -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'ProductVersion'   -Value @@VERSION@@ -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationDate' -Value $now.ToShortDateString() -Type String
    Set-ADTRegistryKey -Key $brandKey -Name 'InstallationTime' -Value $now.ToShortTimeString() -Type String

    Write-InstallLog "@@TITLE@@ install completed successfully."
    Write-InstallLog "==========================================="

} Catch {
    Write-InstallLog "Install failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-InstallLog "==========================================="
    Throw
}
'@

$script:RunMsi = @'

    [String]$arguments = "/i `"$installer`"@@TRANSFORM@@ " + @@ARGS@@ + " /L*v `"$setupLog`""
    Write-InstallLog "Launching: [msiexec.exe] $arguments"
    $result = Start-ADTProcess -FilePath 'msiexec.exe' -ArgumentList $arguments -WorkingDirectory $adtSession.DirFiles -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
'@

$script:RunExe = @'
    [String[]]$appsBefore = @(Get-ADTApplication | Select-Object -ExpandProperty DisplayName)

    [String]$arguments = @@ARGS@@.Replace('{LOG}', $setupLog).Replace('{FILES}', $adtSession.DirFiles)
    Write-InstallLog "Launching: [$installer] $arguments"
    $result = Start-ADTProcess -FilePath $installer -ArgumentList $arguments -WorkingDirectory (Split-Path $installer -Parent) -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
'@

$script:ConfirmMsi = @'
    [String]$productCode = @@PRODUCTCODE@@
    [String]$key64 = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$productCode"
    [String]$key32 = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$productCode"
    If (-not (Test-Path -LiteralPath $key64) -and -not (Test-Path -LiteralPath $key32)) {
        Throw "Installer returned [$($result.ExitCode)] but the product is not registered. See setup log: [$setupLog]"
    }
'@

$script:ConfirmExe = @'
    $installed = Get-ADTApplication -Name @@ARPNAME@@ -NameMatch 'Contains'
    If (-not $installed) {
        $added = @(Get-ADTApplication | Select-Object -ExpandProperty DisplayName | Where-Object { $appsBefore -notcontains $_ })
        Throw "Installer returned [$($result.ExitCode)] but [$(@@ARPNAME@@)] is not in Add/Remove Programs. New entries: [$($added -join ', ')]"
    }
    ForEach ($app in $installed) {
        Write-InstallLog "Installed: [$($app.DisplayName)] version [$($app.DisplayVersion)]"
    }
'@

$script:UninstallTemplate = @'
[String]$logFile    = "@@LOGDIR@@\@@TOKEN@@_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$setupLog   = "@@LOGDIR@@\@@TOKEN@@_Setup_Uninstall_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
[String]$brandKey   = @@BRANDKEY@@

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
Write-UninstallLog "Starting @@TITLE@@ uninstall."
Write-UninstallLog "Running as: $env:USERNAME"
Write-UninstallLog "==========================================="

Try {
@@REMOVE@@

    Write-UninstallLog "Removing branding key: [$brandKey]"
    Remove-ADTRegistryKey -Key $brandKey

    Write-UninstallLog "@@TITLE@@ uninstall completed successfully."
    Write-UninstallLog "==========================================="

} Catch {
    Write-UninstallLog "Uninstall failed: $($_.Exception.Message)" -Level 'ERROR'
    Write-UninstallLog "==========================================="
    Throw
}
'@

$script:RemoveMsi = @'
    [String]$productCode = @@PRODUCTCODE@@
    [String]$arguments = "/x $productCode /qn REBOOT=ReallySuppress /L*v `"$setupLog`""
    Write-UninstallLog "Launching: [msiexec.exe] $arguments"
    $result = Start-ADTProcess -FilePath 'msiexec.exe' -ArgumentList $arguments -WindowStyle Hidden -PassThru -IgnoreExitCodes '*'
    Write-UninstallLog "Uninstall exit code: [$($result.ExitCode)]"

    If ($result.ExitCode -notin 0, 1605, 3010) {
        Throw "Uninstall exited with code: [$($result.ExitCode)]. See setup log: [$setupLog]"
    }

    If ($result.ExitCode -eq 1605) {
        Write-UninstallLog "Product was not installed. Nothing to remove." -Level 'WARN'
    }

    If ($result.ExitCode -eq 3010) {
        Write-UninstallLog "Uninstall returned 3010 (reboot required, suppressed)." -Level 'WARN'
    }
'@

$script:RemoveExe = @'
    $apps = Get-ADTApplication -Name @@ARPNAME@@ -NameMatch 'Contains' | Sort-Object -Property WindowsInstaller

    If (-not $apps) {
        Write-UninstallLog "The app is not in Add/Remove Programs. Nothing to remove." -Level 'WARN'
    }

    ForEach ($app in $apps) {
        Write-UninstallLog "Removing [$($app.DisplayName)] version [$($app.DisplayVersion)]."

        If ($app.WindowsInstaller) {
            $file = 'msiexec.exe'
            $productCode = $app.ProductCode.ToString().Trim('{}')
            $arguments = "/x {$productCode} /qn REBOOT=ReallySuppress /L*v `"$setupLog`""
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
                $arguments = ("$arguments " + @@UNINSTALLARGS@@).Trim()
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
'@

function Expand-Template {
    param([string]$Text, [hashtable]$Tokens)
    # One pass, so a value can never be read as another token.
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator] {
        param($match)
        $key = $match.Groups[1].Value
        if (-not $Tokens.ContainsKey($key)) { throw "Template token [$key] has no value." }
        return [string]$Tokens[$key]
    }.GetNewClosure()
    return [regex]::Replace($Text, '@@([A-Z]+)@@', $evaluator)
}

function New-PackageScript {
    param([hashtable]$Config, [hashtable]$Manifest, [string]$TemplateText)
    $isMsi = $Manifest.Route -eq 'Msi'
    $title = "$($Manifest.Vendor) $($Manifest.ProductName) $($Manifest.Version)"
    $token = ($title -replace '[^A-Za-z0-9.]+', '_').Trim('_')
    $brandName = "$($token)_$($Config.PackageRevision)"
    $tokens = @{
        LOGDIR        = $Config.LogFolder
        TOKEN         = $token
        TITLE         = $title
        INSTALLER     = ConvertTo-PsLiteral $Manifest.PrimaryInstaller
        BRANDKEY      = ConvertTo-PsLiteral "$($Config.BrandingRoot)\$brandName"
        BRANDNAME     = ConvertTo-PsLiteral $brandName
        VERSION       = ConvertTo-PsLiteral $Manifest.Version
        ARGS          = ConvertTo-PsLiteral $Manifest.SilentArguments
        UNINSTALLARGS = ConvertTo-PsLiteral $Manifest.UninstallArguments
        ARPNAME       = ConvertTo-PsLiteral $Manifest.ArpName
        NAMELIKE      = ConvertTo-PsLiteral "*$($Manifest.ProductName)*"
        PRODUCTCODE   = ConvertTo-PsLiteral $Manifest.ProductCode
        TRANSFORM     = ''
    }
    if ($isMsi -and $Manifest.Transform) {
        $slash = $Manifest.PrimaryInstaller.LastIndexOf('\')
        $relative = $Manifest.PrimaryInstaller.Substring(0, $slash + 1) + $Manifest.Transform
        $tokens.TRANSFORM = ' TRANSFORMS=`"$(Join-Path $adtSession.DirFiles ' + (ConvertTo-PsLiteral $relative) + ')`"'
    }
    $tokens.RUN = Expand-Template $(if ($isMsi) { $script:RunMsi } else { $script:RunExe }) $tokens
    $tokens.CONFIRM = Expand-Template $(if ($isMsi) { $script:ConfirmMsi } else { $script:ConfirmExe }) $tokens
    $tokens.REMOVE = Expand-Template $(if ($isMsi) { $script:RemoveMsi } else { $script:RemoveExe }) $tokens
    $sections = @{
        Installation   = Expand-Template $script:InstallTemplate $tokens
        Uninstallation = Expand-Template $script:UninstallTemplate $tokens
    }

    $text = $TemplateText -replace "`r`n", "`n"
    foreach ($name in $sections.Keys) {
        $marker = "    ## <Perform $name tasks here>`n"
        $position = $text.IndexOf($marker, [System.StringComparison]::Ordinal)
        if ($position -lt 0) { throw "The PSADT template has no '<Perform $name tasks here>' line." }
        $body = (($sections[$name] -replace "`r`n", "`n") -split "`n" | ForEach-Object { if ($_) { "    $_" } else { '' } }) -join "`n"
        $text = $text.Insert($position + $marker.Length, "`n$body`n")
    }
    $fields = @{
        AppVendor = $Manifest.Vendor; AppName = $Manifest.ProductName; AppVersion = $Manifest.Version; AppArch = $Manifest.Architecture
        AppScriptDate = (Get-Date -Format 'MM/dd/yyyy'); AppScriptAuthor = $Config.ScriptAuthor
    }
    foreach ($field in $fields.Keys) {
        $literal = ConvertTo-PsLiteral ([string]$fields[$field])
        $pattern = New-Object regex "(?m)^(    $field = )'[^'\n]*'"
        if (-not $pattern.IsMatch($text)) { throw "The PSADT template has no $field line." }
        $text = $pattern.Replace($text, [System.Text.RegularExpressions.MatchEvaluator] { param($m) $m.Groups[1].Value + $literal }.GetNewClosure(), 1)
    }
    $processes = @(([string](Get-Value $Manifest 'ProcessesToClose')) -split ',' | ForEach-Object { $_.Trim() -replace '(?i)\.exe$', '' } | Where-Object { $_ })
    if ($processes.Count -gt 0) {
        $list = ($processes | ForEach-Object { ConvertTo-PsLiteral $_ }) -join ', '
        $text = ([regex]'(?m)^(    AppProcessesToClose = )@\(\)').Replace($text, [System.Text.RegularExpressions.MatchEvaluator] { param($m) $m.Groups[1].Value + "@($list)" }.GetNewClosure(), 1)
    }
    $Manifest.LogToken = $token
    $Manifest.BrandKey = "$($Config.BrandingRoot)\$brandName"
    return ($text -replace "`n", "`r`n")
}

function Get-DetectionScript {
    param([hashtable]$Manifest)
    if ($Manifest.ProductCode) {
        $code = ConvertTo-PsLiteral $Manifest.ProductCode
        return @"
`$code = $code
`$found = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' |
    Where-Object { Test-Path -LiteralPath "`$_\`$code" }
if (`$found) { Write-Output 'Installed' }
"@
    }
    $brand = ConvertTo-PsLiteral $Manifest.BrandKey
    $version = ConvertTo-PsLiteral $Manifest.Version
    $like = ConvertTo-PsLiteral "*$($Manifest.ArpName)*"
    return @"
`$brand = Get-ItemProperty -LiteralPath $brand -ErrorAction SilentlyContinue
`$app = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue |
    Get-ItemProperty -ErrorAction SilentlyContinue |
    Where-Object { `$_.PSObject.Properties['DisplayName'] -and `$_.DisplayName -like $like } |
    Select-Object -First 1
if (`$brand -and `$brand.ProductVersion -eq $version -and `$app) { Write-Output 'Installed' }
"@
}

function Write-HandoffFiles {
    param([hashtable]$Config, [hashtable]$Manifest, [string]$PackageFolder)
    $commands = @"
$($Manifest.ApplicationName)

Request:            $($Manifest.RequestId)
Application name:   $($Manifest.ApplicationName)
Content location:   $(Join-Path $Config.SourceShare "$($Manifest.PackageFolder)\Content")
Install command:    $($Manifest.InstallCommand)
Uninstall command:  $($Manifest.UninstallCommand)
Install behavior:   Install for system
Logon requirement:  Whether or not a user is logged on
User experience:    Hidden
Max run time:       $($Config.MaxRuntimeMinutes) minutes
Product code:       $($Manifest.ProductCode)
Logs:               $($Config.LogFolder)\$($Manifest.LogToken)*

Detection script (PowerShell)
----- begin detection script -----
$($Manifest.DetectionScript)
----- end detection script -----
"@
    $notes = @"
$($Manifest.ApplicationName)
$('=' * $Manifest.ApplicationName.Length)

Source:          $(Get-Value $Manifest 'SourceNote')
Main installer:  $($Manifest.PrimaryInstaller)
Route:           $($Manifest.Route)
Silent command:  $($Manifest.SilentArguments)
Built:           $(Get-Date -Format 'yyyy-MM-dd HH:mm') by the packaging automation, request $($Manifest.RequestId)

Changes made after the first build
$(if (@(Get-Value $Manifest 'History' @()).Count) { (@($Manifest.History) | ForEach-Object { "- $_" }) -join "`r`n" } else { 'None' })
"@
    Set-Content -LiteralPath (Join-Path $PackageFolder 'SCCM_Commands.txt') -Value $commands -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $PackageFolder 'PACKAGING_NOTES.txt') -Value $notes -Encoding UTF8
}

function Invoke-BuildStep {
    param([hashtable]$Config, [hashtable]$Request, [hashtable]$Manifest)
    $set = Get-Value $Manifest 'Set' @{}
    $Manifest.ProductName = [string](Get-Value $set 'ProductName' (Get-Value $Manifest 'DetectedName'))
    $Manifest.Vendor = [string](Get-Value $set 'Vendor' (Get-Value $Manifest 'DetectedVendor'))
    $Manifest.Version = [string](Get-Value $set 'Version' (Get-Value $Manifest 'DetectedVersion'))
    $missing = @('ProductName', 'Vendor', 'Version' | Where-Object { -not $Manifest[$_] })
    if ($missing.Count) { Stop-ForDecision 'MissingDetails' "The installer does not say its $($missing -join ', ')." @{ missing = $missing } }
    foreach ($name in 'ProductName', 'Vendor', 'Version') { Assert-SafeText $name $Manifest[$name] }

    $Manifest.SilentArguments = [string](Get-Value $set 'SilentArguments' (Get-DefaultArguments $Manifest.Route $Manifest.ResponseFile))
    if (-not $Manifest.SilentArguments) {
        Stop-ForDecision 'NoSilentSwitch' "[$($Manifest.PrimaryInstaller)] is not a type we know, so the silent switch has to be found." @{ installer = $Manifest.PrimaryInstaller }
    }
    $Manifest.UninstallArguments = [string](Get-Value $set 'UninstallArguments' (Get-DefaultUninstallArguments $Manifest.Route))
    $Manifest.ProcessesToClose = [string](Get-Value $set 'ProcessesToClose')
    $Manifest.ArpName = [string](Get-Value $set 'ArpName' $Manifest.ProductName)
    Assert-SafeText 'ArpName' $Manifest.ArpName
    if ($Manifest.ArpName.Length -lt 4) { Stop-ForDecision 'ArpNameTooShort' "[$($Manifest.ArpName)] is too short to find safely in Add/Remove Programs. Give the full name shown there." }

    $newName = "$($Manifest.Vendor) $($Manifest.ProductName) $($Manifest.Version)"
    if ((Get-Value $Manifest 'Imported' $false) -and $Manifest.ApplicationName -ne $newName) {
        Stop-ForDecision 'AlreadyImported' "This app is already in SCCM as [$($Manifest.ApplicationName)]. The team has to rename or remove it there first."
    }
    $Manifest.ApplicationName = $newName
    $Manifest.PackageFolder = ($newName -replace '[/]', '-').TrimEnd('.', ' ')
    $Manifest.InstallCommand = 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
    $Manifest.UninstallCommand = 'Invoke-AppDeployToolkit.exe -DeploymentType Uninstall -DeployMode Silent'

    $folder = Get-RequestFolder $Config $Manifest.RequestId
    $package = Join-Path $folder 'Package'
    $content = Join-Path $package 'Content'
    Reset-Folder $Config $package
    $null = New-Item -Path $content -ItemType Directory -Force
    Get-ChildItem -LiteralPath $Config.ToolkitRoot -Force | Where-Object { $_.Name -notin 'Files', 'Invoke-AppDeployToolkit.ps1' } | Copy-Item -Destination $content -Recurse -Force
    $files = Join-Path $content 'Files'
    $null = New-Item -Path $files -ItemType Directory -Force
    Get-ChildItem -LiteralPath (Join-Path $folder 'Source') -Force | Copy-Item -Destination $files -Recurse -Force

    $template = [System.IO.File]::ReadAllText($Config.TemplatePath)
    $scriptText = New-PackageScript $Config $Manifest $template
    [System.IO.File]::WriteAllText((Join-Path $content 'Invoke-AppDeployToolkit.ps1'), $scriptText, (New-Object System.Text.UTF8Encoding $true))
    $Manifest.DetectionScript = Get-DetectionScript $Manifest
    Write-HandoffFiles $Config $Manifest $package
    New-StepResult -Step 'Build' -Outcome Continue -NextStep 'Verify' -Message "Built [$($Manifest.ApplicationName)] with the PSADT template." -Manifest $Manifest
}

#endregion

#region Step 5: verify the package

function Test-Package {
    param([hashtable]$Config, [hashtable]$Manifest)
    $package = Join-Path (Get-RequestFolder $Config $Manifest.RequestId) 'Package'
    $content = Join-Path $package 'Content'
    $scriptPath = Join-Path $content 'Invoke-AppDeployToolkit.ps1'
    $problems = New-Object System.Collections.ArrayList

    foreach ($item in 'Invoke-AppDeployToolkit.exe', 'Invoke-AppDeployToolkit.ps1', 'PSAppDeployToolkit', 'Files') {
        if (-not (Test-Path -LiteralPath (Join-Path $content $item))) { $null = $problems.Add("[$item] is missing from the package.") }
    }
    foreach ($item in 'SCCM_Commands.txt', 'PACKAGING_NOTES.txt') {
        if (-not (Test-Path -LiteralPath (Join-Path $package $item))) { $null = $problems.Add("[$item] is missing.") }
    }
    if (Test-Path -LiteralPath $scriptPath) {
        $tokens = $null; $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$errors)
        foreach ($item in @($errors)) { $null = $problems.Add("Script error on line $($item.Extent.StartLineNumber): $($item.Message)") }
        $text = [System.IO.File]::ReadAllText($scriptPath)
        if ($text -match '@@[A-Z]+@@') { $null = $problems.Add('The script still has an unfilled template value.') }
        if ($text -notmatch 'Function Write-InstallLog' -or $text -notmatch 'Function Write-UninstallLog') { $null = $problems.Add('The install or uninstall section is missing.') }
        if ($Manifest.Route -in 'Msi', 'InstallShieldMsi' -and $Manifest.SilentArguments -notmatch 'REBOOT=ReallySuppress') { $null = $problems.Add('The install command does not suppress reboots.') }
        $logs = @([regex]::Matches($text, '\[String\]\$(?:logFile|setupLog)\s*=\s*"([^"]+)') | ForEach-Object { $_.Groups[1].Value })
        if ($logs.Count -ne 4 -or @($logs | Where-Object { -not $_.StartsWith("$($Config.LogFolder)\", [System.StringComparison]::OrdinalIgnoreCase) }).Count) {
            $null = $problems.Add("Every log has to go to $($Config.LogFolder).")
        }
    }
    $detectErrors = $null; $detectTokens = $null
    $null = [System.Management.Automation.Language.Parser]::ParseInput($Manifest.DetectionScript, [ref]$detectTokens, [ref]$detectErrors)
    if (@($detectErrors).Count) { $null = $problems.Add('The detection script has an error.') }
    if ($Manifest.DetectionScript -match '(?im)^\s*exit\b') { $null = $problems.Add('The detection script has an exit line, which breaks SCCM detection.') }

    $toolkitConfig = Join-Path (Join-Path $content 'Config') 'config.psd1'
    if (Test-Path -LiteralPath $toolkitConfig) {
        if ([System.IO.File]::ReadAllText($toolkitConfig) -notmatch ('(?im)^\s*LogPath\s*=\s*[''"]' + [regex]::Escape($Config.LogFolder) + '\\?[''"]')) {
            $null = $problems.Add("The toolkit's own log path in Config\config.psd1 is not $($Config.LogFolder).")
        }
    } else { $null = $problems.Add('Config\config.psd1 is missing from the toolkit.') }

    $files = Join-Path $content 'Files'
    foreach ($entry in @($Manifest.Files)) {
        $path = Join-FilesPath $files $entry.Path
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { $null = $problems.Add("Vendor file [$($entry.Path)] did not get copied.") }
        elseif ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $entry.Hash) { $null = $problems.Add("Vendor file [$($entry.Path)] changed.") }
    }
    return , @($problems)
}

function Invoke-VerifyStep {
    param([hashtable]$Config, [hashtable]$Request, [hashtable]$Manifest)
    $problems = Test-Package $Config $Manifest
    if ($problems.Count) { Stop-ForDecision 'PackageCheckFailed' "The package check found $($problems.Count) problem(s): $($problems -join ' ')" @{ problems = $problems } }
    New-StepResult -Step 'Verify' -Outcome Review -NextStep 'Import' -Message 'The package passed every file and script check. It is ready for review.' -Manifest $Manifest
}

#endregion

#region Step 6: import into SCCM

function Connect-Site {
    param([hashtable]$Config)
    if (-not (Get-Module ConfigurationManager)) { Import-Module $Config.ConsoleModulePath -ErrorAction Stop -Verbose:$false }
    if (-not (Get-PSDrive -Name $Config.SiteCode -PSProvider CMSite -ErrorAction SilentlyContinue)) {
        $null = New-PSDrive -Name $Config.SiteCode -PSProvider CMSite -Root $Config.SiteServer -Scope Global -ErrorAction Stop
    }
    Push-Location "$($Config.SiteCode):"
}

function Copy-PackageToShare {
    param([hashtable]$Config, [hashtable]$Manifest)
    $from = Join-Path (Get-RequestFolder $Config $Manifest.RequestId) 'Package'
    $target = Join-Path $Config.SourceShare $Manifest.PackageFolder
    $marker = Join-Path $target 'SCCM_Commands.txt'
    if (Test-Path -LiteralPath $target) {
        $ours = (Test-Path -LiteralPath $marker) -and (Get-Content -LiteralPath $marker -Raw) -match ('(?m)^Request:\s+' + [regex]::Escape($Manifest.RequestId) + '\s*$')
        if (-not $ours) { Stop-ForDecision 'FolderExists' "[$($Manifest.PackageFolder)] is already on the source share and this request did not make it." }
        Remove-Item -LiteralPath $target -Recurse -Force
    }
    $null = New-Item -Path $target -ItemType Directory -Force
    # The marker goes first, so a copy that gets cut off can still be recognized as ours and run again.
    Copy-Item -LiteralPath (Join-Path $from 'SCCM_Commands.txt') -Destination $target -Force
    Get-ChildItem -LiteralPath $from -Force | Copy-Item -Destination $target -Recurse -Force
    $expected = Get-FileList $from
    $actual = @{}
    foreach ($file in (Get-FileList $target)) { $actual[$file.Path] = $file.Hash }
    $bad = @($expected | Where-Object { $actual[$_.Path] -ne $_.Hash } | ForEach-Object { $_.Path })
    if ($bad.Count) { throw "The copy to the source share does not match for $($bad.Count) file(s)." }
    $Manifest.SharePath = $target
}

function Invoke-ImportStep {
    param([hashtable]$Config, [hashtable]$Request, [hashtable]$Manifest)
    # No approval on file means it goes back through the checks and the review. It never imports.
    if (@(Get-Value $Request 'approvals' @()) -notcontains 'Reviewed') { return (Invoke-VerifyStep $Config $Request $Manifest) }
    $name = $Manifest.ApplicationName
    $tag = "Request $($Manifest.RequestId)"
    $deploymentType = "$name (PSADT)"

    Connect-Site $Config
    try {
        $collection = Get-CMDeviceCollection -Name $Config.StagedCollection
        if (-not $collection) { Stop-ForDecision 'CollectionMissing' "The staged test collection [$($Config.StagedCollection)] was not found." }
        if ($collection.MemberCount -gt $Config.MaxStagedDevices) {
            Stop-ForDecision 'CollectionTooBig' "The staged test collection has $($collection.MemberCount) devices and the limit is $($Config.MaxStagedDevices). Nothing was deployed."
        }
        $app = Get-CMApplication -Name $name -Fast
        if ($app -and "$($app.LocalizedDescription)" -notlike "*$tag*") {
            Stop-ForDecision 'AppExists' "[$name] is already in SCCM and this request did not make it."
        }
    } finally { Pop-Location }

    # File copy runs from a normal drive. UNC paths do not resolve from the SCCM drive.
    Copy-PackageToShare $Config $Manifest

    Connect-Site $Config
    try {
        if (-not $app) {
            $null = New-CMApplication -Name $name -Publisher $Manifest.Vendor -SoftwareVersion $Manifest.Version -LocalizedName $name -Description $tag -LocalizedDescription $tag
        }
        $settings = @{
            ApplicationName          = $name
            DeploymentTypeName       = $deploymentType
            ContentLocation          = Join-Path $Manifest.SharePath 'Content'
            InstallCommand           = $Manifest.InstallCommand
            UninstallCommand         = $Manifest.UninstallCommand
            ScriptLanguage           = 'PowerShell'
            ScriptText               = $Manifest.DetectionScript
            InstallationBehaviorType = 'InstallForSystem'
            LogonRequirementType     = 'WhetherOrNotUserLoggedOn'
            UserInteractionMode      = 'Hidden'
            MaximumRuntimeMins       = $Config.MaxRuntimeMinutes
            EstimatedRuntimeMins     = 10
        }
        if (Get-CMDeploymentType -ApplicationName $name -DeploymentTypeName $deploymentType) {
            $null = Set-CMScriptDeploymentType @settings
            $null = Update-CMDistributionPoint -ApplicationName $name -DeploymentTypeName $deploymentType
        } else {
            $null = Add-CMScriptDeploymentType @settings
            $null = Start-CMContentDistribution -ApplicationName $name -DistributionPointGroupName $Config.DistributionGroup
        }
        if (-not (Get-CMApplicationDeployment -Name $name -CollectionName $Config.StagedCollection)) {
            $null = New-CMApplicationDeployment -Name $name -CollectionName $Config.StagedCollection -DeployAction Install -DeployPurpose $Config.DeployPurpose -UserNotification DisplaySoftwareCenterOnly
        }
    } finally { Pop-Location }

    $Manifest.Imported = $true
    New-StepResult -Step 'Import' -Outcome Testing -NextStep 'CheckTesting' -Message "[$name] is in SCCM and deployed to the staged test collection." -Manifest $Manifest
}

#endregion

#region Step 7: check testing

function Get-LogClue {
    param([string[]]$Lines)
    $index = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) { if ($Lines[$i] -match 'Return value 3') { $index = $i; break } }
    if ($index -ge 0) { return ($Lines[[Math]::Max(0, $index - 15)..$index] -join "`n") }
    return (@($Lines | Where-Object { $_ -match '\[ERROR\]|\berror\b' } | Select-Object -Last 15) -join "`n")
}

function Get-DeviceLogClue {
    param([hashtable]$Config, [hashtable]$Manifest, [string]$Device)
    if (-not $Config.CollectClientLogs -or $Device -notmatch '^[A-Za-z0-9-]{1,63}$') { return '' }
    $folder = "\\$Device\" + ($Config.LogFolder -replace ':', '$')
    $file = Get-ChildItem -Path $folder -Filter "$($Manifest.LogToken)*.log" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 2
    $clues = @(foreach ($log in $file) { "[$($log.Name)]`n" + (Get-LogClue @(Get-Content -LiteralPath $log.FullName -ErrorAction SilentlyContinue)) })
    $text = $clues -join "`n"
    return $text.Substring(0, [Math]::Min($text.Length, 3000))
}

function Invoke-CheckTestingStep {
    param([hashtable]$Config, [hashtable]$Request, [hashtable]$Manifest)
    if (-not (Get-Value $Manifest 'Imported' $false)) { Stop-ForDecision 'NotImported' 'This package is not in SCCM yet.' }
    $name = $Manifest.ApplicationName
    Connect-Site $Config
    try {
        $deployment = Get-CMDeployment -SoftwareName $name -CollectionName $Config.StagedCollection
        $content = Get-CMDistributionStatus | Where-Object { $_.SoftwareName -eq $name } | Select-Object -First 1
    } finally { Pop-Location }
    if (-not $deployment) { Stop-ForDecision 'DeploymentMissing' "[$name] is not deployed to the staged test collection anymore." }

    $counts = @{
        targeted = [int]$deployment.NumberTargeted; success = [int]$deployment.NumberSuccess
        failed = [int]$deployment.NumberErrors; inProgress = [int]$deployment.NumberInProgress
        contentReady = if ($content) { [int]$content.NumberSuccess } else { 0 }
        contentFailed = if ($content) { [int]$content.NumberErrors } else { 0 }
    }
    if ($counts.contentFailed -gt 0) { Stop-ForDecision 'ContentFailed' 'SCCM could not get the package onto a distribution point.' $counts }
    if ($counts.failed -gt 0) {
        $devices = @()
        try {
            $query = "SELECT MachineName, ErrorCode FROM SMS_AppDeploymentErrorAssetDetails WHERE AppName = '$($name.Replace("'", "''"))'"
            $devices = @(Get-CimInstance -ComputerName $Config.SiteServer -Namespace "root\sms\site_$($Config.SiteCode)" -Query $query -ErrorAction Stop |
                    Select-Object -First 5 | ForEach-Object {
                        $code = [int64]$_.ErrorCode
                        @{ device = $_.MachineName; errorCode = ('0x{0:X8}' -f ($code -band 0xFFFFFFFFL)); log = Get-DeviceLogClue $Config $Manifest $_.MachineName }
                    })
        } catch { $counts.lookupError = $_.Exception.Message }
        $counts.devices = $devices
        Stop-ForDecision 'TestFailed' "$($counts.failed) of $($counts.targeted) test devices failed to install." $counts
    }
    New-StepResult -Step 'CheckTesting' -Outcome Testing -NextStep 'CheckTesting' -Message "$($counts.success) of $($counts.targeted) test devices installed it. None failed." -Details $counts -Manifest $Manifest
}

#endregion

#region Entry point

function Set-RequestedChanges {
    param([hashtable]$Manifest, [hashtable]$Changes, [string]$Step)
    $set = Get-Value $Manifest 'Set' @{}
    $history = @(Get-Value $Manifest 'History' @())
    $start = [array]::IndexOf($script:Steps, $Step)
    foreach ($name in @($Changes.Keys)) {
        if (-not $script:ChangeRules.ContainsKey($name)) { Stop-ForDecision 'ChangeNotAllowed' "[$name] can't be changed. Allowed: $(($script:ChangeRules.Keys | Sort-Object) -join ', ')." }
        $value = [string]$Changes[$name]
        if ($value.Length -gt 400 -or $value -match '[\x00-\x1F]') { Stop-ForDecision 'UnsafeText' "The new $name is too long or has a line break in it." }
        if ($name -eq 'Route' -and $script:Routes -notcontains $value) { Stop-ForDecision 'ChangeNotAllowed' "[$value] is not a route. Use one of: $($script:Routes -join ', ')." }
        $old = [string](Get-Value $set $name (Get-Value $Manifest $name))
        $set[$name] = $value
        $history += "$(Get-Date -Format 'yyyy-MM-dd HH:mm') $name changed from [$old] to [$value]"
        $start = [Math]::Min($start, [array]::IndexOf($script:Steps, $script:ChangeRules[$name]))
        # A different installer or route makes the old silent switch wrong.
        if ($name -in 'PrimaryInstaller', 'Route' -and -not $Changes.ContainsKey('SilentArguments')) { $set.Remove('SilentArguments') }
    }
    $Manifest.Set = $set
    $Manifest.History = $history
    return $script:Steps[$start]
}

function Invoke-PackagingStep {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('CheckCatalog', 'Intake', 'Identify', 'Build', 'Verify', 'Import', 'CheckTesting')][string]$Step,
        [Parameter(Mandatory)][hashtable]$Request,
        [Parameter(Mandatory)][hashtable]$Config
    )
    $ErrorActionPreference = 'Stop'
    $manifest = $null
    $changesApplied = $false
    try {
        $manifest = Read-Manifest $Config ([string]$Request.requestId)
        $changes = Get-Value $Request 'changes' @{}
        if ($changes.Count) {
            $Step = Set-RequestedChanges $manifest $changes $Step
            $changesApplied = $true
        }
        $result = & "Invoke-$($Step)Step" -Config $Config -Request $Request -Manifest $manifest
        Save-Manifest $Config $manifest
        return $result
    } catch {
        $exception = $_.Exception
        $code = if ($exception.Data.Contains('Code')) { [string]$exception.Data['Code'] } else { 'StepCrashed' }
        $details = if ($exception.Data.Contains('Details')) { $exception.Data['Details'] } else { @{ line = [string]$_.InvocationInfo.ScriptLineNumber } }
        if ($changesApplied) { try { Save-Manifest $Config $manifest } catch { $details['saveError'] = $_.Exception.Message } }
        $message = $exception.Message
        if ($message.Length -gt 3500) { $message = $message.Substring(0, 3500) }
        $outcome = if ($script:AgentCodes -contains $code) { 'NeedsDecision' } else { 'NeedsTeam' }
        return (New-StepResult -Step $Step -Outcome $outcome -NextStep $Step -Code $code -Message $message -Details $details -Manifest $manifest)
    }
}

function Import-PackagingConfig {
    param([string]$Path = 'C:\PackagingAutomation\config.psd1')
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Config file not found: [$Path]" }
    $config = Import-PowerShellDataFile -LiteralPath $Path
    $required = 'WorkRoot', 'ToolkitRoot', 'TemplatePath', 'SevenZipPath', 'WingetPath', 'PatchMyPcList', 'PatchMyPcMaxAgeDays', 'IntakeShare', 'SourceShare',
    'SiteCode', 'SiteServer', 'ConsoleModulePath', 'StagedCollection', 'MaxStagedDevices', 'DistributionGroup', 'DeployPurpose', 'MaxRuntimeMinutes',
    'LogFolder', 'BrandingRoot', 'PackageRevision', 'ScriptAuthor', 'AllowInstallerLaunch', 'CollectClientLogs'
    $missing = @($required | Where-Object { -not $config.ContainsKey($_) })
    if ($missing.Count) { throw "Config file is missing: $($missing -join ', ')" }
    return $config
}

#endregion

Export-ModuleMember -Function Invoke-PackagingStep, Import-PackagingConfig, ConvertTo-Hashtable, Connect-Site
