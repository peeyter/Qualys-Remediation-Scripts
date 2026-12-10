# Qualys Remediation Scripts

PowerShell scripts for removing vulnerable, end-of-life, and unauthorized software from Windows endpoints. They were written for deployment through **Qualys Patch Management** as part of a vulnerability management program, but run as standalone scripts in any tool that executes PowerShell as SYSTEM (SCCM/MECM, Intune, RMM tools).

## Why these exist

Vulnerability scanners often keep flagging software after a normal uninstall or update, because they find:

- **Per-user installs** in `AppData` that a machine-wide uninstall never touches (Zoom, Chrome, Firefox)
- **Old version folders** left behind after a browser updates itself
- **Orphaned registry uninstall keys** that still report an old version
- **End-of-life products** (Flash Player, Office 2013/2016) with no remaining vendor patch

These scripts target those leftovers so findings actually close after remediation.

## Remediation workflow

The scripts were built for this process:

1. **Scope:** use Qualys VMDR to find affected assets and rank applications by install count and risk (CVSS, CISA KEV, asset criticality).
2. **Notify:** tell affected users the application is unapproved or vulnerable, with a review window (for example, 3 days) to raise a business need.
3. **Deploy:** run the matching script as a Qualys Patch Management job (or through SCCM/Intune).
4. **Verify:** rescan, confirm the detection has closed, and follow up on any failures from the script output.

## Scripts

| Script | What it does | Parameters |
|---|---|---|
| `Uninstall-UserApp.ps1` | Reusable template. Loads every user's registry hive, finds per-user installs matching name, version, and publisher regexes, stops the process, and runs a silent uninstall. It verifies the removal before deleting the uninstall key, so a failed uninstall stays visible to scanners. | `-targetAppName`, `-versionRegex`, `-vendorRegex`, `-silentFlag` |
| `Remove-ChromeResidual.ps1` | Removes Chrome version folders older than a minimum version, from system and per-user install paths. | `-chromeMinVersion` |
| `Remove-EdgeResidual.ps1` | Removes Edge version folders older than a minimum version. | `-edgeMinVersion` |
| `Remove-ChromeUserData.ps1` | Fully removes per-user Chrome (application data, updater, crash reports, shortcuts, uninstall keys). **Destructive:** deletes user browser profiles. | none |
| `Uninstall-FirefoxUser.ps1` | Silently uninstalls per-user Firefox installs for every profile, verifies the result, and removes orphaned uninstall keys. | none |
| `Remove-FlashPlayer.ps1` | Removes Adobe Flash Player files from system and user locations, following Adobe's end-of-life removal guidance. | none |
| `Remove-EOSOffice.ps1` | Detects Office 2013/2016, downloads Microsoft's SaRA command-line tool and verifies its Microsoft signature, removes Office with `OfficeScrubScenario`, then cleans per-user Office registry keys. Skips Office 2016 cleanup when Microsoft 365 / Office 2019+ is installed, since they share the `16.0` registry key. | none |

## Usage

Run elevated, normally as SYSTEM through your deployment tool:

```powershell
# Uninstall per-user Zoom builds below 6.x (use the silent flag your installer expects)
.\Uninstall-UserApp.ps1 -targetAppName "Zoom.*" -versionRegex "^[0-5]\." -silentFlag "/S"

# Remove Chrome builds older than a patched version
.\Remove-ChromeResidual.ps1 -chromeMinVersion "138.0.7204.183"
```

### Exit codes

| Code | Meaning |
|---|---|
| `0` | Completed |
| `1` | Failed: an uninstall did not complete, or the SaRA download or signature check failed |
| `101` | Nothing to remediate: no version below the minimum was found (Chrome/Edge residual scripts) |

## Design notes

- **User discovery** reads `HKLM\...\ProfileList` for each profile's SID and folder, so profile folder names (for example, `john.smith`) never need to be parsed into account names.
- **Verify, then clean up:** uninstall keys are removed only after the app is confirmed gone (the uninstaller removed its key, or the install folder and uninstaller are no longer on disk). A failed uninstall keeps its key, so the scanner keeps reporting it instead of the script hiding it.
- **Downloaded tools are signature-checked** before they run.

## Requirements and safety

- Windows PowerShell 5.1 or later, running as SYSTEM or a local administrator
- The scripts stop running application processes without warning, so schedule them outside working hours or notify users first
- `Remove-ChromeUserData.ps1` deletes user browser data, including bookmarks and saved passwords
- Test on a pilot group before broad deployment

## Skills demonstrated

PowerShell automation · Windows registry and per-user hive handling · Vulnerability remediation · Patch and software lifecycle management · Qualys Patch Management · Enterprise deployment practices

## License

MIT. See [LICENSE](LICENSE).
