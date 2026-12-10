$url = "https://download.microsoft.com/download/13eaffaa-0961-4a6a-863b-26d1f8b0ca15/SaRACmd_17_01_3309_000.zip"
$tempPath = "C:\Windows\Temp"
$zipPath = Join-Path $tempPath "SaRAcmd.zip"
$extractPath = Join-Path $tempPath "SaRACmd_17_01_3309_000"

# Detect Microsoft 365 / Office 2019+ (Click-to-Run). These also use the 16.0 registry key,
# so Office 2016 cleanup is skipped when they are present to avoid damaging them.
function Test-ModernOfficePresent {
$c2r = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration" -ErrorAction SilentlyContinue
if ($c2r -and $c2r.ProductReleaseIds -match 'O365|M365|2019|2021|2024') { return $true }
return $false
}

# Detect Office Versions (2013 / 2016)
function Detect-OfficeVersions {
$found = @()
$regPaths = @("HKLM:\SOFTWARE\Microsoft\Office","HKLM:\SOFTWARE\WOW6432Node\Microsoft\Office")
foreach ($path in $regPaths) {
if (Test-Path $path) {
foreach ($sub in Get-ChildItem $path -ErrorAction SilentlyContinue) {
if ($sub.PSChildName -eq "15.0" -and "2013" -notin $found) { $found += "2013" }
if ($sub.PSChildName -eq "16.0" -and "2016" -notin $found -and -not (Test-ModernOfficePresent)) { $found += "2016" }
}
}
}
return $found
}

if (Test-ModernOfficePresent) {
Write-Host "Microsoft 365 / Office 2019+ (Click-to-Run) detected. Office 2016 removal will be skipped to protect it."
}

$officeVersions = Detect-OfficeVersions
if (-not $officeVersions) {
Write-Host "No Office 2013 or 2016 detected in registry. Exiting."
exit 0
}
Write-Host "Detected Office versions in registry: $($officeVersions -join ', ')"

# Kill MS Office processes
$officeProcesses = @(
"WINWORD", "EXCEL", "POWERPNT", "OUTLOOK", "MSACCESS",
"ONENOTE", "MSPUB", "LYNC", "VISIO", "PROJECT"
)

foreach ($procName in $officeProcesses) {
$proc = Get-Process -Name $procName -ErrorAction SilentlyContinue
if ($proc) {
Write-Host "Killing $procName..."
Stop-Process -Name $procName -Force
}
}

# Download SaRA
if (Test-Path $zipPath) { Remove-Item $zipPath -Recurse -Force }
Write-Host "Downloading SaRA"
try {
if (Get-Command Start-BitsTransfer -ErrorAction SilentlyContinue) {
Start-BitsTransfer -Source $url -Destination $zipPath -ErrorAction Stop
}
elseif (Get-Command Invoke-WebRequest -ErrorAction SilentlyContinue) {
Invoke-WebRequest -Uri $url -OutFile $zipPath -UseBasicParsing -ErrorAction Stop
}
else {
throw "No supported download method available on this system."
}

if (-not (Test-Path $zipPath)) {
throw "Download completed but file not found: $zipPath"
}

Write-Host "Download completed successfully."
}
catch {
Write-Host "Failed to download SaRA: $($_.Exception.Message)"
exit 1
}

# Extract SaRA
if (Test-Path $extractPath) { Remove-Item $extractPath -Recurse -Force }
Expand-Archive -Path $zipPath -DestinationPath $extractPath -Force
$saraExe = Join-Path $extractPath "SaRAcmd.exe"
if (-not (Test-Path $saraExe)) { throw "SaRAcmd.exe not found after extraction." }

# Verify SaRA is signed by Microsoft before running it
$signature = Get-AuthenticodeSignature -FilePath $saraExe
if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
Write-Host "SaRAcmd.exe failed signature validation (status: $($signature.Status)). Aborting."
Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
Remove-Item $extractPath -Recurse -Force -ErrorAction SilentlyContinue
exit 1
}
Write-Host "SaRAcmd.exe signature verified."

# User Registry Hive Functions
# Function to list user profiles from ProfileList (key name = SID, ProfileImagePath = profile folder).
# Only local/domain (S-1-5-21-*) and Azure AD (S-1-12-1-*) accounts are included; system accounts and .bak keys are skipped.
function Get-UserProfiles {
Get-ChildItem "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList" | Get-ItemProperty | Where-Object {
$_.PSChildName -match '^S-1-(5-21|12-1)-[\d-]+$' -and
$_.ProfileImagePath -and (Test-Path -Path $_.ProfileImagePath -PathType Container)
}
}

# Function to resolve a SID to DOMAIN\user (falls back to the profile folder name if the account can't be resolved)
function Get-UserName($sid, $profilePath) {
try {
$account = New-Object System.Security.Principal.SecurityIdentifier($sid)
return $account.Translate([System.Security.Principal.NTAccount]).Value
} catch {
return Split-Path -Path $profilePath -Leaf
}
}

function LoadUserRegistry($profilePath, $sid) {
$userHivePath = Join-Path $profilePath "NTUSER.DAT"
if (-not (Test-Path $userHivePath)) { return $false }

$loaded = Test-Path -Path "Registry::HKEY_USERS\$sid"
if (-not $loaded) {
try {
reg load "HKU\$sid" $userHivePath 2>$null | Out-Null
$loaded = $true
} catch {
Write-Host "Error while loading registry hive for SID '$sid': $_"
}
}
return $loaded
}

function UnloadUserRegistry($sid) {
try {
if (Test-Path -Path "Registry::HKEY_USERS\$sid") {
reg unload "HKU\$sid" 2>$null | Out-Null
}
} catch {
Write-Host "Error while unloading registry hive for SID '$sid': $_"
}
}

# Run SaRA for each version found
foreach ($ver in $officeVersions) {
Write-Host "`nRunning SaRA OfficeScrubScenario for Office $ver"
$outputLog = Join-Path $tempPath "SaRA_Output_$ver.txt"

& $saraExe -S OfficeScrubScenario -AcceptEula -OfficeVersion $ver -ForceExit |
Tee-Object -FilePath $outputLog

$logText = Get-Content $outputLog -Raw

if ($logText -match "exit code: \[0\]") {
Write-Host "SaRA successfully removed Office $ver. Cleaning registry keys..."
$regVer = if ($ver -eq "2013") { "15.0" } else { "16.0" }

# Loop through profiles
$profiles = Get-UserProfiles
foreach ($userProfile in $profiles) {
$sid = $userProfile.PSChildName
$username = Get-UserName $sid $userProfile.ProfileImagePath
if (LoadUserRegistry $userProfile.ProfileImagePath $sid) {
$keyPath = "Registry::HKEY_USERS\$sid\Software\Microsoft\Office\$regVer"
if (Test-Path $keyPath) {
Remove-Item -Path $keyPath -Recurse -Force
Write-Host "Deleted $keyPath for user $username"
}
UnloadUserRegistry $sid
}
}
}
elseif ($logText -match "We could not find the specified Office version") {
Write-Host "Office $ver not found by SaRA skipping registry cleanup."
}
else {
Write-Host "SaRA failed for Office $ver. Check $outputLog for details."
}
}

# Cleanup temp files
Write-Host "Cleaning up temporary files..."
Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
Remove-Item $extractPath -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "Done."