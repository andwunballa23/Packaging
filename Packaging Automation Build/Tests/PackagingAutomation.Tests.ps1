# Runs the packaging steps against made-up installers and a stand-in for SCCM. Needs Pester 5.
BeforeAll {
    # Stand-ins for the SCCM cmdlets, so nothing real is touched.
    function global:Get-CMDeviceCollection { param($Name) [pscustomobject]@{ Name = $Name; MemberCount = $global:Members } }
    function global:Get-CMApplication { param($Name, [switch]$Fast) $global:Site.Apps[$Name] }
    function global:New-CMApplication { param($Name, $Publisher, $SoftwareVersion, $LocalizedName, $Description, $LocalizedDescription) $global:Site.Apps[$Name] = [pscustomobject]@{ Name = $Name; LocalizedDescription = $LocalizedDescription }; $global:Site.Calls += 'NewApp' }
    function global:Get-CMDeploymentType { param($ApplicationName, $DeploymentTypeName) $global:Site.Types[$DeploymentTypeName] }
    function global:Add-CMScriptDeploymentType { param($ApplicationName, $DeploymentTypeName, $ContentLocation, $InstallCommand, $UninstallCommand, $ScriptLanguage, $ScriptText, $InstallationBehaviorType, $LogonRequirementType, $UserInteractionMode, $MaximumRuntimeMins, $EstimatedRuntimeMins) $global:Site.Types[$DeploymentTypeName] = $PSBoundParameters; $global:Site.Calls += 'AddType' }
    function global:Set-CMScriptDeploymentType { param($ApplicationName, $DeploymentTypeName, $ContentLocation, $InstallCommand, $UninstallCommand, $ScriptLanguage, $ScriptText, $InstallationBehaviorType, $LogonRequirementType, $UserInteractionMode, $MaximumRuntimeMins, $EstimatedRuntimeMins) $global:Site.Types[$DeploymentTypeName] = $PSBoundParameters; $global:Site.Calls += 'SetType' }
    function global:Update-CMDistributionPoint { param($ApplicationName, $DeploymentTypeName) $global:Site.Calls += 'Update' }
    function global:Start-CMContentDistribution { param($ApplicationName, $DistributionPointGroupName) $global:Site.Calls += 'Distribute' }
    function global:Get-CMApplicationDeployment { param($Name, $CollectionName) $global:Site.Deployments["$Name|$CollectionName"] }
    function global:New-CMApplicationDeployment { param($Name, $CollectionName, $DeployAction, $DeployPurpose, $UserNotification) $global:Site.Deployments["$Name|$CollectionName"] = $PSBoundParameters; $global:Site.Calls += 'Deploy' }
    function global:Get-CMDeployment { param($SoftwareName, $CollectionName) $global:Status }
    function global:Get-CMDistributionStatus { [pscustomobject]@{ SoftwareName = $global:AppName; NumberSuccess = 1; NumberErrors = 0 } }
    function global:Get-CimInstance { [CmdletBinding()] param($ComputerName, $Namespace, $Query) [pscustomobject]@{ MachineName = 'TEST01'; ErrorCode = -2016345060 } }

    Import-Module "$PSScriptRoot/../Worker/PackagingAutomation.psm1" -Force
    Mock -ModuleName PackagingAutomation Connect-Site { Push-Location ([System.IO.Path]::GetTempPath()) }
    Mock -ModuleName PackagingAutomation Get-MsiInfo {
        @{ ProductName = 'Acme Tool 1.2.3'; Manufacturer = 'Acme, Inc.'; ProductVersion = '1.2.3'; ProductCode = '{11111111-2222-3333-4444-555555555555}'; Architecture = 'x64' }
    }
    Mock -ModuleName PackagingAutomation Get-FileVersionInfo { $global:ExeInfo }

    function New-World {
        $root = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid())
        foreach ($d in 'Work', 'Intake', 'Share', 'Toolkit/PSAppDeployToolkit', 'Toolkit/Config') { $null = New-Item (Join-Path $root $d) -ItemType Directory -Force }
        'exe' | Set-Content "$root/Toolkit/Invoke-AppDeployToolkit.exe"
        "@{ Toolkit = @{`n LogPath = 'C:\distrib\logs'`n} }" | Set-Content "$root/Toolkit/Config/config.psd1"
        '"Product","Vendor"', '"Notepad++ (x64)","Notepad++"', '"Zoom Workplace","Zoom"' | Set-Content "$root/pmpc.csv"
        $global:Site = @{ Apps = @{}; Types = @{}; Deployments = @{}; Calls = @() }
        $global:Members = 5
        $global:AppName = 'Acme Tool 1.2.3'
        $global:Status = [pscustomobject]@{ NumberTargeted = 5; NumberSuccess = 5; NumberErrors = 0; NumberInProgress = 0 }
        $global:ExeInfo = @{ ProductName = 'Widget'; CompanyName = 'Widget Co'; ProductVersion = '4.0'; FileVersion = '4.0'; OriginalFilename = ''; Comments = '' }
        $config = Import-PackagingConfig "$PSScriptRoot/../Worker/PackagingAutomation.config.example.psd1"
        $config.WorkRoot = "$root/Work"; $config.IntakeShare = "$root/Intake"; $config.SourceShare = "$root/Share"; $config.ToolkitRoot = "$root/Toolkit"
        $config.TemplatePath = "$PSScriptRoot/../Worker/Template/Invoke-AppDeployToolkit.ps1"; $config.PatchMyPcList = "$root/pmpc.csv"
        $config
    }
    function Add-Intake { param($Config, $Folder, [hashtable]$Files) foreach ($n in $Files.Keys) { $p = Join-Path "$($Config.IntakeShare)/$Folder" $n; $null = New-Item (Split-Path $p) -ItemType Directory -Force; [System.IO.File]::WriteAllText($p, $Files[$n]) } }
    function Step { param($Config, $Name, $More = @{}) $r = @{ requestId = 'PKG-1001'; folderName = 'app' }; foreach ($k in $More.Keys) { $r[$k] = $More[$k] }; Invoke-PackagingStep -Step $Name -Request $r -Config $Config }
    # Follows nextStep the same way the flow does.
    function Run-Line { param($Config, $From = 'CheckCatalog', $More = @{}) do { $x = Step $Config $From $More; $From = $x.nextStep; $More = @{} } while ($x.outcome -eq 'Continue'); $x }
    function Get-Script { param($Config) [System.IO.File]::ReadAllText("$($Config.WorkRoot)/PKG-1001/Package/Content/Invoke-AppDeployToolkit.ps1") }

    # Runs one generated section with stand-ins for the PSADT commands and records what it launched.
    function Invoke-Section {
        param($Config, [ValidateSet('Install', 'Uninstall')]$Kind, $ExitCode = 0, $Registered = $true, $Apps = @(), [string[]]$NewIcons = @())
        $text = (Get-Script $Config)
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$null)
        $name = "$Kind-ADTDeployment"
        $function = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true).Extent.Text
        $desk = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid()); $null = New-Item $desk -ItemType Directory
        'x' | Set-Content "$desk/Other App.lnk"
        $log = Join-Path $desk 'log.txt'
        $function = $function -replace 'Out-File -FilePath \$logFile', 'Out-File -FilePath $testLog'
        $run = [scriptblock]::Create(@'
param($Function, $Kind, $ExitCode, $Registered, $Apps, $NewIcons, $envCommonDesktop, $testLog, $files)
$launched = New-Object System.Collections.ArrayList; $removed = New-Object System.Collections.ArrayList; $keys = @{}
$adtSession = [pscustomobject]@{ InstallPhase = ''; DeploymentType = $Kind; AppProcessesToClose = @(); UseDefaultMsi = $false; DirFiles = $files }
function Write-ADTLogEntry { param($Message, $Severity) }
function Show-ADTInstallationWelcome { [CmdletBinding()] param([switch]$AllowDefer, $DeferTimes, [switch]$CheckDiskSpace, [switch]$PersistPrompt, $CloseProcesses, $CloseProcessesCountdown, [switch]$Silent) }
function Show-ADTInstallationProgress { }
function Show-ADTInstallationPrompt { }
function Start-ADTProcess { param($FilePath, $ArgumentList, $WorkingDirectory, $WindowStyle, [switch]$PassThru, $IgnoreExitCodes) $null = $launched.Add("$FilePath $ArgumentList"); foreach ($i in $NewIcons) { 'x' | Set-Content "$envCommonDesktop/$i" }; [pscustomobject]@{ ExitCode = $ExitCode } }
function Get-ADTApplication { param($Name, $NameMatch) $Apps | Where-Object { -not $Name -or $_.DisplayName -like "*$Name*" } }
function Set-ADTRegistryKey { param($Key, $Name, $Value, $Type) $keys["$Key|$Name"] = $Value }
function Remove-ADTRegistryKey { param($Key) $null = $removed.Add($Key) }
function Remove-ADTFile { param($LiteralPath) $null = $removed.Add((Split-Path $LiteralPath -Leaf)); Remove-Item -LiteralPath $LiteralPath }
function Test-Path { param($LiteralPath, $PathType) if ("$LiteralPath" -like 'HKLM:*') { $Registered } else { Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath } }
$err = ''
. ([scriptblock]::Create($Function))
try { & "$Kind-ADTDeployment" | Out-Null } catch { $err = $_.Exception.Message }
[pscustomobject]@{ Launched = @($launched); Removed = @($removed); Keys = $keys; Error = $err }
'@)
        & $run $function $Kind $ExitCode $Registered $Apps $NewIcons $desk $log "$($Config.WorkRoot)/PKG-1001/Package/Content/Files"
    }
}

Describe 'MSI, start to finish' {
    BeforeEach { $c = New-World; Add-Intake $c 'app' @{ 'AcmeSetup.msi' = 'msi'; 'readme.txt' = 'hi' } }

    It 'runs every step and stops for review' {
        $r = Run-Line $c
        $r.outcome | Should -Be 'Review' -Because "$($r.code) $($r.message)"
        $r.package.ApplicationName | Should -Be 'Acme Tool 1.2.3'
        $r.package.Vendor | Should -Be 'Acme'
        $r.nextStep | Should -Be 'Import'
    }
    It 'installs with the right command, brands it and removes the new desktop icon only' {
        $null = Run-Line $c
        $i = Invoke-Section $c Install -NewIcons 'Acme Tool.lnk', 'Random Launcher.lnk'
        $i.Error | Should -BeNullOrEmpty
        $i.Launched.Count | Should -Be 1
        $i.Launched[0] | Should -Match '^msiexec\.exe /i ".*AcmeSetup\.msi" /qn ALLUSERS=1 REBOOT=ReallySuppress /L\*v "C:\\distrib\\logs\\Acme_Tool_1\.2\.3_Setup_Install_\d+_\d+\.log"$'
        $i.Keys['HKLM:\SOFTWARE\ConsumersEnergy\Applications\Acme_Tool_1.2.3_v1.0|ProductVersion'] | Should -Be '1.2.3'
        $i.Removed | Should -Contain 'Acme Tool.lnk'
        $i.Removed | Should -Contain 'Random Launcher.lnk'
        $i.Removed | Should -Not -Contain 'Other App.lnk'
    }
    It 'fails the install on a bad exit code, and when the product never registered' {
        $null = Run-Line $c
        (Invoke-Section $c Install -ExitCode 1603).Error | Should -Match '1603'
        (Invoke-Section $c Install -Registered $false).Error | Should -Match 'not registered'
        (Invoke-Section $c Install -ExitCode 3010).Error | Should -BeNullOrEmpty
    }
    It 'uninstalls by product code and treats not installed as fine' {
        $null = Run-Line $c
        $u = Invoke-Section $c Uninstall -ExitCode 1605
        $u.Error | Should -BeNullOrEmpty
        $u.Launched[0] | Should -Match '^msiexec\.exe /x \{11111111-2222-3333-4444-555555555555\} /qn REBOOT=ReallySuppress /L\*v "C:\\distrib\\logs\\'
        $u.Removed | Should -Contain 'HKLM:\SOFTWARE\ConsumersEnergy\Applications\Acme_Tool_1.2.3_v1.0'
    }
    It 'uses a transform when there is one' {
        Add-Intake $c 'app' @{ 'Acme.mst' = 'mst' }
        $null = Run-Line $c
        (Invoke-Section $c Install).Launched[0] | Should -Match 'AcmeSetup\.msi" TRANSFORMS=".*Acme\.mst" /qn'
    }
    It 'keeps the vendor files untouched and catches a changed one' {
        $null = Run-Line $c
        'changed' | Set-Content "$($c.WorkRoot)/PKG-1001/Package/Content/Files/AcmeSetup.msi"
        $r = Step $c 'Verify'
        $r.code | Should -Be 'PackageCheckFailed'
        $r.message | Should -Match 'AcmeSetup.msi\] changed'
    }
}

Describe 'EXE installers' {
    BeforeEach { $c = New-World }
    It 'knows <type> and uses its silent switch' -ForEach @(
        @{ type = 'Inno'; mark = 'Inno Setup'; route = 'Inno'; expect = '/VERYSILENT .*/LOG="C:\\distrib\\logs\\' }
        @{ type = 'NSIS'; mark = 'Nullsoft.NSIS'; route = 'Nsis'; expect = ' /S$' }
        @{ type = 'WiX bundle'; mark = '.wixburn'; route = 'Burn'; expect = '/quiet /norestart /log "C:\\distrib' }
        @{ type = 'InstallShield MSI'; mark = 'InstallShield'; route = 'InstallShieldMsi'; expect = '/S /v"/qn ALLUSERS=1 REBOOT=ReallySuppress /L\*v C:\\distrib\\logs\\[^"]+"$' }
    ) {
        Add-Intake $c 'app' @{ 'setup.exe' = "MZ $mark" }
        $r = Run-Line $c
        $r.outcome | Should -Be 'Review' -Because $r.message
        $r.package.Route | Should -Be $route
        $app = [pscustomobject]@{ DisplayName = 'Widget 4'; DisplayVersion = '4.0'; WindowsInstaller = $false; QuietUninstallString = ''; UninstallString = '"C:\W\unins.exe"' }
        $i = Invoke-Section $c Install -Apps $app
        $i.Error | Should -BeNullOrEmpty
        $i.Launched[0] | Should -Match $expect
        (Invoke-Section $c Install -Apps @()).Error | Should -Match 'not in Add/Remove Programs'
        (Invoke-Section $c Uninstall -Apps $app).Launched[0] | Should -Match '^C:\\W\\unins\.exe'
    }
    It 'uses a response file for InstallShield scripts' {
        Add-Intake $c 'app' @{ 'setup.exe' = 'MZ InstallShield'; 'setup.inx' = 'x'; 'setup.iss' = 'x' }
        (Run-Line $c).package.SilentArguments | Should -Be '/s /f1"{FILES}\setup.iss" /f2"{LOG}"'
    }
    It 'stops on an unknown EXE, then carries on once a switch is given' {
        Add-Intake $c 'app' @{ 'old.exe' = 'MZ mystery' }
        $r = Run-Line $c
        $r.code | Should -Be 'NoSilentSwitch'
        $r = Run-Line $c 'Build' @{ changes = @{ SilentArguments = '-quiet -noreboot' } }
        $r.outcome | Should -Be 'Review' -Because $r.message
        (Get-Content "$($c.WorkRoot)/PKG-1001/Package/PACKAGING_NOTES.txt" -Raw) | Should -Match 'SilentArguments changed'
    }
    It 'asks when details are missing or there are several installers' {
        $global:ExeInfo = @{ ProductName = ''; CompanyName = ''; ProductVersion = ''; FileVersion = ''; OriginalFilename = ''; Comments = '' }
        Add-Intake $c 'app' @{ 'a.exe' = 'MZ Inno Setup' }
        (Run-Line $c).code | Should -Be 'MissingDetails'
        Add-Intake $c 'app' @{ 'b.exe' = 'MZ Inno Setup' }
        $r = Run-Line $c; $r.code | Should -Be 'MultipleInstallers'
        $r = Run-Line $c 'Identify' @{ changes = @{ PrimaryInstaller = 'b.exe'; ProductName = 'Beehive'; Vendor = 'Hive'; Version = '2.0' } }
        $r.outcome | Should -Be 'Review' -Because $r.message
        $r.package.PrimaryInstaller | Should -Be 'b.exe'
    }
}

Describe 'Safety' {
    BeforeEach { $c = New-World; Add-Intake $c 'app' @{ 'old.exe' = 'MZ mystery' } }
    It 'never lets a silent switch turn into code' {
        $null = Run-Line $c
        $evil = "/S'; Remove-Item C:\ -Recurse; '`$(calc)" + [char]0x2019 + '; calc; ' + [char]0x2018 + '@@LOGDIR@@'
        $r = Run-Line $c 'Build' @{ changes = @{ SilentArguments = $evil } }
        $ast = [System.Management.Automation.Language.Parser]::ParseInput((Get-Script $c), [ref]$null, [ref]$null)
        $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and "$($n.GetCommandName())" -in 'Remove-Item', 'calc' }, $true).Count | Should -Be 0
        $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $n.Value -eq $evil }, $true).Count | Should -Be 1
    }
    It 'rejects <why>' -ForEach @(
        @{ why = 'a field that is not on the list'; change = @{ StagedCollection = 'All Systems' }; code = 'ChangeNotAllowed' }
        @{ why = 'an unknown route'; change = @{ Route = 'Magic' }; code = 'ChangeNotAllowed' }
        @{ why = 'a name with code in it'; change = @{ ProductName = 'x$(calc)'; Vendor = 'V'; Version = '1'; SilentArguments = '/S' }; code = 'UnsafeText' }
        @{ why = 'an installer outside the source folder'; change = @{ PrimaryInstaller = '..\manifest.json' }; code = 'NoInstaller' }
    ) { $null = Run-Line $c; (Step $c 'Build' @{ changes = $change }).code | Should -Be $code }
    It 'rejects a path where a folder name should be' { (Step $c 'Intake' @{ folderName = '..\..\Windows' }).code | Should -Be 'UnsafeText' }
    It 'stops when Patch My PC covers it, unless the team says package it' {
        (Step $c 'CheckCatalog' @{ applicationName = 'Zoom Workplace 6.1' }).code | Should -Be 'InPatchMyPc'
        (Step $c 'CheckCatalog' @{ applicationName = 'Notepad++' }).code | Should -Be 'InPatchMyPc'
        (Step $c 'CheckCatalog' @{ applicationName = 'Zoom Workplace'; approvals = @('PackageAnyway') }).outcome | Should -Be 'Continue'
        (Step $c 'CheckCatalog' @{ applicationName = 'SEL Compass' }).outcome | Should -Be 'Continue'
    }
    It 'does not guess when the Patch My PC list is old or missing' {
        (Get-Item $c.PatchMyPcList).LastWriteTime = (Get-Date).AddDays(-90)
        (Step $c 'CheckCatalog').code | Should -Be 'CatalogUnavailable'
    }
}

Describe 'SCCM' {
    BeforeEach { $c = New-World; Add-Intake $c 'app' @{ 'AcmeSetup.msi' = 'msi' }; $null = Run-Line $c; $ok = @{ approvals = @('Reviewed') } }
    It 'will not import before review' { $r = Step $c 'Import'; $r.outcome | Should -Be 'Review'; $r.nextStep | Should -Be 'Import'; $Site.Calls.Count | Should -Be 0 }
    It 'creates the app, sends it out and deploys to the staged collection only' {
        $r = Step $c 'Import' $ok
        $r.outcome | Should -Be 'Testing' -Because $r.message
        $Site.Calls -join ',' | Should -Be 'NewApp,AddType,Distribute,Deploy'
        @($Site.Deployments.Keys) | Should -Be 'Acme Tool 1.2.3|STAGED TEST COLLECTION'
        $dt = $Site.Types['Acme Tool 1.2.3 (PSADT)']
        $dt.InstallCommand | Should -Be 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
        $dt.ScriptText | Should -Match 'Installed'
        Test-Path "$($c.SourceShare)/Acme Tool 1.2.3/Content/Files/AcmeSetup.msi" | Should -BeTrue
        Test-Path "$($c.SourceShare)/Acme Tool 1.2.3/SCCM_Commands.txt" | Should -BeTrue
    }
    It 'can run twice without making a second app or deployment' {
        $null = Step $c 'Import' $ok; $r = Step $c 'Import' $ok
        $r.outcome | Should -Be 'Testing' -Because $r.message
        $Site.Calls -join ',' | Should -Be 'NewApp,AddType,Distribute,Deploy,SetType,Update'
    }
    It 'refuses a collection that is too big' { $global:Members = 4000; $r = Step $c 'Import' $ok; $r.code | Should -Be 'CollectionTooBig'; $r.outcome | Should -Be 'NeedsTeam'; $Site.Calls.Count | Should -Be 0 }
    It 'leaves an app or folder it did not make alone' {
        $Site.Apps['Acme Tool 1.2.3'] = [pscustomobject]@{ Name = 'Acme Tool 1.2.3'; LocalizedDescription = 'made by hand' }
        (Step $c 'Import' $ok).code | Should -Be 'AppExists'
        $Site.Apps.Clear(); $null = New-Item "$($c.SourceShare)/Acme Tool 1.2.3" -ItemType Directory; 'keep' | Set-Content "$($c.SourceShare)/Acme Tool 1.2.3/mine.txt"
        (Step $c 'Import' $ok).code | Should -Be 'FolderExists'
        Test-Path "$($c.SourceShare)/Acme Tool 1.2.3/mine.txt" | Should -BeTrue
    }
    It 'reports test results and failures with the error code' {
        $null = Step $c 'Import' $ok
        (Step $c 'CheckTesting').message | Should -Match '5 of 5'
        $global:Status = [pscustomobject]@{ NumberTargeted = 5; NumberSuccess = 4; NumberErrors = 1; NumberInProgress = 0 }
        $r = Step $c 'CheckTesting'
        $r.code | Should -Be 'TestFailed'
        $r.outcome | Should -Be 'NeedsDecision'
        $r.details.devices[0].errorCode | Should -Be '0x87D1041C'
    }
    It 'fixes a failed test by rebuilding the same app, not a new one' {
        $null = Step $c 'Import' $ok
        $r = Run-Line $c 'CheckTesting' @{ changes = @{ SilentArguments = '/qn ALLUSERS=1 LICENSE=1 REBOOT=ReallySuppress' } }
        $r.outcome | Should -Be 'Review' -Because $r.message
        (Step $c 'Import' $ok).outcome | Should -Be 'Testing'
        $Site.Apps.Count | Should -Be 1
        (Step $c 'CheckTesting' @{ changes = @{ Version = '9.9' } }).code | Should -Be 'AlreadyImported'
    }
}

Describe 'Template' {
    It 'is a valid script with nothing left over from another app' {
        $errors = $null
        $path = (Resolve-Path "$PSScriptRoot/../Worker/Template/Invoke-AppDeployToolkit.ps1").Path
        $null = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
        @($errors).Count | Should -Be 0
        [System.IO.File]::ReadAllText($path) | Should -Not -Match 'Totalflow|WinTran|PCCU'
    }
}

Describe 'Runbook' {
    It 'returns one line of JSON even when the machine is not set up' {
        $b = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes('{"requestId":"PKG-1"}'))
        $out = @(& "$PSScriptRoot/../Worker/Start-PackagingStep.ps1" -Step 'Intake' -RequestBase64 $b)
        $out.Count | Should -Be 1
        ($out[0] | ConvertFrom-Json).code | Should -Be 'WorkerSetup'
    }
}
