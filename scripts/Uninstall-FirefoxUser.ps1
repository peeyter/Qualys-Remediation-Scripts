$filterDisplayName = "Firefox"
$silentFlags = " /S"
$global:anyFailure = $false

# Function to check installed apps and uninstall them
function Uninstall-UserApps($username, $sid, $filterDisplayName, $silentFlags) {
if (Test-Path -Path "Registry::HKEY_USERS\$sid")
{
$installedApps = Get-ItemProperty -Path "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
"Registry::HKEY_USERS\$sid\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*" |
Where-Object { $_.DisplayName -like "*$filterDisplayName*" } |
Select-Object DisplayName, DisplayVersion, PSPath, @{Name="UninstallPath";Expression={
if ($_.QuietUninstallString) {
$_.QuietUninstallString
} elseif ($_.UninstallString) {
$uninstallString = $_.UninstallString
# Modify the uninstall string to add silent flags
if ($null -eq $silentFlags) {
if ($uninstallString -match "msiexec") {
$uninstallString += " /quiet /norestart"
} elseif ($uninstallString -match "uninstall.exe") {
$uninstallString += " /S"
} elseif ($uninstallString -match "setup.exe") {
$uninstallString += " /quiet"
} else {
$uninstallString += " /S /norestart"
}
} else {
$uninstallString += " $silentFlags"
}
$uninstallString
} else {
$null
}
}} | Sort-Object DisplayName

# Check if any apps were found
if ($installedApps.Count -eq 0) {
Write-Host "No matching applications found for user: $username"
Write-Host "-----------------------------------"
} else {
Write-Host "User: $username"
Write-Host "-----------------------------------"

foreach ($app in $installedApps) {
$displayName = $app.DisplayName
$displayVersion = $app.DisplayVersion
$uninstallPath = $app.UninstallPath
$Script:registryKeyPath = $app.PSPath
Write-Host "Display Name: $displayName"
Write-Host "Display Version: $displayVersion"
Write-Host "Uninstall Path: $uninstallPath"

if ($uninstallPath) {
# Execute the uninstall command silently
Get-Process | Where-Object { $_.Name -match "^$filterDisplayName.*" } | Stop-Process -Force
Start-Sleep -Seconds 10
try {
Start-Process -FilePath "cmd.exe" -ArgumentList "/c", $uninstallPath -NoNewWindow -Wait -PassThru | Wait-Process
Start-Sleep -Seconds 10

# Verify before cleaning up: only remove the uninstall key once the app is confirmed gone
if (Test-UninstallFailed -KeyPath $registryKeyPath -UninstallString $uninstallPath) {
$global:anyFailure = $true
Write-Host "Uninstall did not complete for $displayName. Registry key kept so the app is still detected."
} else {
Write-Host "Uninstalled $displayName successfully."
if (Test-Path $registryKeyPath) {
try {
Remove-Item -Path $registryKeyPath -Recurse -Force
Write-Host "Removed orphaned registry key: $registryKeyPath"
} catch {
Write-Host "Failed to remove registry key: $registryKeyPath"
}
}
}
} catch {
$global:anyFailure = $true
Write-Error "An error occurred: $_"
}
} else {
Write-Host "Uninstall path not found"
}
Write-Host "-----------------------------------"
}
Write-Host "`n"
}
} else {
Write-Host "Error while loading the registry hive for user '$username'"
}
}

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

# Function to load the user's registry hive
function LoadUserRegistry($profilePath, $sid_username) {
$userHivePath = Join-Path $profilePath "NTUSER.DAT"
$loaded = Test-Path -Path "Registry::HKEY_USERS\$sid_username"
# Check if the registry hive is already loaded
if (! $loaded) {
try {
reg load "HKU\$sid_username" $userHivePath 2>$null
$loaded = $true
} catch {
Write-Host "Error while loading the registry hive for user '$sid_username': $_"
}
}
return $loaded
}

# Function to unload the user's registry hive
function UnloadUserRegistry($sid_username) {
try {
# Unload the registry hive only if it was successfully loaded
if (Test-Path -Path "Registry::HKEY_USERS\$sid_username") {
reg unload "HKU\$sid_username" 2>$null 1>$null
}
} catch {
Write-Host "Error while unloading the registry hive for user '$sid_username': $_"
}
}

# Get a list of all user profiles (SID + profile folder) from the registry
$profiles = Get-UserProfiles

foreach ($userProfile in $profiles) {
$sid = $userProfile.PSChildName
$profilePath = $userProfile.ProfileImagePath
$username = Get-UserName $sid $profilePath

Write-Host "Attempting to load registry hive for user '$username' with SID '$sid'..."
if (LoadUserRegistry $profilePath $sid) {
Uninstall-UserApps $username $sid $filterDisplayName $silentFlags
UnloadUserRegistry $sid
}
}

if ($global:anyFailure) { exit 1 }
exit 0
