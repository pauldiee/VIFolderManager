# VIFolderManager

A PowerShell utility to export and import vCenter inventory folder structures (VM, Host, Datastore and Network folders), including which objects sit in which folder and the permissions set on each folder. Useful for backing up the folder layout, rebuilding it on a new vCenter, and putting migrated VMs back into their folders. It can also compare an export with a live datacenter (read-only) and undo an import.

| Script | Version | Purpose |
|---|---|---|
| `Invoke-VIFolderManager.ps1` | 1.9.0 | Export / import / compare / revert vCenter folder trees. Lab-tested on VCF 9.1.1 and 9.0.2, and from vCenter 8.0 U3 to 9.1.1 |
| `New-VIFolderPlacementSheet.ps1` | 0.1.1 | Turns the target placement list into an HTML page for the operator who picks destination folders in HCX (offline, no vCenter). Lab-tested with a target list from VCF 9.0.2 |
| `tests/New-VIFolderTestSet.ps1` | 1.1.1 | Builds, scrambles and removes a throwaway test set in a **lab** vCenter |
| `tests/New-VIFolderScaleSet.ps1` | 0.2.0 | Builds, scrambles and removes a large folder set (default 5000 folders, 500 permissions, optional dummy VMs) in a **lab** vCenter |

> **Status: lab-tested, used at a customer.** VIFolderManager has been lab-tested on VCF 9.1.1 and 9.0.2 management vCenters, and has been used in a customer migration. Exporting from a vCenter 8.0 U3 source into 9.1.1 has been lab-tested (folders and permissions, on a vCenter 8 without hosts, so no VM moves); a 7.x source has not. Try it in a lab first, always run an import with `-DryRun` before the real one, and check the log. Use it at your own risk; feedback and issues are welcome.

---

## Step-by-step guide

VIFolderManager is step 5 of carrying the vCenter configuration over to a new VCF 9 vCenter in a side-by-side migration, and it comes back in every migration wave. The guide on docs.hollebollevsan.nl walks through it, with the commands and a check per step:

- [Carrying over the vCenter configuration, step 5: folders and permissions](https://docs.hollebollevsan.nl/docs/30-carry-over-vcenter-configuration/#step-5-folders-and-permissions): build the folder trees and folder permissions on the target, without moving objects yet.
- [Migrating with HCX, 2. Create the Mobility Group](https://docs.hollebollevsan.nl/docs/33-migrating-with-hcx/#2-create-the-mobility-group): the destination folder per VM, and the placement sheet (`New-VIFolderPlacementSheet.ps1`) for the operator.
- [Migrating without HCX, 3. After](https://docs.hollebollevsan.nl/docs/32-migrating-without-hcx/#3-after): after a wave, an import with `-MoveObjects` puts the migrated VMs in their folders.
- [Side-by-side migration: build new, then move the workloads](https://docs.hollebollevsan.nl/docs/29-side-by-side-migration/#toolkits): the whole route, and how this toolkit fits with the others.

---

## How it works

The script connects to a vCenter, then runs one of four modes. Pass `-Mode Export|Import|Compare|Revert`, or leave it out to pick from a menu. Pass `-FolderType VM,Host,Datastore,Network` (any combination), or leave it out to pick from a menu. Every picker accepts single numbers, comma-separated lists, ranges (`2-6`), combinations (`1,3-5,8`), `all`, and `cancel` (or `exit`, `quit`, `q`). The datacenter picker and the export-file picker also filter by name: a wildcard (`*DC01*`) or `/text` for a substring narrows and renumbers the list, `reset` clears it, `list` shows everything; above 50 items the picker asks for a filter instead of printing the whole list. Every action is logged to the console and a timestamped log file. Long steps show a progress bar with "n of N: item", the percentage and the time left; it disappears when the step ends.

**Backup directory.** Without `-BackupDirectory`, an interactive run asks for it right after the mode: **Enter** keeps the default `Backups\` next to the script, **B** opens the Windows folder browser (only where a GUI is available), or type a path. Import and Compare show how many exports the folder holds (Revert: how many undo journals) and ask again when it holds none; there **F** opens the Windows file dialog to pick the file itself, and a typed path to a `.json` file is used as that file. An unattended run (`-Datacenter` on Export, `-ExportFile` on Import and Compare, `-UndoFile` on Revert) doesn't ask. Undo journals and CSV lists are never offered as exports.

**Failures stand out.** A datacenter that fails to export, a folder that can't be created, an object that can't be moved and a permission that can't be set are logged in red as `FAILED …`, with vCenter's own message. Each summary line is red when something failed, yellow when something was only skipped (an ambiguous name, a role missing on the target), green otherwise, and is followed by the list of failures. Objects that are not in the target yet don't colour the line: during a migration that's normal.

### Filtering a picker

The filter works in the datacenter picker and the export-file picker. While a filter is on, the prompt shows it, for example `Your selection (filter: /DC01, 3 shown)`.

| To | Type |
|---|---|
| Narrow the list | A wildcard (`*DC01*`) or `/text` for a substring |
| Change the filter | The new filter straight away; it searches the full list again, not within the previous filter |
| Clear the filter | `reset`, or just Enter |
| See everything in the current list | `list` |

The list is renumbered after every filter and after clearing it, so pick the number from the list shown just above the prompt. `all` takes what the filter shows. A filter that matches nothing leaves the list as it was.


### Export

1. Pick one or more datacenters and the folder types (or pass `-Datacenter`, names or wildcards, and `-FolderType`).
2. For each datacenter, one JSON file (`Folders_<datacenter>_<timestamp>.json`) is written to the backup directory. It holds, per folder type:
   - every folder path, the hidden root folder included;
   - the objects in each folder (see the table below);
   - the permissions set **directly** on each folder (principal, group or user, role name, propagate). Inherited permissions are not exported.

| Folder type | Objects recorded |
|---|---|
| VM | Virtual machines and templates |
| Host | Clusters and standalone hosts |
| Datastore | Datastores and datastore clusters (datastores inside a datastore cluster stay with the cluster) |
| Network | Distributed switches (their port groups stay with the switch) |

Top-level folders that vCenter, the Supervisor or NSX create and manage themselves are skipped, including everything below them. Pass `-IncludeSystemFolders` to export them anyway.

| Folder type | Skipped system folders |
|---|---|
| VM | `vCLS`, `Namespaces` (Supervisor: vSphere Pods, VKS nodes) |
| Network | `NSX Managed Folders`, `Virtual Private Clouds` |

### Import

1. Pick an export file (from the list, or **B** for the Windows file dialog, anywhere on disk), the target datacenter (the one with the same name is marked) and the folder types (or pass `-ExportFile`, `-Datacenter` and `-FolderType`; when a wildcard in `-ExportFile` matches several files, the newest is used and logged; a path to the file, such as `D:\migration\Folders_DC01_20261125-0930.json`, is used as is).
2. Choose whether to **move objects** and whether to **re-apply permissions** (or pass `-MoveObjects` / `-ApplyPermissions`, with `:$false` to skip the question).
3. Confirm. With `-DryRun` nothing is changed and the log shows what would happen. An import with every choice passed as a parameter (`-ExportFile`, `-Datacenter`, `-FolderType`, `-MoveObjects`, `-ApplyPermissions`) runs without this question.

What Import does, per folder type:

- **Folders:** existing folders with the same path are reused, missing ones are created. Nothing is renamed or removed.
- **Objects (optional):** an object in the target datacenter with the same type and name as in the export is moved into its exported folder. Objects that are not in the target are counted and listed in the log file only, so you can import a full export after migrating part of the VMs. If a name occurs more than once in the target, the object counts as in place when one of them already sits in the exported folder; otherwise it is skipped. VMs inside a vApp and datastores inside a datastore cluster are not moved.
- **Permissions (optional):** roles are matched by **name**. Custom roles must exist on the target first; use [VIRoleManager](https://github.com/pauldiee/VIRoleManager) to copy them. Principals must be resolvable by the target vCenter's identity sources. Permissions on the hidden root folder of a datacenter (`vm`, `host`, `datastore`, `network`) are not re-applied, because vCenter refuses that ("Operation not allowed on sub-entity"); they are listed in the log file. On VCF these are Supervisor service accounts (`wcp-*`). A permission that is already present is left alone; one for the same principal with a different role is replaced, because vCenter allows one permission per principal per object.

A real import (not `-DryRun`) also writes an **undo journal** next to the export file, `<export>_import-<datacenter>_<timestamp>.undo.json`, with what it changed: the folders it created, the objects it moved (with their original folder) and the permissions it set (with the permission that principal had there before, if any). It is written after each folder type, and also when the run stops on an unexpected error. An import that changed nothing writes none. See Revert.

There is deliberately **no Delete mode**: destroying a vSphere folder also destroys everything inside it, VMs included. Revert only removes folders the import created, and only when they are empty.

### Compare

Read-only: what differs between an export and a datacenter right now? Typical moments are after a migration wave (did every VM land in its folder?) and before an import (what would it change?).

1. Pick an export file, the datacenter to compare with and the folder types, the same way as for Import (or pass `-ExportFile`, `-Datacenter` and `-FolderType`; then nothing is asked).
2. Per folder type the console shows one line with the counts; every difference is in the log file, and `-Csv` writes them to `<export>_compare-<datacenter>_<timestamp>.csv` next to the export.

| Category | Meaning |
|---|---|
| `FolderMissing` | In the export, not in the datacenter |
| `FolderExtra` | In the datacenter, not in the export (system folders are left out, as on Export; `-IncludeSystemFolders` takes them along) |
| `ObjectElsewhere` | The object exists, but in another folder than in the export (`Target` names where) |
| `ObjectNotFound` | No object with that type and name in the datacenter (normal for VMs not migrated yet) |
| `PermissionMissing` | A permission on the folder in the export is not on the target |
| `PermissionExtra` | The target folder has a permission for a principal the export doesn't have there |
| `PermissionDiffers` | Same principal, other role or propagation |

Matching works as in Import: folders by path, objects by type and name; the IDs in the export are shown, not used, because they differ on another vCenter. Permissions on the hidden root folders are not compared (Import can't set them either). The CSV columns are `Category`, `FolderType`, `Path`, `ObjectType`, `Name`, `Export`, `Target`. The run ends with exit code **3** when there are differences, 0 when there are none.

### Revert

Undoes an import from its undo journal. Only imports made with 1.9.0 or later have one.

1. Pick the journal (newest first; or pass `-UndoFile`, a name or wildcard in the backup directory, or a path). The journal only works on the vCenter and datacenter it was written for; the script checks that.
2. Confirm. With `-DryRun` nothing is changed and the log shows what would happen. With `-UndoFile` the revert runs without the question.

Revert works in this order:

1. **Permissions:** a permission the import added is removed; where it replaced one, the old one is put back. A permission that was changed after the import is left alone and reported.
2. **Objects:** moved back to their original folder, but only when they still sit in the folder the import put them in. An object moved again since is left where it is and reported.
3. **Folders:** the folders the import created are removed, deepest first, **only when empty**. A folder with anything in it (a VM, a host, a subfolder that stays) is always kept and reported. The script checks right before each removal.

Summary lines and exit codes are as for Import. After a real revert the journal gets a `RevertedAt` time; a second revert of the same journal warns and only does what is still left.

### Placement lists and the HCX destination folder

From 1.5.0 the export holds the vCenter ID of every folder and object (`Id`, for example `group-v4` and `vm-17`), and every object the ID of its folder (`FolderId`). Import still matches by type and name, so these IDs change nothing there; older exports without IDs import as before.

Add `-Csv` to get the same as a list you can open in Excel:

| Mode | File | One row per object |
|---|---|---|
| Export | `Folders_<datacenter>_<timestamp>_placement.csv` | `FolderType`, `Path`, `FolderId`, `ObjectType`, `Name`, `Id` (source vCenter) |
| Import | `<export>_target-<datacenter>.csv` | `FolderType`, `ObjectType`, `Name`, `SourceId`, `Path`, `TargetFolderId` (**target** vCenter), `Note` |

The import list is the one for an HCX migration: it tells you per VM which folder it belongs in on the new vCenter, and that folder's ID there. Run the import **before** the wave with `-MoveObjects:$false`, so the folders exist on the target and have an ID; in a dry run, folders that don't exist yet are listed with *"created on a real run"* and no ID.

```powershell
.\Invoke-VIFolderManager.ps1 -vCenterServer vc02.vcf.lab -Mode Import -FolderType VM -MoveObjects:$false -ApplyPermissions:$false -Csv
```

In HCX, pick that folder as the destination folder of the VM in the Mobility Group. With HCX PowerCLI, `New-HCXMigration -Folder` takes an HCX folder container: `Get-HCXContainer -Type Folder -Site <destination>` lists them by name (two folders with the same name are ambiguous), and `Get-HCXContainer -Uid` picks one by its HCX ID. Whether that HCX ID equals the vCenter folder ID in `TargetFolderId` is **not verified** yet; compare them once with `Get-HCXContainer -Type Folder -Site <destination> | Select-Object Name, Uid` before you script on it.

After the wave, the same import with `-MoveObjects` puts any VM that landed elsewhere into its folder.

#### Placement sheet for the HCX operator

When the operator picks the destination folder per VM by hand, a CSV next to the HCX screen is awkward. `New-VIFolderPlacementSheet.ps1` turns the target list into one HTML page (`<list>_sheet.html`, next to the list) that opens offline in any browser:

- **Header:** the target datacenter, the time the list was written (so the operator sees how fresh it is), the three views and a light/dark switch (it follows the system until you use it). The header stays in view while you scroll.
- **Search** on VM or folder name; it filters every view.
- **Per folder:** one bar per destination folder with its path below the target datacenter (`Prod › Web`, the folder itself in bold), its VM count and its folder ID on the target, and its VMs underneath. Click a bar to fold it; **Collapse all** / **Expand all** does them all, and a list of more than 30 folders starts folded. A VM name that occurs more than once is marked red. One mobility group per destination folder keeps the picking simple.
- **Per VM:** every VM A-Z with its destination folder and folder ID.
- **Attention:** folders without an ID on the target (not created yet, or the list came from a dry run), folder names that occur in more than one path, VM names that occur more than once, and VMs in the datacenter root.
- **Print / PDF** prints every view, with folded folders opened, on a white background.

The page uses the same ITQ house style as the [VIExportViewer](https://github.com/pauldiee/VIExportViewer) report and loads nothing from the internet.

```powershell
# On the target vCenter, right before the operator starts: create the folders and write the target list
.\Invoke-VIFolderManager.ps1 -vCenterServer vc02.vcf.lab -Mode Import -FolderType VM -MoveObjects:$false -ApplyPermissions:$false -Csv
# Turn the newest target list in Backups\ into the page (or pass -Path <list>)
.\New-VIFolderPlacementSheet.ps1
```

It shows VM folders only by default; `-FolderType` adds other types. It needs PowerShell 5.1 or 7 and no PowerCLI. The page holds VM and folder names: keep it where you keep the export.

## Requirements

| Requirement | Notes |
|---|---|
| PowerShell 7.4+ | VCF.PowerCLI 9.x needs PowerShell 7 ([KB 409981](https://knowledge.broadcom.com/external/article/409981)); Windows ships 5.1, so start the script from `pwsh` |
| VCF.PowerCLI 9.0+ or VMware.PowerCLI 13+ | `Install-Module -Name VCF.PowerCLI -Scope CurrentUser` |
| Network access | HTTPS to vCenter Server |
| Privileges | Export and Compare: read access to the inventory and its permissions. Import: create folders, move the objects, and modify permissions. Revert: the same, plus delete folders |

Setting up PowerShell 7 and VCF.PowerCLI on a jump host, with or without internet access, and keeping one PowerCLI version per host: [Jump Host: PowerShell 7 and VCF PowerCLI](https://vcf-planning.hollebollevsan.nl/docs/42-jump-host-powershell/).

## Usage

```powershell
# Fully interactive: asks for the vCenter (saved ones as numbers), then the mode
.\Invoke-VIFolderManager.ps1

# Fully interactive, for one vCenter
.\Invoke-VIFolderManager.ps1 -vCenterServer vc01.vcf.lab

# Export the VM and Host folder trees
.\Invoke-VIFolderManager.ps1 -vCenterServer vc01.vcf.lab -Mode Export -FolderType VM,Host

# Preview an import on another vCenter, including moves and permissions
.\Invoke-VIFolderManager.ps1 -vCenterServer vc02.vcf.lab -Mode Import -MoveObjects -ApplyPermissions -DryRun

# Recreate the folders only
.\Invoke-VIFolderManager.ps1 -vCenterServer vc02.vcf.lab -Mode Import -MoveObjects:$false -ApplyPermissions:$false

# Import an export straight from its path (no backup directory, no file list)
.\Invoke-VIFolderManager.ps1 -vCenterServer vc02.vcf.lab -Mode Import -ExportFile 'D:\migration\Folders_DC01_20261125-0930.json' -DryRun

# Unattended export of every datacenter whose name starts with DC
.\Invoke-VIFolderManager.ps1 -vCenterServer vc01.vcf.lab -Mode Export -Datacenter 'DC*' -FolderType VM,Host,Datastore,Network -BackupDirectory D:\migration\folders

# Unattended import after a migration wave: newest export of DC01, move the VMs, no permissions
.\Invoke-VIFolderManager.ps1 -vCenterServer vc02.vcf.lab -Mode Import -ExportFile 'Folders_DC01_*' -Datacenter DC01 -FolderType VM -MoveObjects -ApplyPermissions:$false -BackupDirectory D:\migration\folders

# After that wave: what still differs? Read-only, delta list as CSV, exit code 3 with differences
.\Invoke-VIFolderManager.ps1 -vCenterServer vc02.vcf.lab -Mode Compare -ExportFile 'Folders_DC01_*' -Datacenter DC01 -FolderType VM -Csv -BackupDirectory D:\migration\folders

# Undo an import: preview first, then for real
.\Invoke-VIFolderManager.ps1 -vCenterServer vc02.vcf.lab -Mode Revert -DryRun
.\Invoke-VIFolderManager.ps1 -vCenterServer vc02.vcf.lab -Mode Revert -UndoFile 'Folders_DC01_*_import-DC01_*.undo.json'
```

From a scheduled task or another script, start it with `pwsh -Command` rather than `pwsh -File`: with `-File`, `-FolderType VM,Host` arrives as one string and is refused.

### Exit codes

| Code | Meaning |
|---|---|
| 0 | Finished without failures (skips are allowed) |
| 1 | Something failed: see the red `FAILED` lines and the summary, or the script could not start (PowerCLI, connection, unknown datacenter, no matching export file) |
| 2 | Stopped because a prompt needed console input in an unattended run; the message names the parameters to pass. Save the credential first with one interactive run |
| 3 | Compare: the export and the datacenter differ (1.9.0). A failure still gives 1 |

## Parameters

| Parameter | Description |
|---|---|
| `-vCenterServer` | FQDN or IP of the vCenter Server. Left out: the script asks for it and lists the vCenters with a saved credential as numbers (1.8.0) |
| `-Mode` | `Export`, `Import`, `Compare` or `Revert` (the last two from 1.9.0); menu when omitted |
| `-IncludeSystemFolders` | Export: also export the system folders listed above. Compare: also compare them |
| `-Csv` | Export: placement list with folder and object IDs. Import: target placement list with the folder ID on the target vCenter (see Placement lists). Compare: the list of differences |
| `-FolderType` | `VM`, `Host`, `Datastore`, `Network` (one or more); menu when omitted |
| `-BackupDirectory` | Where JSON files are written and read. Default: `Backups\` next to the script. Asked after the mode when omitted (Enter, B for the folder browser, or a path; on Import also F for the file dialog or a path to a `.json` file), except in an unattended run |
| `-Datacenter` | Export: datacenter names or wildcards instead of the picker. Import and Compare: the exact target datacenter. An unknown name stops the script with the list |
| `-ExportFile` | Import and Compare: export file name or wildcard (`.json` optional) instead of the picker; the newest match wins. A path to the file (anything with `\` or `/`) is used as is, wherever it sits |
| `-UndoFile` | Revert: undo journal name or wildcard instead of the picker (the newest match wins), or a path; runs without the Proceed question (1.9.0) |
| `-LogDirectory` | Default: `Logs\` next to the script |
| `-MoveObjects` | Import: move same-named objects into their folder; asked when omitted |
| `-ApplyPermissions` | Import: re-apply folder permissions; asked when omitted |
| `-Report` | Export: also write an HTML report next to the JSON (see Visual report) |
| `-DryRun` | Import and Revert: show what would change, change nothing. A dry-run import writes no undo journal |
| `-CredentialPath` | Default: `<vCenterServer>.cred` next to the script |
| `-ResetCredentials` | Prompt for new credentials |
| `-SkipCertificateValidation` | Accept a certificate this machine does not trust (lab use). Without it the script asks whether to go on without the check for this run; an unattended run stops with exit code 2 (before W38 such a vCenter was connected silently) (1.8.0) |

## Visual report

Add `-Report` to an export to get an HTML file next to the JSON (same name, `.html`). It shows what the export holds: the folder tree per folder type, which objects sit in which folder, and the permissions on each folder. It's the [VI Export Viewer](https://github.com/pauldiee/VIExportViewer) (`report/viewer.html`) with the export embedded: one file that opens offline in any browser, loads nothing from the internet and uploads nothing. **Print / PDF** gives a clean printout for the migration file. The look follows the ITQ house style, without logos.

Drop a second export on the open report (for example the same export from the target vCenter) and switch to **Compare**: every item is marked as missing on the target, different, only on the target, or the same. The older export is the source; **Swap** turns it round.

The report holds the full export, names included. Keep it where you keep the export files; `Backups/` is git-ignored.

## Testing in a lab

`tests/New-VIFolderTestSet.ps1` builds a test set in a **lab** vCenter (`-Mode Create`): a `VIFM-Test` folder tree in all four folder types, tiny dummy VMs and a template (no disk, no NIC, never powered on), a same-named VM pair in two folders, optionally an empty second datacenter (`-WithSecondDatacenter`) and test permissions (`-TestPrincipal`, a dedicated SSO test user you create first). `-Mode Scramble` moves the VMs out and removes folders and permissions, so an Import has something to restore; `-Mode Remove` cleans up. It only touches objects it created (marker note, `VIFM-` names).

Suggested run: Create, Export, Scramble, Compare (differences, exit code 3), Import `-DryRun`, Import, Import again (everything should be "already present"), Compare (no differences, exit code 0), Revert `-DryRun`, Revert, Remove.

`tests/New-VIFolderScaleSet.ps1` builds a large set for scale tests: a `VIFM-S` tree in all four folder types (default 5000 folders, up to six levels, names that repeat across branches), 500 folder permissions for `-TestPrincipal` with the built-in ReadOnly role, and with `-WithTargetDatacenter` an empty datacenter `VIFM-S-DC2` to import into. `-VMCount` adds that many dummy VMs (no disk, no NIC, never powered on) spread over the VM tree, and `-Mode Scramble` moves them to the root VM folder, so an import with `-MoveObjects` can be tested at scale. `-Mode Remove` deletes the VMs first, then the trees. Test cases and measured durations are in `tests/TESTPLAN.md`.

Scale (VCF 9.1.1, 2026-11-19, 5000 folders and 500 permissions): export 3 s, import `-DryRun` 6 s, a real import into an empty datacenter 4:46 (5008 folders and 500 permissions, identical to the source).

On a vCenter without hosts, `-FoldersOnly` builds the folders and permissions without the dummy VMs. The tree also has a second `Web` under `Test` (same name as `Prod\Web`) and a folder with non-ASCII characters (`Café Ø ü`).

Lab findings (vCenter 8.0.3 build 25600417 to 9.1.1 build 25784172, 2026-11-16, clean `pwsh -NoProfile`, `-FoldersOnly`, import into an empty datacenter):

- 20 of 20 folders, including nesting, the two `Web` folders, `Spaces & Specials (1)` and `Café Ø ü`.
- With `-ApplyPermissions`: 3 of 3 permissions for the SSO test user, with the same role and propagation as the source (the role existed on the target).
- vCenter 9.1.1 creates a `Virtual Private Clouds` network folder in every new datacenter; it's on the system-folder list, so an export from 9.1.1 skips it.

Lab findings (Holodeck, VCF 9.1.1 and 9.0.2, 2026-11-12):

- Use a dedicated test user for `-TestPrincipal`, never a group your admin account is in: a permission set directly on a folder overrides inherited ones for that principal.
- On VCF 9.1.1 a custom role gets an extra permission on the vCenter root for a principal `VSPHERE.LOCAL\vcf_reserved_<n>`, so `-Mode Remove` may report the test role as still in use. The script leaves that permission alone. Deleting the role yourself does work (lab-verified 2026-11-19, see VIRoleManager's README): the vSphere Client's *Delete role* with *remove permissions*, or `RemoveAuthorizationRole(<roleId>, $false)`, removes the role together with its own `vcf_reserved_<roleId>` permission.
- `VMware.vSphere.SsoAdmin` 1.4.0 could not connect from PowerShell 7.6 with VCF.PowerCLI 9.1.1 installed (missing `VMware.System.Private.ServiceModel` type), so the test user was created in the vSphere Client.

## Credentials

Saved with `Export-Clixml` as `<vCenterServer>.cred` next to the script. On Windows the password is DPAPI-encrypted for the current user; on Linux and macOS it is **not** encrypted. `*.cred` files are git-ignored.

## Author

Paul van Dieen – [hollebollevsan.nl](https://www.hollebollevsan.nl)

## License

MIT, see [LICENSE](LICENSE). Copyright (c) 2026 Paul van Dieen.
