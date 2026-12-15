# STEP 1 - Is the DriveWizard installer still running? (blank = finished)
Get-CimInstance Win32_Process | Where-Object { $_.Name -like '{7432B1AA*' -or $_.Name -like '*DPInst*' } | Select-Object Name, CommandLine | Format-List

# STEP 2 - How DriveWizard got registered
Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like '*DriveWizard*' -or $_.DisplayName -like '*Yaskawa*' -or $_.Publisher -like '*Yaskawa*' } | Select-Object DisplayName, DisplayVersion, UninstallString, SystemComponent, PSChildName | Format-List

# STEP 3 - Where the program files landed
Get-ChildItem 'C:\Program Files (x86)\Yaskawa', 'C:\Program Files\Yaskawa' -Recurse -Filter *.exe -ErrorAction SilentlyContinue | Select-Object FullName | Format-List

# STEP 4 - Yaskawa drivers in Windows
(pnputil.exe /enum-drivers | Out-String) -split '\r?\n\s*\r?\n' | Where-Object { $_ -match 'Yaskawa' }

# STEP 5 - Yaskawa certs
Get-ChildItem Cert:\LocalMachine\TrustedPublisher | Where-Object { $_.Subject -like '*Yaskawa*' } | Select-Object Subject, NotAfter, Thumbprint | Format-List

# STEP 6 - Export every Yaskawa cert to C:\Temp\Yaskawa
New-Item -Path 'C:\Temp\Yaskawa' -ItemType Directory -Force | Out-Null
Get-ChildItem Cert:\LocalMachine\TrustedPublisher | Where-Object { $_.Subject -like '*Yaskawa*' } | ForEach-Object { Export-Certificate -Cert $_ -FilePath "C:\Temp\Yaskawa\Yaskawa_$($_.Thumbprint.Substring(0,8)).cer" }
