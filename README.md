# Qualys Remediation Scripts

PowerShell scripts for removing vulnerable, end-of-life, and unauthorized software from Windows endpoints. They were written for deployment through **Qualys Patch Management** as part of a vulnerability management program, but run as standalone scripts in any tool that executes PowerShell as SYSTEM (SCCM/MECM, Intune, RMM tools).

## Why these exist

Vulnerability scanners often keep flagging software after a normal uninstall or update, because they find:

- **Per-user installs** in `AppData` that a machine-wide uninstall never touches (Zoom, Chrome, Firefox, Teams classic)
- **Old version folders** left behind after a browser updates itself
- **Orphaned registry uninstall keys** that still report an old version
- **End-of-life products** (Flash Player, Shockwave, QuickTime, Office 2013/2016) with no remaining vendor patch
- **Unapproved remote access tools and browsers** that reinstall themselves through scheduled tasks and startup entries

These scripts target those leftovers so findings actually close after remediation.

## Remediation workflow

The scripts were built for this process:

1. **Scope:** use Qualys VMDR to find affected assets and rank applications by install count and risk (CVSS, CISA KEV, asset criticality).
2. **Notify:** tell affected users the application is unapproved or vulnerable, with a review window (for example, 3 days) to raise a business need.
3. **Pilot:** run the script with `-DetectOnly` on a pilot group to see exactly what it would remove.
4. **Deploy:** run the script as a Qualys Patch Management job (or through SCCM/Intune).
5. **Verify:** rescan, confirm the detection has closed, and follow up on failures from the script output and exit code.

## Scripts

### Application removal (shared removal engine)

Each of these scripts embeds the same removal engine, so every file runs on its own as a single deployment job. Only the application definition at the top of each script differs.

| Script | Removes | Notes |
|---|---|---|
| `Remove-TeamsClassic.ps1` | Classic Teams and the Teams Machine-Wide Installer | Removes the machine-wide installer first so it can't reinstall classic Teams. New Teams is not touched. |
| `Remove-ZoomOutdated.ps1` | Zoom builds below `-MinVersion` | Current builds and user data are kept. Example: `-MinVersion 6.2.0` |
| `Remove-QuickTime.ps1` | Apple QuickTime | End of life |
| `Remove-ChromeRemoteDesktop.ps1` | Chrome Remote Desktop Host and its `chromoting` service | Unapproved remote access |
| `Remove-Dameware.ps1` | Dameware Mini Remote Control (MSI) and the `DWMRCS` agent service | Also cleans agents pushed without an MSI |
| `Remove-BraveBrowser.ps1` | Brave, its updater services and tasks, and user data | Deletes Brave profiles |
| `Remove-OperaBrowser.ps1` | Opera and Opera GX, updaters, and user data | Deletes Opera profiles |
| `Remove-WaveBrowser.ps1` | Wave Browser (Wavesor) and its reinstall tasks | Potentially unwanted program |
| `Remove-ShiftBrowser.ps1` | Shift Browser and its tasks | Potentially unwanted program |
| `Remove-ShockwavePlayer.ps1` | Adobe Shockwave Player | End of life |
| `Remove-Thunderbird.ps1` | Mozilla Thunderbird | Mail profiles kept unless `-RemoveProfiles` |
| `Uninstall-LastPass.ps1` | LastPass desktop application | Extension handled separately (below) |

**How the engine works**

1. Finds matching uninstall entries machine-wide and in every user profile. Each user's registry hive is loaded, so logged-off users are covered, and only hives the script loaded are unloaded afterward.
2. Stops the app and runs the vendor's silent uninstall with a timeout (`-UninstallTimeoutSeconds`, default 600). MSI products are always run as `msiexec /x ... /qn`, never as a repair.
3. Removes leftover folders, services, and any scheduled tasks, startup (Run) entries, and shortcuts that point into the app's folders. Matching on target paths, not names, is what catches self-reinstalling software like Wave and Shift.
4. **Verifies before cleaning up:** an uninstall key is deleted only when the app is confirmed gone. A failed removal keeps its key and exits with code 1, so the scanner keeps reporting it rather than the script hiding it.

### Other removal methods

| Script | What it does |
|---|---|
| `Remove-3DViewer.ps1` | Removes the Microsoft 3D Viewer Store app for all users, plus its provisioned copy so new profiles don't get it back. |
| `Remove-LastPassExtension.ps1` | Adds LastPass to the `ExtensionInstallBlocklist` policy for Chrome, Edge, and Brave. The browsers remove the extension for every user and block reinstalls, including through sync. |

### Original scripts

| Script | What it does | Parameters |
|---|---|---|
| `Uninstall-UserApp.ps1` | Reusable per-user uninstall template. Matches name, version, and publisher regexes in every user's registry hive and verifies removal before deleting the uninstall key. | `-targetAppName`, `-versionRegex`, `-vendorRegex`, `-silentFlag` |
| `Remove-ChromeResidual.ps1` | Removes Chrome version folders older than a minimum version, from system and per-user install paths. | `-chromeMinVersion` |
| `Remove-EdgeResidual.ps1` | Removes Edge version folders older than a minimum version. | `-edgeMinVersion` |
| `Remove-ChromeUserData.ps1` | Fully removes per-user Chrome (application data, updater, crash reports, shortcuts, uninstall keys). **Destructive:** deletes user browser profiles. | none |
| `Uninstall-FirefoxUser.ps1` | Silently uninstalls per-user Firefox installs for every profile, verifies the result, and removes orphaned uninstall keys. | none |
| `Remove-FlashPlayer.ps1` | Removes Adobe Flash Player files from system and user locations, following Adobe's end-of-life removal guidance. | none |
| `Remove-EOSOffice.ps1` | Detects Office 2013/2016, downloads Microsoft's SaRA command-line tool and verifies its Microsoft signature, removes Office with `OfficeScrubScenario`, then cleans per-user Office registry keys. Skips Office 2016 cleanup when Microsoft 365 / Office 2019+ is installed, since they share the `16.0` registry key. | none |

## Usage

Run elevated, normally as SYSTEM through your deployment tool:

```powershell
# Pilot: show what would be removed, change nothing
.\Remove-WaveBrowser.ps1 -DetectOnly

# Remove Zoom builds older than 6.2.0
.\Remove-ZoomOutdated.ps1 -MinVersion "6.2.0"

# Remove Thunderbird including local mail profiles
.\Remove-Thunderbird.ps1 -RemoveProfiles

# Original template: uninstall per-user Zoom builds below 6.x
.\Uninstall-UserApp.ps1 -targetAppName "Zoom.*" -versionRegex "^[0-5]\." -silentFlag "/S"
```

### Exit codes

| Code | Meaning |
|---|---|
| `0` | Completed (with `-DetectOnly`: something was found) |
| `1` | Failed: an uninstall did not complete, or a download, signature, or policy step failed |
| `101` | Nothing to remediate |

## Design notes

- **User discovery** reads `HKLM\...\ProfileList` for each profile's SID and folder, so profile folder names (for example, `john.smith`) never need to be parsed into account names.
- **Verify, then clean up:** uninstall keys are removed only after the app is confirmed gone. Failures stay visible to the scanner.
- **Downloaded tools are signature-checked** before they run.
- **Self-contained scripts:** each removal script carries its own copy of the engine, so it can be deployed as one file.

## Silent switches to validate

Silent uninstall switches for these vendors come from vendor and community documentation and should be confirmed with `-DetectOnly` plus a pilot before broad deployment: **Opera** (`/silent`), **Wave** and **Shift** (`--force-uninstall`), **Shockwave** (`/S`), **LastPass** (registered uninstall command), and per-user **Zoom** (`Installer.exe /uninstall`). An uninstaller that waits for input is stopped after `-UninstallTimeoutSeconds` and reported as failed rather than hanging the job.

## Requirements and safety

- Windows PowerShell 5.1, 64-bit, running as SYSTEM or a local administrator
- The scripts stop running application processes without warning, so schedule them outside working hours or notify users first
- Browser removal scripts and `Remove-ChromeUserData.ps1` delete user browser data, including bookmarks and saved passwords
- Test on a pilot group before broad deployment

## Skills demonstrated

PowerShell automation · Windows registry and per-user hive handling · MSI and EXE silent uninstall · Appx package management · Browser policy management · Vulnerability remediation · Patch and software lifecycle management · Qualys Patch Management

## License

MIT. See [LICENSE](LICENSE).
