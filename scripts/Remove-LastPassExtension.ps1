<#
.SYNOPSIS
    Removes and blocks the LastPass browser extension in Chrome, Edge, and Brave.

.DESCRIPTION
    Adds the LastPass extension IDs to each browser's ExtensionInstallBlocklist policy. The
    browser then disables and removes the extension for every user and prevents it from being
    reinstalled, including through browser sync. Deleting extension folders alone does not
    work, because sync puts the extension back.

    Built for deployment as a Qualys Patch Management job (runs as SYSTEM). Also works with
    SCCM/MECM, Intune, or any tool that runs Windows PowerShell 5.1 elevated.

.PARAMETER DetectOnly
    Report which policy entries would be added without changing anything.

.NOTES
    Exit codes: 0 = blocked (or already blocked), 1 = a policy could not be written.
    The policy applies at the next browser restart or policy refresh.
    If these browsers' extension policies are managed by Group Policy or Intune, add the IDs
    there instead: a GPO or Intune refresh replaces the values this script writes.
    Firefox is not covered. Use the Firefox ExtensionSettings policy for that.
#>
[CmdletBinding()]
param (
    [switch]$DetectOnly
)

# Extension IDs. If LastPass republishes its extension, confirm the ID from the store page URL.
$ExtensionIds = @(
    'hdokiejnpimakedhajhdlcegeplioahd',   # LastPass on the Chrome Web Store (installable in Chrome, Edge, and Brave)
    'bbcinlkgjjkejfdpemiealijmmooekmp'    # LastPass on Microsoft Edge Add-ons
)

$PolicyKeys = [ordered]@{
    'Google Chrome'  = 'HKLM:\SOFTWARE\Policies\Google\Chrome\ExtensionInstallBlocklist'
    'Microsoft Edge' = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\ExtensionInstallBlocklist'
    'Brave'          = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave\ExtensionInstallBlocklist'
}

function Write-Log {
    param ([string]$Message)
    Write-Host "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $Message"
}

$modeNote = ''
if ($DetectOnly) { $modeNote = ' (DetectOnly: no changes will be made)' }
Write-Log "=== LastPass extension block started on $env:COMPUTERNAME$modeNote ==="

$failed = $false

foreach ($browser in $PolicyKeys.Keys) {
    $key = $PolicyKeys[$browser]

    # Read the existing blocklist (values are named 1, 2, 3, ...)
    $blocked = @()
    $highest = 0
    if (Test-Path -LiteralPath $key) {
        $values = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if ($values) {
            foreach ($property in @($values.PSObject.Properties)) {
                if ($property.Name -match '^\d+$') {
                    $blocked += [string]$property.Value
                    if ([int]$property.Name -gt $highest) { $highest = [int]$property.Name }
                }
            }
        }
    }

    foreach ($id in $ExtensionIds) {
        if ($blocked -contains $id -or $blocked -contains '*') {
            Write-Log "${browser}: $id is already blocked."
            continue
        }
        if ($DetectOnly) {
            Write-Log "[DetectOnly] ${browser}: would block $id"
            continue
        }
        try {
            if (-not (Test-Path -LiteralPath $key)) { $null = New-Item -Path $key -Force -ErrorAction Stop }
            $highest++
            $null = New-ItemProperty -LiteralPath $key -Name ([string]$highest) -Value $id -PropertyType String -Force -ErrorAction Stop
            Write-Log "${browser}: blocked $id (policy value $highest)."
        } catch {
            $failed = $true
            Write-Log "${browser}: could not block ${id}: $($_.Exception.Message)"
        }
    }
}

if ($failed) { exit 1 }
Write-Log "Done. The extension is removed at the next browser restart or policy refresh."
exit 0
