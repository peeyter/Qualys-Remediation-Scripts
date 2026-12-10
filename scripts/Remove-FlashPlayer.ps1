# Removes all Adobe Flash Player files from system-wide locations and all user profiles on Windows.
# File removal follows Adobe's official recommendation: https://helpx.adobe.com/flash-player/kb/uninstall-flash-player-windows.html

# System Flash paths
$systemPaths = @(
"C:\Windows\System32\Macromed\Flash",
"C:\Windows\SysWOW64\Macromed\Flash"
)

foreach ($path in $systemPaths) {
if (Test-Path $path) {
if ((Get-ChildItem -Path $path -Recurse -Force | Measure-Object).Count -eq 0) {
Write-Host "System Flash path is empty, skipping: $path"
}
else {
try {
Remove-Item "$path\*" -Recurse -Force -ErrorAction Stop
Write-Host "Cleaned system Flash path: $path"
}
catch {
Write-Host "Failed to clean system path: $path. Error: $_"
}
}
}
else {
Write-Host "System Flash path not found: $path"
}
}

# Enumerate user profiles
$profiles = Get-ChildItem "C:\Users" | Where-Object {
$_.PSIsContainer -and
$_.Name -notin @('Default', 'Default User', 'Public', 'All Users') -and
$_.Name -notlike '.*'
}

foreach ($Uprofile in $profiles) {

$flashPaths = @(
"$($Uprofile.FullName)\AppData\Roaming\Adobe\Flash Player",
"$($Uprofile.FullName)\AppData\Roaming\Macromedia\Flash Player"
)

foreach ($flashPath in $flashPaths) {
if (Test-Path $flashPath) {
if ((Get-ChildItem -Path $flashPath -Recurse -Force | Measure-Object).Count -eq 0) {
Write-Host "Flash folder is empty, skipping: $flashPath"
}
else {
try {
Remove-Item "$flashPath\*" -Recurse -Force -ErrorAction Stop
Write-Host "Removed Flash files from $flashPath for user: $($Uprofile.Name)"
}
catch {
Write-Host "Failed to remove Flash files from $flashPath for user: $($Uprofile.Name). Error: $_"
}
}
}
else {
Write-Host "Flash folder $flashPath not found for user: $($Uprofile.Name)"
}
}
}

Write-Host "Adobe Flash cleanup completed for all user profiles."