<#
.SYNOPSIS
    Removes the Microsoft 3D Viewer Store app for all users and stops it returning for new users.

.DESCRIPTION
    3D Viewer is a Microsoft Store (Appx) app, so it has no uninstall entry in the registry.
    This script removes the provisioned copy (which installs it for new user profiles) and
    the installed copy for every existing user, then verifies it is gone.

    Built for deployment as a Qualys Patch Management job (runs as SYSTEM). Also works with
    SCCM/MECM, Intune, or any tool that runs Windows PowerShell 5.1 elevated.

.PARAMETER DetectOnly
    Report what would be removed without changing anything. Use this for pilot runs.

.NOTES
    Exit codes: 0 = removed (or found, with -DetectOnly), 1 = removal failed, 101 = nothing found.
    Requires Windows PowerShell 5.1 (the Appx cmdlets are not loaded natively in PowerShell 7).
#>
[CmdletBinding()]
param (
    [switch]$DetectOnly
)

$PackageName = 'Microsoft.Microsoft3DViewer'

function Write-Log {
    param ([string]$Message)
    Write-Host "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $Message"
}

function Get-InstalledPackages {
    @(Get-AppxPackage -AllUsers -Name $PackageName -ErrorAction SilentlyContinue)
}

function Get-ProvisionedPackages {
    @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -eq $PackageName })
}

$modeNote = ''
if ($DetectOnly) { $modeNote = ' (DetectOnly: no changes will be made)' }
Write-Log "=== 3D Viewer removal started on $env:COMPUTERNAME$modeNote ==="

$installed   = Get-InstalledPackages
$provisioned = Get-ProvisionedPackages

if ($installed.Count -eq 0 -and $provisioned.Count -eq 0) {
    Write-Log "3D Viewer is not installed or provisioned. Nothing to remove."
    exit 101
}

if ($DetectOnly) {
    foreach ($package in $provisioned) { Write-Log "[DetectOnly] Would remove provisioned package $($package.PackageName)" }
    foreach ($package in $installed)   { Write-Log "[DetectOnly] Would remove $($package.PackageFullName) for all users" }
    exit 0
}

# Remove the provisioned copy first so new user profiles don't receive it again
foreach ($package in $provisioned) {
    try {
        $null = Remove-AppxProvisionedPackage -Online -PackageName $package.PackageName -ErrorAction Stop
        Write-Log "Removed provisioned package $($package.PackageName)"
    } catch {
        Write-Log "Could not remove provisioned package $($package.PackageName): $($_.Exception.Message)"
    }
}

foreach ($package in $installed) {
    try {
        Remove-AppxPackage -Package $package.PackageFullName -AllUsers -ErrorAction Stop
        Write-Log "Removed $($package.PackageFullName) for all users"
    } catch {
        Write-Log "Could not remove $($package.PackageFullName): $($_.Exception.Message)"
    }
}

# Verify
$remaining = @(Get-InstalledPackages) + @(Get-ProvisionedPackages)
if ($remaining.Count -gt 0) {
    Write-Log "FAILED: 3D Viewer is still present ($($remaining.Count) package(s))."
    exit 1
}
Write-Log "3D Viewer removed."
exit 0
