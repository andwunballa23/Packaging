@{
    # Copy this file to C:\PackagingAutomation\config.psd1 on the packaging machine and fill it in there.
    # The filled-in copy never goes to GitHub.

    # Folders on the packaging machine
    WorkRoot            = 'C:\PackagingAutomation\Work'
    ToolkitRoot         = 'C:\PackagingAutomation\Toolkit'       # the team's full PSADT folder
    TemplatePath        = 'C:\PackagingAutomation\Template\Invoke-AppDeployToolkit.ps1'
    SevenZipPath        = 'C:\Program Files\7-Zip\7z.exe'
    WingetPath          = ''                                     # full path to winget.exe, Microsoft apps only
    PatchMyPcList       = 'C:\PackagingAutomation\PatchMyPC.csv' # CSV from patchmypc.com/supported-products
    PatchMyPcMaxAgeDays = 30

    # Shares
    IntakeShare         = '\\SERVER\PackagingIntake'             # the team drops installer folders here
    SourceShare         = '\\SERVER\Sources\Applications'        # SCCM content source

    # SCCM
    SiteCode            = 'XXX'
    SiteServer          = 'SCCMSERVER.domain.com'
    ConsoleModulePath   = 'C:\Program Files (x86)\Microsoft Configuration Manager\AdminConsole\bin\ConfigurationManager.psd1'
    StagedCollection    = 'STAGED TEST COLLECTION'
    MaxStagedDevices    = 25                                     # refuses to deploy if the collection is bigger
    DistributionGroup   = 'DISTRIBUTION POINT GROUP'
    DeployPurpose       = 'Available'                            # Available or Required
    MaxRuntimeMinutes   = 60

    # Package standards
    LogFolder           = 'C:\distrib\logs'
    BrandingRoot        = 'HKLM:\SOFTWARE\ConsumersEnergy\Applications'
    PackageRevision     = 'v1.0'
    ScriptAuthor        = 'Packaging Automation'

    # Safety
    AllowInstallerLaunch = $false   # $true lets the machine open an InstallShield EXE once to get the MSI inside it
    CollectClientLogs    = $false   # $true reads C:\distrib\logs from failed test devices over the admin share
}
