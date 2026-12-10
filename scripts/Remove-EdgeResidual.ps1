param (
[string]$edgeMinVersion # e.g., "143.0.3650.96"
)

# Minimum Edge version
$minVersion = [version]$edgeMinVersion

# Flag to track if any old Edge was found
$global:anyOldEdgeFound = $false

# Stop all Edge processes
function Stop-AllEdgeProcesses {
Get-Process -Name "msedge" -ErrorAction SilentlyContinue | ForEach-Object {
try {
Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
Write-Host "Stopped Edge process (PID $($_.Id))"
} catch {
Write-Host "Failed to stop Edge process (PID $($_.Id)): $_"
}
}
Start-Sleep -Seconds 5
}

# Remove old Edge folders
function Remove-OldEdgeFolder {
param (
[string]$FolderPath
)

if (-not (Test-Path $FolderPath)) {
return
}

# Check Application\msedge.exe
$rootEdgeExe = Join-Path $FolderPath "msedge.exe"

if (Test-Path $rootEdgeExe) {
try {
$rootVersion = [version](Get-Item $rootEdgeExe).VersionInfo.FileVersion

if ($rootVersion -lt $minVersion) {
$global:anyOldEdgeFound = $true
Write-Host "Old Edge found at Application root: $rootVersion (< $minVersion)"

Stop-AllEdgeProcesses

try {
Remove-Item -Path $FolderPath -Recurse -Force -ErrorAction Stop
Write-Host "Deleted Application folder: $FolderPath"
return
} catch {
Write-Host "Failed to delete Application folder $FolderPath : $_"
}
}
} catch {
Write-Host "Failed to read version from $rootEdgeExe : $_"
}
}

# Check Application\<version>\msedge.exe
$versionDirs = Get-ChildItem -Path $FolderPath -Directory -ErrorAction SilentlyContinue

foreach ($dir in $versionDirs) {
$edgeExe = Join-Path $dir.FullName "msedge.exe"

if (-not (Test-Path $edgeExe)) {
continue
}

try {
$fileVersion = [version](Get-Item $edgeExe).VersionInfo.FileVersion

if ($fileVersion -lt $minVersion) {
$global:anyOldEdgeFound = $true
Write-Host "Old Edge detected: $fileVersion (< $minVersion)"
Write-Host "Removing version folder: $($dir.FullName)"

Stop-AllEdgeProcesses

try {
Remove-Item -Path $dir.FullName -Recurse -Force -ErrorAction Stop
Write-Host "Deleted: $($dir.FullName)"
} catch {
Write-Host "Failed to delete $($dir.FullName): $_"
}
}
} catch {
Write-Host "Failed to read version from $edgeExe : $_"
}
}
}

# Remove old Edge from system paths
function Remove-OldEdgeFromSystem {
$systemPaths = @(
"$env:ProgramFiles\Microsoft\Edge\Application",
"${env:ProgramFiles(x86)}\Microsoft\Edge\Application"
)

foreach ($path in $systemPaths) {
Write-Host "Checking path: $path"
Remove-OldEdgeFolder -FolderPath $path
}
}

# Main Execution
Write-Host "Starting Edge cleanup..."
Write-Host ('#' * 50)

Remove-OldEdgeFromSystem

if (-not $global:anyOldEdgeFound) {
Write-Host "No old Edge version (< $minVersion) found."
exit 101
}

Write-Host ('#' * 50)
Write-Host "Edge cleanup completed successfully."
exit 0