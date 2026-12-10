<#
.SYNOPSIS
    Removes Zoom installs older than a minimum version, machine-wide and per-user.

.DESCRIPTION
    Only Zoom builds below -MinVersion are removed; current builds and Zoom user data are left
    in place. Covers the Zoom client under its different display names (Zoom, Zoom
    Workplace, 32/64-bit MSI builds). Zoom Rooms and Zoom plugins are not matched.

    Built for deployment as a Qualys Patch Management job (runs as SYSTEM). Also works with
    SCCM/MECM, Intune, or any tool that runs Windows PowerShell 5.1 elevated.

    How it works:
      1. Finds matching uninstall entries machine-wide and in every user profile
         (each user's registry hive is loaded, so logged-off users are covered too).
      2. Stops the app, runs a silent uninstall with a timeout, and verifies the app is gone
         before deleting any leftover uninstall key. A failed removal keeps its key, so
         scanners keep reporting it instead of the script hiding it.
      3. Removes leftover folders, services, scheduled tasks, startup entries, and shortcuts
         that point into the app's folders.

.PARAMETER DetectOnly
    Report what would be removed without changing anything. Use this for pilot runs.

.PARAMETER UninstallTimeoutSeconds
    Maximum time to wait for each uninstaller. An uninstaller still running after this is
    stopped, and the install is counted as failed if it is still present.

.PARAMETER MinVersion
    Required. Zoom builds below this version are removed (for example 6.2.0).

.NOTES
    Exit codes: 0 = removed (or found, with -DetectOnly), 1 = one or more removals failed,
                101 = nothing found.

    Running Zoom processes are stopped before an outdated copy is removed, which also
    closes any current Zoom running on that machine.
    VERIFY in a pilot: silent switch taken from vendor/community documentation.
    Per-user Zoom uninstalls through "Installer.exe /uninstall".
#>
[CmdletBinding()]
param (
    [switch]$DetectOnly,
    [int]$UninstallTimeoutSeconds = 600,
    [string]$MinVersion
)

if (-not $MinVersion) {
    Write-Host 'MinVersion is required, for example: -MinVersion 6.2.0'
    exit 1
}

# ----------------------------------------------------------------------------------------
# Application definition
# ----------------------------------------------------------------------------------------
$App = @{
    Name             = 'Zoom (outdated versions)'
    DisplayNameRegex = '^Zoom( Workplace| Workspace)?\s*(\((32|64)[- ]?bit\))?$'
    ExcludeRegex     = $null
    PublisherRegex   = 'Zoom'
    MinVersion       = $MinVersion
    ProcessNames     = @('Zoom')
    ExeSilentArgs    = ''
    Services         = @()
    MachinePaths     = @()
    UserPaths        = @()
}

# ----------------------------------------------------------------------------------------
# Removal engine (identical in every script in this repository)
# ----------------------------------------------------------------------------------------
$script:Found   = 0
$script:Failed  = 0
$script:Changed = $false

function Write-Log {
    param ([string]$Message)
    Write-Host "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $Message"
}

# User profiles from ProfileList (key name = SID, ProfileImagePath = profile folder).
# Only local/domain (S-1-5-21-*) and Azure AD (S-1-12-1-*) accounts; system accounts are skipped.
function Get-UserProfiles {
    Get-ChildItem -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction SilentlyContinue |
        Get-ItemProperty -ErrorAction SilentlyContinue |
        Where-Object {
            $_.PSChildName -match '^S-1-(5-21|12-1)-[\d-]+$' -and
            $_.ProfileImagePath -and (Test-Path -LiteralPath $_.ProfileImagePath -PathType Container)
        }
}

# Resolve a SID to DOMAIN\user, falling back to the profile folder name
function Get-UserName {
    param ([string]$Sid, [string]$ProfilePath)
    try {
        $identifier = New-Object System.Security.Principal.SecurityIdentifier($Sid)
        return $identifier.Translate([System.Security.Principal.NTAccount]).Value
    } catch {
        return (Split-Path -Path $ProfilePath -Leaf)
    }
}

# Load a user's registry hive. Returns 'AlreadyLoaded', 'Loaded', or $null on failure.
function Mount-UserHive {
    param ([string]$Sid, [string]$ProfilePath)
    if (Test-Path -LiteralPath "Registry::HKEY_USERS\$Sid") { return 'AlreadyLoaded' }
    $hivePath = Join-Path $ProfilePath 'NTUSER.DAT'
    if (-not (Test-Path -LiteralPath $hivePath)) { return $null }
    $null = & reg.exe load "HKU\$Sid" "$hivePath" 2>&1
    if ($LASTEXITCODE -eq 0) { return 'Loaded' }
    return $null
}

# Unload only hives this script loaded (never a logged-on user's hive)
function Dismount-UserHive {
    param ([string]$Sid, [string]$State)
    if ($State -ne 'Loaded') { return }
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    $null = & reg.exe unload "HKU\$Sid" 2>&1
}

function ConvertTo-Version {
    param ([string]$Text)
    if ($Text -notmatch '\d+(\.\d+){0,3}') { return $null }
    $value = $Matches[0]
    if ($value -notmatch '\.') { $value = "$value.0" }
    try { return [version]$value } catch { return $null }
}

# With MinVersion set, only versions below it are in scope. Unknown versions are left alone.
function Test-VersionInScope {
    param ([string]$Installed)
    if (-not $App.MinVersion) { return $true }
    $installedVersion = ConvertTo-Version $Installed
    $minimumVersion   = ConvertTo-Version $App.MinVersion
    if (-not $installedVersion -or -not $minimumVersion) { return $false }
    return ($installedVersion -lt $minimumVersion)
}

function Get-UninstallEntries {
    param ([string[]]$Roots, [string]$Scope, [string]$UserName = '')
    foreach ($root in $Roots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
            $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
            if (-not $props -or -not $props.DisplayName) { continue }
            if ($props.DisplayName -notmatch $App.DisplayNameRegex) { continue }
            if ($App.ExcludeRegex -and $props.DisplayName -match $App.ExcludeRegex) { continue }
            if ($App.PublisherRegex -and $props.Publisher -and $props.Publisher -notmatch $App.PublisherRegex) { continue }
            if (-not (Test-VersionInScope $props.DisplayVersion)) { continue }
            [pscustomobject]@{
                Name            = $props.DisplayName
                Version         = $props.DisplayVersion
                KeyPath         = $key.PSPath
                Uninstall       = $props.UninstallString
                QuietUninstall  = $props.QuietUninstallString
                InstallLocation = $props.InstallLocation
                Scope           = $Scope
                UserName        = $UserName
            }
        }
    }
}

function Format-Owner {
    param ($Entry)
    if ($Entry.UserName) { return " (user: $($Entry.UserName))" }
    return ' (machine-wide)'
}

# Extract the uninstaller executable from an uninstall string (quoted or unquoted)
function Get-UninstallExePath {
    param ([string]$Command)
    if ($Command -match '^\s*"([^"]+\.exe)"') { return $Matches[1] }
    if ($Command -match '^\s*([^"]+?\.exe)(\s|$)') { return $Matches[1] }
    return $null
}

function Get-UninstallCommand {
    param ($Entry)
    if ($Entry.QuietUninstall) { return [string]$Entry.QuietUninstall }
    $command = [string]$Entry.Uninstall
    if (-not $command) { return $null }
    if ($command -match 'msiexec') {
        # Always uninstall (/x), never repair (/i), and run silently
        if ($command -match '\{[0-9A-Fa-f-]{36}\}') { return "msiexec.exe /x $($Matches[0]) /qn /norestart" }
        return "$command /qn /norestart"
    }
    $exePath = Get-UninstallExePath $command
    if ($exePath -and $command -notmatch '^\s*"') {
        # Quote unquoted paths that contain spaces so cmd.exe runs the right file
        $command = '"' + $exePath + '"' + $command.Substring($command.IndexOf($exePath) + $exePath.Length)
    }
    if ($App.ExeSilentArgs) { $command = "$command $($App.ExeSilentArgs)" }
    return $command
}

function Stop-AppProcesses {
    foreach ($name in $App.ProcessNames) {
        foreach ($process in @(Get-Process -Name $name -ErrorAction SilentlyContinue)) {
            try {
                Stop-Process -Id $process.Id -Force -ErrorAction Stop
                Write-Log "  Stopped process $($process.ProcessName) (PID $($process.Id))"
            } catch {
                Write-Log "  Could not stop process $($process.ProcessName) (PID $($process.Id)): $($_.Exception.Message)"
            }
        }
    }
}

function Invoke-Uninstall {
    param ($Entry)
    $command = Get-UninstallCommand $Entry
    if (-not $command) {
        Write-Log "  No uninstall command is registered."
        return
    }
    Write-Log "  Running: $command"
    try {
        $process = Start-Process -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList '/c', "`"$command`"" -WindowStyle Hidden -PassThru -ErrorAction Stop
        $null = $process.Handle   # cache the handle so ExitCode is readable after the wait
        if (-not $process.WaitForExit($UninstallTimeoutSeconds * 1000)) {
            Write-Log "  Uninstaller still running after $UninstallTimeoutSeconds seconds; stopping it."
            $null = & taskkill.exe /PID $process.Id /T /F 2>&1
            return
        }
        Write-Log "  Uninstaller exit code: $($process.ExitCode)"
    } catch {
        Write-Log "  Could not start the uninstaller: $($_.Exception.Message)"
    }
}

# True when the app is gone: its key is gone, or only an orphaned key is left behind
function Test-EntryRemoved {
    param ($Entry)
    if (-not (Test-Path -LiteralPath $Entry.KeyPath)) { return $true }   # uninstaller removed its own key
    if ([string]$Entry.Uninstall -match 'msiexec') { return $false }     # MSI deletes its key on success
    $exePath = Get-UninstallExePath ([string]$Entry.Uninstall)
    if ($exePath) { return (-not (Test-Path -LiteralPath $exePath)) }
    $location = ([string]$Entry.InstallLocation).Trim().Trim('"')
    if ($location) { return (-not (Test-Path -LiteralPath $location)) }
    return $false                                                        # cannot verify: treat as still installed
}

function Start-EntryRemoval {
    param ($Entry)
    $script:Found++
    if ($DetectOnly) {
        Write-Log "[DetectOnly] Would remove $($Entry.Name) $($Entry.Version)$(Format-Owner $Entry)"
        return
    }
    Write-Log "Removing $($Entry.Name) $($Entry.Version)$(Format-Owner $Entry)"
    Stop-AppProcesses
    Invoke-Uninstall $Entry
    for ($i = 0; $i -lt 12; $i++) {
        if (Test-EntryRemoved $Entry) { break }
        Start-Sleep -Seconds 5
    }
    $script:Changed = $true
}

# Final check, run after leftover folders are cleaned up
function Complete-EntryRemoval {
    param ($Entry)
    if ($DetectOnly) { return }
    if (Test-EntryRemoved $Entry) {
        if (Test-Path -LiteralPath $Entry.KeyPath) {
            Remove-Item -LiteralPath $Entry.KeyPath -Recurse -Force -ErrorAction SilentlyContinue
            Write-Log "Removed orphaned uninstall key for $($Entry.Name)."
        }
        Write-Log "Removed: $($Entry.Name) $($Entry.Version)$(Format-Owner $Entry)"
    } else {
        $script:Failed++
        Write-Log "FAILED: $($Entry.Name) $($Entry.Version)$(Format-Owner $Entry) is still installed. Its uninstall key was kept so it stays detected."
    }
}

function Remove-PathIfPresent {
    param ([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return }
    if ($DetectOnly) {
        Write-Log "[DetectOnly] Would delete $Path"
        $script:Changed = $true
        return
    }
    try {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        Write-Log "Deleted $Path"
        $script:Changed = $true
    } catch {
        Write-Log "Could not delete ${Path}: $($_.Exception.Message)"
    }
}

function Remove-AppServices {
    foreach ($serviceName in $App.Services) {
        $service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
        if (-not $service) { continue }
        if ($DetectOnly) {
            Write-Log "[DetectOnly] Would remove service $serviceName"
            $script:Changed = $true
            continue
        }
        if ($service.Status -ne 'Stopped') { Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue }
        $null = & sc.exe delete $serviceName 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Log "Removed service $serviceName"
            $script:Changed = $true
        } else {
            Write-Log "Could not remove service $serviceName (sc.exe exit code $LASTEXITCODE)"
        }
    }
}

# True when a path, command line, or shortcut target points inside one of the app's folders
function Test-PointsInto {
    param ([string]$Text, [string[]]$Folders)
    if (-not $Text) { return $false }
    $expanded = [Environment]::ExpandEnvironmentVariables($Text)
    foreach ($folder in $Folders) {
        if (-not $folder) { continue }
        if ($expanded.IndexOf($folder.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return $false
}

function Remove-TasksPointingTo {
    param ([string[]]$Folders)
    if (-not $Folders) { return }
    foreach ($task in @(Get-ScheduledTask -ErrorAction SilentlyContinue)) {
        foreach ($action in @($task.Actions)) {
            if (-not (Test-PointsInto "$($action.Execute) $($action.Arguments)" $Folders)) { continue }
            $taskName = "$($task.TaskPath)$($task.TaskName)"
            if ($DetectOnly) {
                Write-Log "[DetectOnly] Would remove scheduled task $taskName"
                $script:Changed = $true
            } else {
                try {
                    Unregister-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -Confirm:$false -ErrorAction Stop
                    Write-Log "Removed scheduled task $taskName"
                    $script:Changed = $true
                } catch {
                    Write-Log "Could not remove scheduled task ${taskName}: $($_.Exception.Message)"
                }
            }
            break
        }
    }
}

function Remove-RunEntriesPointingTo {
    param ([string]$RunKey, [string[]]$Folders)
    if (-not $Folders -or -not (Test-Path -LiteralPath $RunKey)) { return }
    $values = Get-ItemProperty -LiteralPath $RunKey -ErrorAction SilentlyContinue
    if (-not $values) { return }
    foreach ($property in @($values.PSObject.Properties)) {
        if ($property.Name -in @('PSPath', 'PSParentPath', 'PSChildName', 'PSDrive', 'PSProvider')) { continue }
        if (-not (Test-PointsInto ([string]$property.Value) $Folders)) { continue }
        if ($DetectOnly) {
            Write-Log "[DetectOnly] Would remove startup entry '$($property.Name)' from $RunKey"
            $script:Changed = $true
        } else {
            Remove-ItemProperty -LiteralPath $RunKey -Name $property.Name -Force -ErrorAction SilentlyContinue
            Write-Log "Removed startup entry '$($property.Name)' from $RunKey"
            $script:Changed = $true
        }
    }
}

function Remove-ShortcutsPointingTo {
    param ([string[]]$SearchFolders, [string[]]$Folders, [switch]$Recurse)
    if (-not $Folders) { return }
    $shell = New-Object -ComObject WScript.Shell
    foreach ($searchFolder in $SearchFolders) {
        if (-not (Test-Path -LiteralPath $searchFolder)) { continue }
        foreach ($link in @(Get-ChildItem -LiteralPath $searchFolder -Filter '*.lnk' -Recurse:$Recurse -ErrorAction SilentlyContinue)) {
            $target = $shell.CreateShortcut($link.FullName).TargetPath
            if (Test-PointsInto $target $Folders) { Remove-PathIfPresent $link.FullName }
        }
    }
}

# ----------------------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------------------
$modeNote = ''
if ($DetectOnly) { $modeNote = ' (DetectOnly: no changes will be made)' }
Write-Log "=== $($App.Name) removal started on $env:COMPUTERNAME$modeNote ==="

$machineFolders = @($App.MachinePaths | Where-Object { $_ } | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_) })
$allFolders = @($machineFolders)

# 1. Machine-wide installs first, so a machine-wide installer can't put per-user copies back
$machineRoots = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
)
$machineEntries = @(Get-UninstallEntries -Roots $machineRoots -Scope 'Machine')
foreach ($entry in $machineEntries) { Start-EntryRemoval $entry }

# 2. Every user profile
foreach ($userProfile in @(Get-UserProfiles)) {
    $sid         = $userProfile.PSChildName
    $profilePath = $userProfile.ProfileImagePath
    $userName    = Get-UserName -Sid $sid -ProfilePath $profilePath
    $userFolders = @($App.UserPaths | Where-Object { $_ } | ForEach-Object { Join-Path $profilePath $_ })
    $allFolders += $userFolders
    $linkTargets = @($userFolders + $machineFolders)

    $hiveState   = Mount-UserHive -Sid $sid -ProfilePath $profilePath
    $userEntries = @()
    if ($hiveState) {
        $userRoots = @(
            "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Uninstall",
            "Registry::HKEY_USERS\$sid\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"
        )
        $userEntries = @(Get-UninstallEntries -Roots $userRoots -Scope 'User' -UserName $userName)
        foreach ($entry in $userEntries) { Start-EntryRemoval $entry }
    } else {
        Write-Log "Could not load the registry for $userName; per-user installs were not checked."
    }

    if (-not $DetectOnly -and @($userFolders | Where-Object { Test-Path -LiteralPath $_ }).Count -gt 0) { Stop-AppProcesses }
    foreach ($folder in $userFolders) { Remove-PathIfPresent $folder }

    if ($hiveState) {
        foreach ($entry in $userEntries) { Complete-EntryRemoval $entry }
        Remove-RunEntriesPointingTo -RunKey "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Run" -Folders $linkTargets
        Dismount-UserHive -Sid $sid -State $hiveState
    }

    Remove-ShortcutsPointingTo -SearchFolders @((Join-Path $profilePath 'Desktop')) -Folders $linkTargets
    Remove-ShortcutsPointingTo -SearchFolders @(
        (Join-Path $profilePath 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs'),
        (Join-Path $profilePath 'AppData\Roaming\Microsoft\Internet Explorer\Quick Launch')
    ) -Folders $linkTargets -Recurse
}

# 3. Machine-wide leftovers
if (-not $DetectOnly -and @($machineFolders | Where-Object { Test-Path -LiteralPath $_ }).Count -gt 0) { Stop-AppProcesses }
Remove-AppServices
foreach ($folder in $machineFolders) { Remove-PathIfPresent $folder }
foreach ($entry in $machineEntries) { Complete-EntryRemoval $entry }
Remove-TasksPointingTo -Folders $allFolders
foreach ($runKey in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run')) {
    Remove-RunEntriesPointingTo -RunKey $runKey -Folders $allFolders
}
Remove-ShortcutsPointingTo -SearchFolders @("$env:PUBLIC\Desktop") -Folders $allFolders
Remove-ShortcutsPointingTo -SearchFolders @("$env:ProgramData\Microsoft\Windows\Start Menu\Programs") -Folders $allFolders -Recurse

# 4. Result
Write-Log "Summary: $($script:Found) install(s) found, $($script:Failed) failed."
if ($script:Failed -gt 0) { exit 1 }
if ($script:Found -eq 0 -and -not $script:Changed) {
    Write-Log "Nothing to remove."
    exit 101
}
exit 0
