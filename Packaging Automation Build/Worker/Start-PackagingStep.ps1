<#
    Azure Automation runbook. Runtime: PowerShell 5.1. Runs on the packaging machine's Hybrid Worker Group.
    The flow sends the step name and the request as Base64 JSON. This sends back one line of JSON and nothing else.
#>
param(
    [Parameter(Mandatory = $true)][string]$Step,
    [Parameter(Mandatory = $true)][string]$RequestBase64
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try {
    Import-Module 'C:\PackagingAutomation\PackagingAutomation.psm1' -Force
    $json = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($RequestBase64))
    $request = ConvertTo-Hashtable ($json | ConvertFrom-Json)
    $config = Import-PackagingConfig
    $result = @(Invoke-PackagingStep -Step $Step -Request $request -Config $config)[-1]
} catch {
    $result = [pscustomobject]@{
        step = $Step; outcome = 'NeedsTeam'; nextStep = $Step; code = 'WorkerSetup'
        message = $_.Exception.Message; details = [pscustomobject]@{}; package = [pscustomobject]@{}
    }
}
Write-Output ($result | ConvertTo-Json -Depth 8 -Compress)
