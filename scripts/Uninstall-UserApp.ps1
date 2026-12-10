param (
[string]$targetAppName, # Software Name that you want to uninstall. Can be regex or DisplayName from Add/Remove Programs. Eg. "Zoom.*" or "Zoom Workspace (64-bit)"
[string]$versionRegex = ".*", # Software version that you want to uninstall. Default is ".*" which means any version. Can be regex or DisplayVersion from Add/Remove Programs. Eg. "3\..*" or "3.74.0"
[string]$vendorRegex = ".*", # Software vendor that you want to uninstall. Default is ".*" which means any vendor. Can be regex or Publisher from Add/Remove Programs. Eg. "Zoom.*" or "Zoom Video Communications, Inc."
[string]$silentFlag = "/S" # Silent flag for silent uninstall eg. /S (User can club multiple arguments together eg. /S /quiet)
)

$global:anyFailure = $false

# Function to check installed apps and uninstall them
function Check-AppPresence($username, $sid, $targetAppName, $versionRegex, $silentFlag, $vendorRegex) {
if (Test-Path -Path "Registry::HKEY_USERS\$sid") {
# Determine if the system is 64-bit or 32-bit and set the registry paths accordingly
if ([Environment]::Is64BitOperatingSystem) {
$regPaths = @(
"Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
"Registry::HKEY_USERS\$sid\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
)
} else {
$regPaths = @("Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Uninstall\*")
}

$Script:appCount = 0
$Script:failedCount = 0
$appList = foreach ($regPath in $regPaths) {
Get-ChildItem -Path $regPath | Get-ItemProperty
}

foreach ($app in $appList) {
$appName = $app.DisplayName
if ($appName -match $targetAppName -and $app.Publisher -match $vendorRegex) {
$appVer = $app.DisplayVersion
if ($appVer -match $versionRegex) {
$Script:appVersion = $appVer
$Script:registryKeyPath = $app.PSPath

Write-Host "`nUser: $username"
Write-Host "-----------------------------------"
Write-Host "Display Name: $appName"
Write-Host "Display Version: $appVer"


$Script:appCount++

if ($app.QuietUninstallString) {
$appUninstallString = $app.QuietUninstallString
} else {
$appUninstallString = $app.UninstallString
$appUninstallString += " $silentFlag"
}

if ($appUninstallString) {
Write-Host "Uninstall Path: $appUninstallString"
Get-Process | Where-Object { $_.Name -match "^$targetAppName.*" } | Stop-Process -Force
Start-Sleep -Seconds 10
try {
Start-Process -FilePath "cmd.exe" -ArgumentList "/c", $appUninstallString -NoNewWindow -Wait -PassThru | Wait-Process
Start-Sleep -Seconds 10

# Verify before cleaning up: only remove the uninstall key once the app is confirmed gone
if (Test-UninstallFailed -KeyPath $registryKeyPath -UninstallString $appUninstallString) {
$Script:failedCount++
Write-Host "Uninstall did not complete for $appName $appVer. Registry key kept so the app is still detected."
} elseif (Test-Path $registryKeyPath) {
try {
Remove-Item -Path $registryKeyPath -Recurse -Force
Write-Host "Removed orphaned registry key: $registryKeyPath"
} catch {
Write-Host "Failed to remove registry key: $registryKeyPath"
}
}

} catch {
$Script:failedCount++
Write-Host "An error occurred: $_"
}
} else {
Write-Host "Unable to determine uninstall string for $appName"
}
}
}
}

if ($Script:appCount -eq 0) {
Write-Host "$targetAppName with version matching $versionRegex not found for user: $username"
} elseif ($Script:failedCount -gt 0) {
$global:anyFailure = $true
Write-Host "Uninstallation of $targetAppName failed for $Script:failedCount of $Script:appCount install(s)."
} else {
Write-Host "$targetAppName successfully uninstalled."
}
} else {
Write-Host "Error while loading the registry hive for user '$username'"
}
Write-Host "-----------------------------------`n"
}

# Function to extract the uninstaller executable path from an uninstall string
function Get-UninstallExePath($uninstallString) {
if ($uninstallString -match '^\s*"([^"]+\.exe)"') { return $Matches[1] }
if ($uninstallString -match '^\s*(\S+\.exe)') { return $Matches[1] }
return $null
}

# Function to decide whether an uninstall failed. Runs BEFORE the uninstall key is removed,
# so a failed uninstall keeps its key and the app is still detected by scanners.
function Test-UninstallFailed {
param (
[string]$KeyPath,
[string]$UninstallString
)

# The uninstaller removed its own key: success
if (-not (Test-Path $KeyPath)) { return $false }

# MSI removes its key on success, so a remaining key means the uninstall failed
if ($UninstallString -match 'msiexec') { return $true }

# Install folder or uninstaller executable still on disk: failed
$props = Get-ItemProperty -Path $KeyPath -ErrorAction SilentlyContinue
if ($props.InstallLocation -and (Test-Path $props.InstallLocation)) { return $true }
$exePath = Get-UninstallExePath $UninstallString
if ($exePath -and (Test-Path $exePath)) { return $true }

# Files are gone and only the key is left: orphaned key, safe to remove
return $false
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

# Function to load the user's registry hive
function LoadUserRegistry($profilePath, $sid) {
$userHivePath = Join-Path $profilePath "NTUSER.DAT"
$loaded = Test-Path -Path "Registry::HKEY_USERS\$sid"

if (! $loaded) {
try {
reg load "HKU\$sid" $userHivePath 2>$null
$loaded = $true
} catch {
Write-Host "Error while loading the registry hive for user '$sid': $_"
}
}

return $loaded
}

# Function to unload the user's registry hive
function UnloadUserRegistry($sid) {
try {
if (Test-Path -Path "Registry::HKEY_USERS\$sid") {
reg unload "HKU\$sid" 2>$null 1>$null
}
} catch {
Write-Host "Error while unloading the registry hive for user '$sid': $_"
}
}

# Get a list of all user profiles from ProfileList (key name = SID, ProfileImagePath = profile folder).
# Only local/domain (S-1-5-21-*) and Azure AD (S-1-12-1-*) accounts are included; system accounts and .bak keys are skipped.
$profiles = Get-ChildItem "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList" | Get-ItemProperty | Where-Object {
$_.PSChildName -match '^S-1-(5-21|12-1)-[\d-]+$' -and
$_.ProfileImagePath -and (Test-Path -Path $_.ProfileImagePath -PathType Container)
}

foreach ($userProfile in $profiles) {
$sid = $userProfile.PSChildName
$profilePath = $userProfile.ProfileImagePath
$username = Get-UserName $sid $profilePath

if (LoadUserRegistry $profilePath $sid) {
Check-AppPresence $username $sid $targetAppName $versionRegex $silentFlag $vendorRegex
UnloadUserRegistry $sid
}
}

if ($global:anyFailure) { exit 1 }
exit 0
