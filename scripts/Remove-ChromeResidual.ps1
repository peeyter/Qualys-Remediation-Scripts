param (
[string]$chromeMinVersion # e.g., "138.0.7204.183"
)

# Minimum Chrome version
$minVersion = [version]$chromeMinVersion

# Flag to track if any old Chrome was found
$global:anyOldChromeFound = $false

# Function to stop Chrome processes for a user
function Stop-ChromeForUser {
param ([string]$Username)

$chromeProcesses = Get-CimInstance Win32_Process -Filter "Name='chrome.exe'"

foreach ($proc in $chromeProcesses) {
$ownerInfo = $proc | Invoke-CimMethod -MethodName GetOwner -ErrorAction SilentlyContinue
if ($ownerInfo.User -eq $Username) {
try {
Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue
Write-Host "Stopped Chrome process (PID $($proc.ProcessId)) for user $Username"
Start-Sleep -Seconds 5
} catch {
Write-Host "Failed to stop process $($proc.ProcessId) for user $Username : $_"
}
}
}
}

# Function to stop all Chrome processes system-wide
function Stop-AllChromeProcesses {
$chromeProcesses = Get-Process -Name "chrome" -ErrorAction SilentlyContinue
if ($chromeProcesses) {
foreach ($proc in $chromeProcesses) {
try {
Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
Write-Host "Stopped Chrome process (PID $($proc.Id))"
} catch {
Write-Host "Failed to stop Chrome process (PID $($proc.Id)): $_"
}
}
Start-Sleep -Seconds 5
}
}

# Function to remove old Chrome folder
function Remove-OldChromeFolder {
param (
[string]$FolderPath,
[string]$Username = $null
)

if (-not (Test-Path $FolderPath)) { return }

# Include root first-level subfolders
$foldersToCheck = Get-ChildItem -Path $FolderPath -Directory -ErrorAction SilentlyContinue

foreach ($dir in $foldersToCheck) {
if ($dir -is [string]) { $dir = Get-Item $dir }

$files = Get-ChildItem -Path $dir.FullName -File -ErrorAction SilentlyContinue |
Where-Object { $_.Name -match "chrome\.(exe|dll)$" }

foreach ($file in $files) {
try {
$version = [version](Get-Item $file.FullName).VersionInfo.FileVersion
if ($version -lt $minVersion) {
$global:anyOldChromeFound = $true

if ($Username) {
Stop-ChromeForUser -Username $Username
}

try {
Remove-Item -Path $dir.FullName -Recurse -Force -ErrorAction Stop
if ($Username) {
Write-Host "Deleted old Chrome folder for user '$Username': $($dir.FullName)"
} else {
Write-Host "Deleted old Chrome folder: $($dir.FullName)"
}
} catch {
Write-Host "Failed to delete folder $($dir.FullName): $_"
}

break
}
} catch {
Write-Host "Failed to process file $($file.FullName): $_"
}
}
}
}

# Function to remove old Chrome from user profiles
function Remove-OldChromeFromUsers {
$chromeSubPaths = @(
"AppData\Local\Google\Chrome\Application",
"Local Settings\Application Data\Google\Chrome\Application"
)

Get-ChildItem "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList" | ForEach-Object {
$props = Get-ItemProperty $_.PsPath -ErrorAction SilentlyContinue
$profilePath = $props.ProfileImagePath

if ($profilePath -match "^C:\\Users\\") {
$username = Split-Path $profilePath -Leaf

foreach ($subPath in $chromeSubPaths) {
$fullPath = Join-Path $profilePath $subPath
Remove-OldChromeFolder -FolderPath $fullPath -Username $username
}
}
}
}

# Function to remove old Chrome from system locations
function Remove-OldChromeFromSystem {
$systemPaths = @(
"$env:ProgramFiles\Google\Chrome\Application",
"${env:ProgramFiles(x86)}\Google\Chrome\Application"
)

# Stop Chrome globally before deleting system paths
Stop-AllChromeProcesses

foreach ($path in $systemPaths) {
Remove-OldChromeFolder -FolderPath $path
}
}

# ================================
# Main Execution
# ================================
Write-Host "Starting Chrome cleanup..."
Write-Host ('#' * 50)

# Remove old Chrome
Remove-OldChromeFromUsers
Remove-OldChromeFromSystem

if (-not $global:anyOldChromeFound) {
Write-Host "No old Chrome version (< $minVersion) found for any user or system locations."
exit 101
}

Write-Host ('#' * 50)
Write-Host "Chrome cleanup completed."