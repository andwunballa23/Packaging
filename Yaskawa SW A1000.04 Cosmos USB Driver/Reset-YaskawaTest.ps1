# Run this AFTER the uninstall, before a clean install test. Removes the Yaskawa certs from Windows.
Get-ChildItem Cert:\LocalMachine\TrustedPublisher | Where-Object { $_.Subject -like '*Yaskawa*' } | Remove-Item

# Check - both of these should come back blank
Get-ChildItem Cert:\LocalMachine\TrustedPublisher | Where-Object { $_.Subject -like '*Yaskawa*' } | Select-Object Subject, Thumbprint | Format-List
(pnputil.exe /enum-drivers | Out-String) -split '\r?\n\s*\r?\n' | Where-Object { $_ -match 'Yaskawa' }
