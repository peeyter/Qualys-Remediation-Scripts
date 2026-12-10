$targetAppName = "Chrome"

$chromeProcs = Get-Process -Name "chrome" -ErrorAction SilentlyContinue

if ($chromeProcs) {
Write-Host "Stopping running Chrome processes`n"
$chromeProcs | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
}

### Function to remove Chrome Dir
function Remove-ChromeDir ($userPath) {
$chromePath = Join-Path $userPath "AppData\Local\Google\Chrome"
$updatePath = Join-Path $userPath "AppData\Local\Google\Update"
$crashPath = Join-Path $userPath "AppData\Local\Google\CrashReports"

foreach ($path in @($chromePath, $updatePath, $crashPath)) {
if (Test-Path $path) {
try {
Write-Host "Removing: $path"
Remove-Item -Path $path -Recurse -Force -ErrorAction Stop
} catch {
Write-Host "Failed to remove $path. Error: $_"
}
}
}

$shortcuts = @(
"Desktop\Google Chrome.lnk",
"AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Google Chrome.lnk"
)

foreach ($relShortcut in $shortcuts) {
$shortcutPath = Join-Path $userPath $relShortcut
if (Test-Path $shortcutPath) {
try {
Write-Host "Removing shortcut: $shortcutPath"
Remove-Item -Path $shortcutPath -Force -ErrorAction Stop
} catch {
Write-Host "Failed to remove shortcut: $shortcutPath. Error: $_"
}
}
}
}

### Remove leftover registry key

function Check-AppPresence($username, $sid, $targetAppName) {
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

$appList = foreach ($regPath in $regPaths) {
Get-ChildItem -Path $regPath | Get-ItemProperty
}

foreach ($app in $appList) {
$appName = $app.DisplayName
if ($appName -match $targetAppName) {
$Script:registryKeyPath = $app.PSPath

# Remove leftover registry key
if (Test-Path $registryKeyPath) {
try {
Remove-Item -Path $registryKeyPath -Recurse -Force
Write-Host "Removing registry key for user $username`: $registryKeyPath"
} catch {
Write-Host "Failed to remove registry key for user $username`: $registryKeyPath"
}
}
}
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

# Get a list of all user profiles (SID + profile folder) from the registry
$profiles = Get-UserProfiles

foreach ($userProfile in $profiles) {
$sid = $userProfile.PSChildName
$userPath = $userProfile.ProfileImagePath
$username = Get-UserName $sid $userPath
$chromePath = Join-Path $userPath "AppData\Local\Google\Chrome"

if (Test-Path $chromePath) {
Write-Host "Removing Chrome directory for user $username"
Remove-ChromeDir $userPath
}

if (LoadUserRegistry $userPath $sid) {
Check-AppPresence $username $sid $targetAppName
UnloadUserRegistry $sid
}
Write-Host "-----------------------------------`n"
}
