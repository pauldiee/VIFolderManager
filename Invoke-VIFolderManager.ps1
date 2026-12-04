#Requires -Version 7.4

<#
.SYNOPSIS
    Export, import, compare and revert vCenter inventory folder structures
    (VM, Host, Datastore and Network folders) interactively.

.DESCRIPTION
    Connects to a vCenter Server and presents interactive menus to select the
    datacenter(s) and folder types to act on. Supports two modes:

        Export  - Write the folder tree of the selected folder types to a JSON
                  file per datacenter: every folder path, which objects sit in
                  which folder (VMs and templates, clusters and standalone
                  hosts, datastores and datastore clusters, distributed
                  switches), and the permissions set directly on each folder.
        Import  - Recreate the folder tree from a JSON file in a chosen
                  datacenter (existing folders are reused, missing ones are
                  created). Optionally moves objects that exist in the target
                  datacenter under the same name into their exported folder,
                  and re-applies the folder permissions. A real import writes an
                  undo journal next to the export file.
        Compare - Read-only: compare an export with a live datacenter and list
                  per folder type the folders missing or extra on the target,
                  objects in another folder or not found, and folder
                  permissions missing, extra or different. Exit code 3 when
                  there are differences.
        Revert  - Undo an import from its undo journal: remove the
                  permissions it added and put back the ones it replaced,
                  move objects back to their original folder (only when they
                  still sit where the import put them), and remove the folders
                  it created when they are empty, deepest first.

    Typical uses: back up the folder layout before changes, rebuild it on a
    new vCenter, and put migrated VMs back into their folders afterwards.

    There is deliberately no Delete mode: destroying a vSphere folder also
    destroys everything inside it, VMs included. Revert only removes folders
    that the import itself created, and only when they are empty.

    All activity is written to both the console and a timestamped log file.
    Use -DryRun to see what Import or Revert would change without changing
    anything.

    Credentials are saved as <hostname>.cred next to the script using
    Export-Clixml (DPAPI-protected on Windows, tied to the current user; NOT
    encrypted on Linux/macOS).

.PARAMETER vCenterServer
    FQDN or IP of the vCenter Server. If omitted, the script asks for it and
    lists the vCenters with a saved credential (<host>.cred next to the
    script) as numbers.

.PARAMETER Mode
    The operation to perform: Export, Import, Compare or Revert.
    If omitted, an interactive menu is shown.

.PARAMETER FolderType
    One or more folder types to act on: VM, Host, Datastore, Network.
    If omitted, an interactive picker is shown.

.PARAMETER BackupDirectory
    Directory used to store exported JSON files (Export mode) or read them
    from (Import mode). Defaults to a "Backups" subfolder next to the script.
    Without this parameter an interactive run asks for the directory after
    the mode: Enter keeps the default, B opens the Windows folder browser,
    or type a path. Import shows how many exports the folder holds; there,
    F opens the Windows file dialog to pick the export file itself, and a
    typed path to a .json file is used as the export file. No
    prompt in an unattended run (-Datacenter on Export, -ExportFile on
    Import).

.PARAMETER Datacenter
    Export mode: one or more datacenter names or wildcards to export,
    instead of the datacenter picker. Import mode: the exact name of the
    datacenter to import into, instead of the picker. An unknown name stops
    the script with the list of datacenters.

.PARAMETER ExportFile
    Import mode: the export file to import (a name or wildcard, with or
    without .json) instead of the file picker. When a wildcard matches
    several files, the newest is used and logged. A full or relative path
    to a file (anything with a \ or /) is used as is, wherever the file
    sits; -BackupDirectory is then not needed. In the interactive file list
    B opens the Windows file dialog instead. Together with -Datacenter,
    -FolderType, -MoveObjects and -ApplyPermissions (use -MoveObjects:$false
    to say no) an Import runs unattended, without the Proceed question
    (saved credential required); without console input every prompt stops
    the script with a clear message and exit code 2.
    Compare mode: the export to compare, the same way.

.PARAMETER UndoFile
    Revert mode: the undo journal to revert (a name or wildcard in the
    backup directory, or a path), instead of the journal list. Import writes
    it next to the export file as
    <export>_import-<datacenter>_<timestamp>.undo.json. With -UndoFile the
    revert runs without the Proceed question.

.PARAMETER LogDirectory
    Directory to write log files to. Defaults to a "Logs" subfolder next to
    the script.

.PARAMETER Csv
    Export mode: also write a placement list next to each JSON file,
    Folders_<datacenter>_<timestamp>_placement.csv, one row per object:
    FolderType, Path, FolderId, ObjectType, Name, Id (vCenter IDs such as
    group-v4 and vm-17; the JSON holds the same IDs).
    Import mode: write a target placement list next to the export file,
    <export>_target-<datacenter>.csv, one row per exported object with its
    folder path and the ID of that folder on THIS vCenter (TargetFolderId).
    Run the import before the migration (with -MoveObjects:$false) and the
    list tells HCX which destination folder each VM goes to.
    Compare mode: write the differences next to the export file,
    <export>_compare-<datacenter>_<timestamp>.csv: Category, FolderType,
    Path, ObjectType, Name, Export, Target.

.PARAMETER IncludeSystemFolders
    Export mode: also export the top-level folders that vCenter, the
    Supervisor and NSX manage themselves (VM: vCLS, Namespaces; Network:
    NSX Managed Folders, Virtual Private Clouds). Skipped by default.

.PARAMETER MoveObjects
    Import mode: move objects that exist in the target datacenter into their
    exported folder. If not specified, Import asks.

.PARAMETER ApplyPermissions
    Import mode: re-apply the permissions that were set directly on each
    folder. Roles are matched by name, so custom roles must exist on the
    target first (see VIRoleManager). If not specified, Import asks.

.PARAMETER DryRun
    Import and Revert mode: log what would be created, moved, applied or
    removed without changing anything. A dry run writes no undo journal.

.PARAMETER Report
    Export mode: also write an HTML report next to each JSON file (same
    name, .html) that shows the folder trees, objects and permissions. It's
    the VI Export Viewer from report\viewer.html with the export embedded:
    one file, opens offline in any browser, can be printed to PDF. Drop a
    second export on it to compare source and target.

.PARAMETER CredentialPath
    Path to the saved credential file. Defaults to <vCenterServer>.cred
    next to the script.

.PARAMETER ResetCredentials
    Force a new credential prompt even if a saved credential file exists.

.PARAMETER SkipCertificateValidation
    Skip TLS certificate validation. For lab use with self-signed certificates.
    Without it, a vCenter whose certificate this machine doesn't trust is not
    connected silently any more: the script asks whether to go on without
    the check for this run (an unattended run stops with exit code 2).

.EXAMPLE
    # Interactive - pick the mode from a menu
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc01.lab.local

.EXAMPLE
    # Export the VM and Host folder trees
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc01.lab.local -Mode Export -FolderType VM,Host

.EXAMPLE
    # Preview an import on another vCenter, including VM moves and permissions
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc02.lab.local -Mode Import -MoveObjects -ApplyPermissions -DryRun

.EXAMPLE
    # Recreate only the folders, no moves, no permissions
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc02.lab.local -Mode Import -MoveObjects:$false -ApplyPermissions:$false

.EXAMPLE
    # Interactive: after the mode, press B to pick the backup folder in a dialog
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc02.lab.local -Mode Import

.EXAMPLE
    # Import an export straight from its path (no backup directory, no file list)
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc02.lab.local -Mode Import -ExportFile 'D:\Migration\Folders_DC01_20261125-0930.json' -DryRun

.EXAMPLE
    # Unattended export of every datacenter whose name starts with DC
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc01.lab.local -Mode Export -Datacenter 'DC*' -FolderType VM,Host,Datastore,Network

.EXAMPLE
    # Unattended import after a migration wave: newest export of DC01, move VMs, no permissions
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc02.lab.local -Mode Import -ExportFile 'Folders_DC01_*' -Datacenter DC01 -FolderType VM -MoveObjects -ApplyPermissions:$false

.EXAMPLE
    # Before an HCX wave: recreate the folders on the target, no moves, and list
    # per VM the destination folder and its ID on the target vCenter
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc02.lab.local -Mode Import -FolderType VM -MoveObjects:$false -ApplyPermissions:$false -Csv

.EXAMPLE
    # After a migration wave: what differs between the export and the target? (read-only)
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc02.lab.local -Mode Compare -ExportFile 'Folders_DC01_*' -Datacenter DC01 -FolderType VM -Csv

.EXAMPLE
    # Preview, then undo an import from its undo journal
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc02.lab.local -Mode Revert -DryRun
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc02.lab.local -Mode Revert -UndoFile 'Folders_DC01_*_import-DC01_*.undo.json'

.EXAMPLE
    # Export with an HTML report to check what went into the file
    .\Invoke-VIFolderManager.ps1 -vCenterServer vc01.lab.local -Mode Export -FolderType VM,Host,Datastore,Network -Report

.NOTES
    Script   : Invoke-VIFolderManager.ps1
    Version  : 1.9.0
    Author   : Paul van Dieen
    Blog     : https://www.hollebollevsan.nl
    Requires : PowerShell 7.4+, VCF.PowerCLI 9.0+ (or VMware.PowerCLI 13+)
    Tested   : VCF 9.1.1 and VCF 9.0.2 management vCenters (Holodeck lab,
               2026-11-12), incl. import across the two vCenters. Scale,
               2026-11-19 on 9.1.1: 5000 folders, 500 permissions
               (tests/New-VIFolderScaleSet.ps1, tests/TESTPLAN.md)
    Exit     : 0 = done, 1 = failures, 2 = no console input for a prompt,
               3 = Compare found differences
#>

<# CHANGELOG
    v1.9.0  2026-12-04  Paul van Dieen
        - Revert (#22): every real import writes an undo journal next to
          the export, <export>_import-<datacenter>_<timestamp>.undo.json,
          with the folders it created, the objects it moved (with their
          original folder) and the permissions it set (with the one it
          replaced). New mode Revert (-UndoFile, -DryRun, Proceed question)
          undoes that in reverse: permissions back, objects back to their
          original folder when they still sit where the import put them,
          created folders removed only when empty, deepest first (decided
          2026-11-25). A folder with content always stays
        - Compare (#23): new read-only mode. Per folder type: folders
          missing or extra on the target, objects in another folder or not
          found, folder permissions missing, extra or with another role or
          propagate. Console summary, details in the log, -Csv for a delta
          list; exit code 3 when there are differences
        - Undo journals (*.undo.json) and compare lists are not offered as
          exports in the Import and Compare file lists

    v1.8.0  2026-11-27  Paul van Dieen
    v1.8.0  2026-11-27  Paul van Dieen
        - Start without -vCenterServer (W38, as nsx-segment-migration and
          VITagManager 1.5.0): the script asks for the vCenter and lists the
          ones with a saved credential (<host>.cred next to the script) as
          numbers; 'q' quits
        - Untrusted vCenter certificate (#9, W20): no longer accepted
          silently (PowerCLI's Warn). Without -SkipCertificateValidation the
          connection fails on it and the script asks whether to go on without
          the check for this run; an unattended run stops with exit code 2
        - An unexpected error ends the run with one red [ERROR] line (also in
          the log) and exit code 1, instead of PowerShell's error record

    v1.7.0  2026-11-25  Paul van Dieen
        - Import: pick the export file directly (#21). At the backup
          directory question F opens the Windows file dialog, and a typed
          path to a .json file is used as the export file; in the file list
          B opens the file dialog. -ExportFile also takes a path to the file
          (anything with a \ or /), wherever it sits. The log names the full
          path; -Csv writes the target list next to the chosen file

    v1.6.0  2026-11-19  Paul van Dieen
        - -Report: an HTML report next to the export (VI Export Viewer 0.2.0
          with the export embedded, report\viewer.html): overview, compare
          with a second export, print to PDF. ITQ house style without
          logos, works offline. Every '<' in the export is escaped, so no
          name can end the embedded block (the 2026-11-16 draft of this
          feature had a no-op escape and was never released)

    v1.5.1  2026-11-19  Paul van Dieen
        - Scale (#16), measured on VCF 9.1.1 with 5000 folders and 500
          permissions: export from 2:11 to 3 s, import -DryRun from 29 to
          6 s, real import into an empty datacenter from 7:01 to 4:46.
          Exports identical to 1.5.0.
        - Folder permissions are read with one RetrieveAllPermissions call
          instead of one call per folder (export and import). That call
          leaves out the datacenter's hidden root folders (vm, host,
          datastore, network; the Supervisor's wcp-* permissions sit
          there), so those four are still read per folder. When the call
          fails, every folder is read per folder as before.
        - The log file is written through one open writer, flushed per
          line, instead of Add-Content per line (2.5 ms each)
        - Import fetches each parent folder once when it creates folders
        - Log lines per folder type with the folder counts (some consoles
          show no progress bar)

    v1.5.0  2026-11-18  Paul van Dieen
        - IDs in the export (#14): every folder and object gets its vCenter
          ID (Id, for example group-v4 and vm-17), and every object the ID of
          its folder (FolderId). Import still matches by type and name;
          older exports without IDs import as before
        - New -Csv. Export: a placement list next to the JSON,
          Folders_<datacenter>_<timestamp>_placement.csv, one row per object
          (FolderType, Path, FolderId, ObjectType, Name, Id). Import: a
          target placement list, <export>_target-<datacenter>.csv, with per
          exported object the folder path and the ID of that folder on the
          target vCenter (TargetFolderId), for example to pick the
          destination folder in HCX. Run it before the migration with
          -MoveObjects:$false; in a dry run, folders that don't exist yet
          have no ID

    v1.4.0  2026-11-18  Paul van Dieen
        - Progress bar during long steps (#12): "n of N: item", the
          percentage and the time left, in the export while it reads each
          folder and its permissions (per datacenter and folder type), and
          the import while it creates folders, moves objects and sets
          permissions. Updated at most every 250 ms; the bar disappears when
          the step ends. The log file is unchanged

    v1.3.0  2026-11-18  Paul van Dieen
        - On par with VDSPortGroupManager 1.6.1 (#10)
        - Pick the backup directory interactively: without -BackupDirectory,
          Export and Import ask for it after the mode. Enter keeps the
          default Backups folder, B opens the Windows folder browser (only
          where a GUI is available), or type a path. Import shows how many
          exports the folder holds and asks again when it holds none.
        - Failures stand out: a datacenter that fails to export, a folder
          that can't be created, an object that can't be moved and a
          permission that can't be set are logged as an ERROR (red)
          starting with FAILED, with the vCenter message without the
          PowerShell wrapper. Summaries are red with failures, yellow with
          only skips, green otherwise, and list every failure. A run with
          failures ends with exit code 1 (was always 0).
        - A permission whose role doesn't exist on the target is a skip
          (yellow), counted apart from permissions that failed
        - New -Datacenter (Export: names or wildcards; Import: the target)
          and -ExportFile (Import: name or wildcard, newest match wins), so
          Export and Import can run unattended; a fully parameterised
          Import skips the Proceed question
        - Without console input (scheduled task, CI, -NonInteractive) every
          prompt stops with a clear message naming the parameters and exit
          code 2, instead of an error
        - Picker: filter by name (a wildcard such as *DC01*, or /text for a
          substring), renumbered; 'all' takes what the filter shows,
          'reset' clears it, 'list' shows everything; above 50 items it asks
          for a filter instead of printing the whole list; cancel also with
          exit, quit or q

    v1.2.1  2026-11-18  Paul van Dieen
        - Get-Help shows the full help again: the changelog moved out of the
          help block into its own comment block (the unknown .CHANGELOG
          keyword made Get-Help ignore the whole help block)
        - Blank line between #Requires and the help block, for the same reason

    v1.2.0  2026-11-16  Paul van Dieen
        - Minimum PowerShell is now 7.4: VCF.PowerCLI 9.x needs PowerShell 7
          (KB 409981); #Requires, .NOTES and README updated (#2)
        - PowerCLI loading imports only VMware.VimAutomation.Core instead of
          the whole VCF.PowerCLI bundle, with -ErrorAction Stop (#4)
        - Stops up front when PowerCLI modules of different versions are
          already loaded in the session
        - Load failures show the short error, the loaded VMware.* modules and
          a link to the jump-host guide (one PowerCLI version per host,
          completeness check, pitfalls); same text as VDSPortGroupManager

    v1.1.0  2026-11-12  Paul van Dieen
        - Lab-tested on VCF 9.1.1 and 9.0.2 (export, dry run, import with
          moves and permissions, re-run, import into a second datacenter and
          into a second vCenter)
        - Export skips top-level system folders by default: VM 'vCLS' and
          'Namespaces' (Supervisor, vSphere Pods, VKS nodes), Network 'NSX
          Managed Folders' and 'Virtual Private Clouds'; new switch
          -IncludeSystemFolders exports them anyway
        - Import no longer tries to set permissions on the hidden datacenter
          root folders - vCenter refuses that ('Operation not allowed on
          sub-entity'); they are counted and listed in the log file
        - Objects whose name occurs more than once in the target count as
          already in place when one of them sits in the exported folder,
          instead of being skipped as ambiguous

    v1.0.0  2026-11-12  Paul van Dieen
        - Initial release: export/import of VM, Host, Datastore and Network
          folder trees per datacenter to JSON, including folder membership
          and folder permissions
        - Import reuses existing folders, creates missing ones, optionally
          moves same-named objects into their folder and re-applies
          permissions (roles matched by name); -DryRun previews all changes
        - vCLS system folder is skipped on export
#>

param(
    [Parameter(Mandatory = $false)]
    [string]$vCenterServer = '',

    [Parameter(Mandatory = $false)]
    [ValidateSet('Export', 'Import', 'Compare', 'Revert')]
    [string]$Mode = '',

    [Parameter(Mandatory = $false)]
    [ValidateSet('VM', 'Host', 'Datastore', 'Network')]
    [string[]]$FolderType = @(),

    [Parameter(Mandatory = $false)]
    [string]$BackupDirectory = '',

    [Parameter(Mandatory = $false)]
    [string]$LogDirectory = '',

    [Parameter(Mandatory = $false)]
    [string[]]$Datacenter = @(),

    [Parameter(Mandatory = $false)]
    [string]$ExportFile = '',

    [Parameter(Mandatory = $false)]
    [string]$UndoFile = '',

    [Parameter(Mandatory = $false)]
    [switch]$IncludeSystemFolders,

    [Parameter(Mandatory = $false)]
    [switch]$Csv,

    [Parameter(Mandatory = $false)]
    [switch]$MoveObjects,

    [Parameter(Mandatory = $false)]
    [switch]$ApplyPermissions,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun,

    [Parameter(Mandatory = $false)]
    [switch]$Report,

    [Parameter(Mandatory = $false)]
    [string]$CredentialPath = '',

    [Parameter(Mandatory = $false)]
    [switch]$ResetCredentials,

    [Parameter(Mandatory = $false)]
    [switch]$SkipCertificateValidation
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptVersion = '1.9.0'
$scriptAuthor  = 'Paul van Dieen'
$scriptBlogUrl = 'https://www.hollebollevsan.nl'
$scriptDir     = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

# --- Console Banner -----------------------------------------------------------
Write-Host ('=' * 62) -ForegroundColor DarkCyan
Write-Host ('  Invoke-VIFolderManager.ps1' + (' ' * 19) + "v$scriptVersion") -ForegroundColor Cyan
Write-Host "  Author : $scriptAuthor"  -ForegroundColor Cyan
Write-Host "  Blog   : $scriptBlogUrl" -ForegroundColor DarkGray
Write-Host ('=' * 62) -ForegroundColor DarkCyan

# --- Defaults -----------------------------------------------------------------
if (-not $BackupDirectory) { $BackupDirectory = Join-Path $scriptDir 'Backups' }
if (-not $LogDirectory)    { $LogDirectory    = Join-Path $scriptDir 'Logs' }

if ($ExportFile -and $Mode -and $Mode -notin @('Import', 'Compare')) {
    Write-Host '  [WARN] -ExportFile is only applied in Import and Compare mode and will be ignored.' -ForegroundColor Yellow
}
if ($UndoFile -and $Mode -and $Mode -ne 'Revert') {
    Write-Host '  [WARN] -UndoFile is only applied in Revert mode and will be ignored.' -ForegroundColor Yellow
}

# Files the script writes next to the exports that are not exports themselves:
# undo journals (#22) and target/compare lists. Left out of the export lists.
$undoSuffix = '.undo.json'
function Test-ExportFileName {
    param([string]$Name)
    return ($Name -like '*.json' -and $Name -notlike "*$undoSuffix")
}

# Folder type -> datacenter root folder property and the object types that can
# live in that tree (and that this script records and moves)
$folderTypeMap = [ordered]@{
    VM        = @{ RootProperty = 'VmFolder';        MemberTypes = @('VirtualMachine') }
    Host      = @{ RootProperty = 'HostFolder';      MemberTypes = @('ClusterComputeResource', 'ComputeResource') }
    Datastore = @{ RootProperty = 'DatastoreFolder'; MemberTypes = @('Datastore', 'StoragePod') }
    Network   = @{ RootProperty = 'NetworkFolder';   MemberTypes = @('VmwareDistributedVirtualSwitch') }
}

# Top-level folders created and managed by vCenter (vCLS), the Supervisor
# (Namespaces: vSphere Pods, VKS nodes) and NSX (segments, VPCs). Skipped on
# export unless -IncludeSystemFolders. Names as seen on VCF 9.1.1.
$systemFolders = @{
    VM        = @('vCLS', 'Namespaces')
    Host      = @()
    Datastore = @()
    Network   = @('NSX Managed Folders', 'Virtual Private Clouds')
}

# --- PowerCLI Module Check ----------------------------------------------------
# The script needs only VMware.VimAutomation.Core (and what it requires), not
# the whole VCF.PowerCLI bundle. Loading problems almost always come from the
# jump host (several PowerCLI versions side by side, an old one already loaded
# in the session, an incomplete or blocked offline install); the fix belongs
# there, so the script only explains what it found and where to read on.
$jumpHostGuide = 'https://vcf-planning.hollebollevsan.nl/docs/42-jump-host-powershell/'

function Stop-ModuleLoadFailure {
    param([string]$Reason)
    Write-Host '  [ERROR] Could not load PowerCLI (VMware.VimAutomation.Core).' -ForegroundColor Red
    if ($Reason) { Write-Host "          $Reason" -ForegroundColor Red }
    Write-Host '          Start a clean session with "pwsh -NoProfile" and run the script first.' -ForegroundColor Yellow
    Write-Host '          Keep one complete, unblocked PowerCLI version on this host; see the jump-host' -ForegroundColor Yellow
    Write-Host "          guide, section 4 (completeness check) and 6 (pitfalls): $jumpHostGuide" -ForegroundColor Yellow
    $loaded = @(Get-Module -Name VMware.*, VCF.PowerCLI)
    if ($loaded.Count -gt 0) {
        Write-Host '          Loaded now:' -ForegroundColor Yellow
        $loaded | Sort-Object Name | ForEach-Object {
            Write-Host "            $($_.Name) $($_.Version)  ($($_.ModuleBase))" -ForegroundColor Yellow
        }
    }
    exit 1
}
function Get-ShortError {
    param($ErrorRecord)
    $m = "$($ErrorRecord.Exception.Message)"
    if ($m -match "`t") { $m = @($m -split "`t" | Where-Object { $_.Trim() })[-1].Trim() }
    return $m
}

if (-not (Get-Module -ListAvailable -Name VMware.VimAutomation.Core)) {
    Write-Host '  [ERROR] No PowerCLI found (VMware.VimAutomation.Core is not installed).' -ForegroundColor Red
    Write-Host '          Install-Module -Name VCF.PowerCLI -Scope CurrentUser' -ForegroundColor Yellow
    Write-Host "          Without internet access: $jumpHostGuide (section 3)" -ForegroundColor Yellow
    exit 1
}

# All VMware.VimAutomation.* modules of one PowerCLI release share one version
# (13.5.1.x for VCF.PowerCLI 9.1.1); StorageUtility is versioned on its own.
$loadedVersions = @(Get-Module -Name VMware.VimAutomation.* |
    Where-Object { $_.Name -ne 'VMware.VimAutomation.StorageUtility' } |
    ForEach-Object { "$($_.Version)" } | Select-Object -Unique)
if ($loadedVersions.Count -gt 1) {
    Stop-ModuleLoadFailure -Reason "PowerCLI modules of different versions are already loaded in this session ($($loadedVersions -join ', '))."
}

try {
    Import-Module -Name VMware.VimAutomation.Core -ErrorAction Stop -WarningAction SilentlyContinue 6>$null
}
catch {
    Stop-ModuleLoadFailure -Reason (Get-ShortError $_)
}
Write-Host "  [INFO] PowerCLI $(@(Get-Module -Name VMware.VimAutomation.Core)[0].Version) loaded." -ForegroundColor Cyan

# --- Logging Setup --------------------------------------------------------------
if (-not (Test-Path -Path $LogDirectory)) {
    New-Item -ItemType Directory -Path $LogDirectory -Force | Out-Null
}
$timestamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
$LogFile   = Join-Path $LogDirectory "VIFolderManager_$timestamp.log"

$script:LogWriter = $null

function Write-Log {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,
        [Parameter(Mandatory = $false)]
        [ValidateSet('INFO', 'SUCCESS', 'WARNING', 'ERROR')]
        [string]$Level = 'INFO',
        # Write to the log file only (for long per-object lists)
        [switch]$FileOnly
    )
    $ts    = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $entry = "[$ts] [$Level] $Message"
    # One open writer for the whole run, flushed per line (#16): Add-Content
    # opens the file for every line, 2.5 ms each (7 s for 3000 folders).
    # Shared for reading and deleting, so the file can be tailed or removed
    # while a session still holds it.
    if ($null -eq $script:LogWriter) {
        $fs = [System.IO.FileStream]::new($LogFile, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
        $script:LogWriter = [System.IO.StreamWriter]::new($fs, [System.Text.UTF8Encoding]::new($false))
        $script:LogWriter.AutoFlush = $true
    }
    $script:LogWriter.WriteLine($entry)
    if ($FileOnly) { return }
    switch ($Level) {
        'SUCCESS' { Write-Host "  $entry" -ForegroundColor Green  }
        'WARNING' { Write-Host "  $entry" -ForegroundColor Yellow }
        'ERROR'   { Write-Host "  $entry" -ForegroundColor Red    }
        default   { Write-Host "  $entry" -ForegroundColor Cyan   }
    }
}

# --- Run results (#10, as VDSPortGroupManager #20) --------------------------------
# Every datacenter, folder, object or permission that fails is logged as an
# ERROR (red) and collected, so the summary names them with the reason and the
# run ends with exit code 1 (0 = no failures, 2 = stopped for lack of console
# input).
$script:RunFailures = [System.Collections.Generic.List[object]]::new()

function Get-FailReason {
    # The vCenter message without PowerShell's wrapper: 'Exception calling
    # "CreateDVPortgroup" with "1" argument(s): "..."', or PowerCLI's
    # tab-separated 'timestamp<TAB>cmdlet<TAB>detail'.
    param($ErrorRecord)
    $m = if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { "$($ErrorRecord.Exception.Message)" } else { "$ErrorRecord" }
    if ($m -match "`t") { $m = @($m -split "`t" | Where-Object { $_.Trim() })[-1].Trim() }
    if ($m -match '^Exception calling "[^"]+" with "\d+" argument\(s\): "(.*)"$') { $m = $Matches[1] }
    return $m.Trim()
}

function Add-RunFailure {
    param([string]$Action, [string]$Name, [string]$Reason)
    $script:RunFailures.Add([pscustomobject]@{ Action = $Action; Name = $Name; Reason = $Reason })
    Write-Log "FAILED $($Action.ToLower()) '$Name': $Reason" -Level ERROR
}

function Write-RunSummary {
    # One summary line, coloured by outcome, then the failures of these actions.
    param([string]$Line, [int]$Failed, [int]$Skipped = 0, [string[]]$Actions = @())
    $level = if ($Failed -gt 0) { 'ERROR' } elseif ($Skipped -gt 0) { 'WARNING' } else { 'SUCCESS' }
    Write-Log $Line -Level $level
    $mine = @($script:RunFailures | Where-Object { $Actions -contains $_.Action })
    if ($mine.Count -gt 0) {
        Write-Log "  Failed ($($mine.Count)):" -Level ERROR
        foreach ($f in $mine) { Write-Log "    - $($f.Name): $($f.Reason)" -Level ERROR }
    }
}

# --- Progress (#12) -------------------------------------------------------------
# A progress bar per long step: "12 of 637: name", percentage and time left.
# Updated at most every 250 ms, so thousands of items don't slow the run down;
# Complete-Progress removes the bar. Id 1 is the outer step, Id 2 the items
# inside it. The log file is unchanged.
$script:ProgressState = @{}
function Show-Progress {
    param(
        [Parameter(Mandatory = $true)][string]$Activity,
        [Parameter(Mandatory = $true)][int]$Index,
        [Parameter(Mandatory = $true)][int]$Total,
        [string]$Item = '',
        [int]$Id = 1,
        [int]$ParentId = -1
    )
    if ($Total -le 0) { return }
    $now = [DateTime]::UtcNow
    if (-not $script:ProgressState.ContainsKey($Id) -or $Index -le 1) {
        $script:ProgressState[$Id] = @{ Start = $now; Last = [DateTime]::MinValue }
    }
    $st = $script:ProgressState[$Id]
    if ($Index -gt 1 -and $Index -lt $Total -and ($now - $st.Last).TotalMilliseconds -lt 250) { return }
    $st.Last = $now
    $p = @{
        Id              = $Id
        Activity        = $Activity
        Status          = "$Index of $Total$(if ($Item) { ": $Item" })"
        PercentComplete = [Math]::Min(100, [int](100 * ($Index - 1) / $Total))
    }
    if ($Index -gt 1) {
        $perItem = ($now - $st.Start).TotalSeconds / ($Index - 1)
        $p.SecondsRemaining = [int]($perItem * ($Total - $Index + 1))
    }
    if ($ParentId -ge 0) { $p.ParentId = $ParentId }
    Write-Progress @p
}

function Complete-Progress {
    param([int]$Id = 1)
    $null = $script:ProgressState.Remove($Id)
    Write-Progress -Id $Id -Activity 'Done' -Completed
}

# --- Menu Functions -------------------------------------------------------------
# Long lists: above $PickerListMax items the picker shows a count and a few
# examples and asks for a filter first; above $PickerEchoMax selected items
# the confirmation shows the count plus the first and last few (#4).
$PickerListMax = 50
$PickerEchoMax = 20

# Words that abort a picker or prompt (#13); -in is case-insensitive.
$CancelWords = @('cancel', 'exit', 'quit', 'q')
function Test-CancelInput {
    param([string]$Text)
    return ($Text -in $CancelWords)
}

# Every prompt goes through Read-Input (#11): without console input (a
# scheduled task, CI, pwsh -NonInteractive, redirected stdin) Read-Host
# throws or returns $null; stop with a clear message instead of a
# null-valued-expression error.
function Stop-NoConsoleInput {
    param([string]$Prompt)
    Write-Host "`n  [ERROR] No console input available (unattended run?). The script asked: $($Prompt.Trim())" -ForegroundColor Red
    Write-Host '  Pass the choices as parameters instead: -Mode, -Datacenter and -FolderType, plus' -ForegroundColor Yellow
    Write-Host '  -ExportFile, -MoveObjects and -ApplyPermissions for Import (-MoveObjects:$false to' -ForegroundColor Yellow
    Write-Host '  say no), -ExportFile for Compare, -UndoFile for Revert. Save the credential first' -ForegroundColor Yellow
    Write-Host '  with one interactive run.' -ForegroundColor Yellow
    $conn = Get-Variable -Name viConn -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    if ($conn) { Disconnect-VIServer -Server $conn -Confirm:$false -ErrorAction SilentlyContinue }
    exit 2
}

function Read-Input {
    param([string]$Prompt, [switch]$AsSecureString)
    try {
        $value = if ($AsSecureString) { Read-Host $Prompt -AsSecureString } else { Read-Host $Prompt }
    }
    catch {
        $value = $null
    }
    if ($null -eq $value) { Stop-NoConsoleInput -Prompt $Prompt }
    if ($AsSecureString) { return $value }
    return $value.Trim()
}

function Write-ItemList {
    param([array]$Items, [string]$DisplayProperty, [switch]$Full)
    $width = "$($Items.Count)".Length
    $fmt   = '  [{0,' + $width + '}]  {1}'
    if ($Full -or $Items.Count -le $PickerListMax) {
        for ($i = 0; $i -lt $Items.Count; $i++) { Write-Host ($fmt -f ($i + 1), $Items[$i].$DisplayProperty) }
        return
    }
    for ($i = 0; $i -lt 5; $i++) { Write-Host ($fmt -f ($i + 1), $Items[$i].$DisplayProperty) }
    Write-Host ('  ' + (' ' * ($width + 2)) + "  ... $($Items.Count - 10) more ...") -ForegroundColor DarkGray
    for ($i = $Items.Count - 5; $i -lt $Items.Count; $i++) { Write-Host ($fmt -f ($i + 1), $Items[$i].$DisplayProperty) }
    Write-Host "`n  $($Items.Count) items: too many to list. Narrow the list with a filter, or type 'list' to show them all." -ForegroundColor Yellow
}

function Write-SelectionSummary {
    param([array]$Selected, [string]$DisplayProperty)
    Write-Host "`n  Selected $($Selected.Count) item(s):" -ForegroundColor Green
    if ($Selected.Count -le $PickerEchoMax) {
        $Selected | ForEach-Object { Write-Host "    - $($_.$DisplayProperty)" -ForegroundColor White }
    }
    else {
        $Selected[0..4] | ForEach-Object { Write-Host "    - $($_.$DisplayProperty)" -ForegroundColor White }
        Write-Host "    ... $($Selected.Count - 10) more ..." -ForegroundColor DarkGray
        $Selected[($Selected.Count - 5)..($Selected.Count - 1)] | ForEach-Object { Write-Host "    - $($_.$DisplayProperty)" -ForegroundColor White }
    }
    Write-Host ''
}

function Select-ItemsByName {
    # Non-interactive selection (-Datacenter): every item
    # whose name matches one of the patterns (names or wildcards, -like).
    param(
        [Parameter(Mandatory = $true)][array]$Items,
        [Parameter(Mandatory = $true)][string]$NameProperty,
        [Parameter(Mandatory = $true)][string]$DisplayProperty,
        [Parameter(Mandatory = $true)][string[]]$Patterns,
        [string]$What = 'item'
    )
    $selected = [System.Collections.Generic.List[object]]::new()
    foreach ($pattern in $Patterns) {
        $hits = @($Items | Where-Object { $_.$NameProperty -like $pattern })
        if ($hits.Count -eq 0) {
            Write-Log "No $What matches '$pattern'." -Level WARNING
        }
        foreach ($hit in $hits) { if (-not $selected.Contains($hit)) { $selected.Add($hit) } }
    }
    if ($selected.Count -gt 0) {
        Write-Log "Selected $($selected.Count) $What(s) by name: $($Patterns -join ', ')"
        Write-SelectionSummary -Selected @($selected) -DisplayProperty $DisplayProperty
    }
    return @($selected)
}

function Select-MultipleItems {
    param(
        [Parameter(Mandatory = $true)][array]$Items,
        [Parameter(Mandatory = $true)][string]$DisplayProperty,
        [Parameter(Mandatory = $true)][string]$Title,
        # Property the filter matches on (defaults to the display text)
        [string]$NameProperty = ''
    )
    if ($Items.Count -eq 0) {
        Write-Host '  No items available to select.' -ForegroundColor Yellow
        return @()
    }
    if (-not $NameProperty) { $NameProperty = $DisplayProperty }
    $view   = $Items
    $filter = ''
    Write-Host "`n  $Title" -ForegroundColor Cyan
    Write-ItemList -Items $view -DisplayProperty $DisplayProperty
    Write-Host "`n  Enter numbers (e.g. 1,3,5), a range (e.g. 2-6), a combination (e.g. 1,3-5,8)," -ForegroundColor Gray
    Write-Host "  'all' to select every item shown, or 'cancel' (or exit, quit, q) to abort." -ForegroundColor Gray
    Write-Host "  Filter by name: a wildcard (e.g. *DC01*) or /text for a substring; 'reset' clears" -ForegroundColor Gray
    Write-Host "  the filter, 'list' shows every item in the current list.`n" -ForegroundColor Gray
    while ($true) {
        $prompt    = if ($filter) { "  Your selection (filter: $filter, $($view.Count) shown)" } else { '  Your selection' }
        $userInput = Read-Input $prompt
        if (Test-CancelInput $userInput) {
            Write-Host '  Cancelled.' -ForegroundColor Yellow
            return @()
        }
        if ($userInput -eq 'list') {
            Write-ItemList -Items $view -DisplayProperty $DisplayProperty -Full
            continue
        }
        if ($userInput -eq 'reset' -or ($userInput -eq '' -and $filter)) {
            $view = $Items; $filter = ''
            Write-Host "`n  Filter cleared: $($view.Count) item(s)." -ForegroundColor Cyan
            Write-ItemList -Items $view -DisplayProperty $DisplayProperty
            continue
        }
        if ($userInput -match '[*?]' -or $userInput.StartsWith('/')) {
            $pattern = if ($userInput.StartsWith('/')) { '*' + [WildcardPattern]::Escape($userInput.Substring(1)) + '*' } else { $userInput }
            $hits    = @($Items | Where-Object { $_.$NameProperty -like $pattern })
            if ($hits.Count -eq 0) {
                Write-Host "  Nothing matches '$userInput'; the list is unchanged." -ForegroundColor Yellow
                continue
            }
            $view = $hits; $filter = $userInput
            Write-Host "`n  Filter '$filter': $($view.Count) of $($Items.Count) item(s), renumbered." -ForegroundColor Cyan
            Write-ItemList -Items $view -DisplayProperty $DisplayProperty
            continue
        }
        if ($userInput -eq '') { continue }
        if ($userInput -eq 'all') {
            if ($view.Count -gt $PickerListMax -and -not $filter) {
                Write-Host "  'all' selects all $($view.Count) item(s)." -ForegroundColor Yellow
            }
            Write-SelectionSummary -Selected $view -DisplayProperty $DisplayProperty
            return $view
        }
        $selectedIndices = @()
        $parts           = $userInput -split ','
        $parseError      = $false
        foreach ($part in $parts) {
            $part = $part.Trim()
            if ($part -match '^\d+$') {
                $selectedIndices += [int]$part
            }
            elseif ($part -match '^(\d+)-(\d+)$') {
                $start = [int]$Matches[1]
                $end   = [int]$Matches[2]
                if ($start -gt $end) {
                    Write-Host "  Invalid range: $part (start must be equal to or less than end)." -ForegroundColor Red
                    $parseError = $true
                    break
                }
                $selectedIndices += $start..$end
            }
            else {
                Write-Host "  Unrecognised input: '$part'. Use numbers, ranges like 2-5, 'all', or a filter (*text* or /text)." -ForegroundColor Red
                $parseError = $true
                break
            }
        }
        if ($parseError) { continue }
        $selectedIndices = $selectedIndices | Sort-Object -Unique
        $invalid         = $selectedIndices | Where-Object { $_ -lt 1 -or $_ -gt $view.Count }
        if ($invalid) {
            Write-Host "  Out-of-range: $($invalid -join ', '). Valid range is 1-$($view.Count)." -ForegroundColor Red
            continue
        }
        $selected = @($selectedIndices | ForEach-Object { $view[$_ - 1] })
        Write-SelectionSummary -Selected $selected -DisplayProperty $DisplayProperty
        return $selected
    }
}

function Select-SingleItem {
    # One item. With -Filter the list can be narrowed like the multi picker
    # (wildcard or /text, 'reset', 'list'); used for the export file list,
    # which grows with every export (#10).
    param(
        [Parameter(Mandatory = $true)][array]$Items,
        [Parameter(Mandatory = $true)][string]$DisplayProperty,
        [Parameter(Mandatory = $true)][string]$Title,
        [switch]$Filter,
        # Extra one-letter commands, e.g. @{ B = 'pick a file in a dialog' };
        # returns [pscustomobject]@{ Command = 'B' } when one is entered (#21)
        [hashtable]$Commands = @{}
    )
    if ($Items.Count -eq 0) {
        Write-Host '  No items available to select.' -ForegroundColor Yellow
        return $null
    }
    $view = $Items
    $flt  = ''
    Write-Host "`n  $Title" -ForegroundColor Cyan
    if ($Filter) { Write-ItemList -Items $view -DisplayProperty $DisplayProperty }
    else { Write-ItemList -Items $view -DisplayProperty $DisplayProperty -Full }
    Write-Host "`n  Enter a number to select one item, or 'cancel' (or exit, quit, q) to abort." -ForegroundColor Gray
    if ($Filter) {
        Write-Host "  Filter by name: a wildcard (e.g. *DC01*) or /text for a substring; 'reset' clears" -ForegroundColor Gray
        Write-Host "  the filter, 'list' shows every item in the current list." -ForegroundColor Gray
    }
    foreach ($key in $Commands.Keys) { Write-Host "  $key`: $($Commands[$key])" -ForegroundColor Gray }
    Write-Host ''
    while ($true) {
        $prompt    = if ($flt) { "  Your selection (filter: $flt, $($view.Count) shown)" } else { '  Your selection' }
        $userInput = Read-Input $prompt
        if (Test-CancelInput $userInput) {
            Write-Host '  Cancelled.' -ForegroundColor Yellow
            return $null
        }
        $cmd = @($Commands.Keys | Where-Object { $_ -eq $userInput })
        if ($cmd.Count -gt 0) { return [pscustomobject]@{ Command = $cmd[0] } }
        if ($Filter -and $userInput -eq 'list') {
            Write-ItemList -Items $view -DisplayProperty $DisplayProperty -Full
            continue
        }
        if ($Filter -and ($userInput -eq 'reset' -or ($userInput -eq '' -and $flt))) {
            $view = $Items; $flt = ''
            Write-Host "`n  Filter cleared: $($view.Count) item(s)." -ForegroundColor Cyan
            Write-ItemList -Items $view -DisplayProperty $DisplayProperty
            continue
        }
        if ($Filter -and ($userInput -match '[*?]' -or $userInput.StartsWith('/'))) {
            $pattern = if ($userInput.StartsWith('/')) { '*' + [WildcardPattern]::Escape($userInput.Substring(1)) + '*' } else { $userInput }
            $hits    = @($Items | Where-Object { $_.$DisplayProperty -like $pattern })
            if ($hits.Count -eq 0) {
                Write-Host "  Nothing matches '$userInput'; the list is unchanged." -ForegroundColor Yellow
                continue
            }
            $view = $hits; $flt = $userInput
            Write-Host "`n  Filter '$flt': $($view.Count) of $($Items.Count) item(s), renumbered." -ForegroundColor Cyan
            Write-ItemList -Items $view -DisplayProperty $DisplayProperty
            continue
        }
        if ($userInput -match '^\d+$') {
            $index = [int]$userInput
            if ($index -ge 1 -and $index -le $view.Count) {
                $selected = $view[$index - 1]
                Write-Host "`n  Selected: $($selected.$DisplayProperty)`n" -ForegroundColor Green
                return $selected
            }
        }
        Write-Host "  Invalid selection. Enter a number between 1 and $($view.Count)." -ForegroundColor Red
    }
}

function Select-FolderTypes {
    param([string[]]$Available = @($folderTypeMap.Keys))
    $items = @($Available | ForEach-Object { [pscustomobject]@{ Label = "$_ folders"; Value = $_ } })
    $choice = Select-MultipleItems -Items $items -DisplayProperty 'Label' -Title 'Select folder types'
    return @($choice | ForEach-Object { $_.Value })
}

# --- vCenter (W38) -------------------------------------------------------------
# Without -vCenterServer: ask for it, with the vCenters that have a saved
# credential (<host>.cred next to the script; file names only) as numbers.
if (-not $vCenterServer) {
    $savedVc = @(Get-ChildItem -LiteralPath $scriptDir -Filter '*.cred' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | ForEach-Object { $_.BaseName })
    Write-Host "`n  vCenter Server" -ForegroundColor Cyan
    if ($savedVc.Count -gt 0) {
        Write-Host '  Saved credential for:' -ForegroundColor DarkGray
        for ($i = 0; $i -lt $savedVc.Count; $i++) { Write-Host ("    [{0}] {1}" -f ($i + 1), $savedVc[$i]) }
        Write-Host "  Type a number, or the FQDN or IP of another vCenter ('q' to quit)." -ForegroundColor DarkGray
    } else {
        Write-Host "  Type the FQDN or IP of the vCenter ('q' to quit)." -ForegroundColor DarkGray
    }
    while (-not $vCenterServer) {
        $answer = Read-Input '  vCenter'
        if (-not $answer) { continue }
        if (Test-CancelInput $answer) { Write-Host '  Cancelled.' -ForegroundColor Yellow; exit 0 }
        if ($answer -match '^\d+$' -and $savedVc.Count -gt 0) {
            $n = [int]$answer
            if ($n -ge 1 -and $n -le $savedVc.Count) { $vCenterServer = $savedVc[$n - 1]; Write-Host "  [OK]   $vCenterServer" -ForegroundColor Green }
            else { Write-Host "  Enter a number between 1 and $($savedVc.Count), or a name." -ForegroundColor Red }
            continue
        }
        $answer = $answer -replace '^https?://', '' -replace '/+$', ''
        if ($answer -match '\s') { Write-Host '  A name or IP has no spaces.' -ForegroundColor Red; continue }
        $vCenterServer = $answer
    }
}

# Errors nothing else catches end the run with one red line and exit code 1,
# instead of PowerShell's error record (W38)
trap {
    try { Write-Log "Stopped on an unexpected error at line $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.Message)" -Level ERROR } catch { Write-Host "  [ERROR] $($_.Exception.Message)" -ForegroundColor Red }
    # Keep what an interrupted import already changed revertable (#22)
    try { if (Get-Command Save-UndoJournal -ErrorAction SilentlyContinue) { Save-UndoJournal } } catch { }
    try { $script:LogWriter.Dispose() } catch { }
    exit 1
}
# --- Interactive Mode Menu ------------------------------------------------------
if (-not $Mode) {
    $modeOptions = @(
        [pscustomobject]@{ Label = 'Export  - save folder trees, membership and permissions to JSON'; Value = 'Export' }
        [pscustomobject]@{ Label = 'Import  - recreate folder trees from JSON (optionally move objects)'; Value = 'Import' }
        [pscustomobject]@{ Label = 'Compare - read-only: what differs between an export and a datacenter'; Value = 'Compare' }
        [pscustomobject]@{ Label = 'Revert  - undo an import from its undo journal'; Value = 'Revert' }
    )
    $modeChoice = Select-SingleItem -Items $modeOptions -DisplayProperty 'Label' -Title 'Select operation mode'
    if (-not $modeChoice) {
        Write-Host '  No mode selected. Exiting.' -ForegroundColor Yellow
        exit 0
    }
    $Mode = $modeChoice.Value
}

# --- Backup Directory (#10, as VDSPortGroupManager #18) ---------------------------
# Interactive runs ask where the exports are (Import) or go (Export): Enter
# keeps the default, B opens the Windows folder browser, or type a path. No
# prompt when -BackupDirectory is given, or when the run is unattended
# (-Datacenter for Export, -ExportFile for Import).
function Test-FolderDialogAvailable {
    if (-not $IsWindows) { return $false }
    if (-not [Environment]::UserInteractive) { return $false }
    if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { return $false }
    try { Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop; return $true }
    catch { return $false }
}

function Select-FolderDialog {
    param([string]$Description, [string]$StartPath)
    $dialog = [System.Windows.Forms.FolderBrowserDialog]::new()
    $dialog.Description = $Description
    $dialog.UseDescriptionForTitle = $true
    $dialog.ShowNewFolderButton = $true
    if ($StartPath -and (Test-Path -Path $StartPath -PathType Container)) { $dialog.SelectedPath = (Resolve-Path $StartPath).Path }
    # A hidden top-most owner keeps the dialog in front of the console window.
    $owner = [System.Windows.Forms.Form]::new()
    $owner.TopMost = $true
    $owner.ShowInTaskbar = $false
    $owner.WindowState = 'Minimized'
    try {
        if ($dialog.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { return $dialog.SelectedPath }
        return $null
    }
    finally {
        $dialog.Dispose()
        $owner.Dispose()
    }
}

function Select-FileDialog {
    # Windows file dialog for one export (.json) (#21)
    param([string]$Title, [string]$StartPath)
    $dialog = [System.Windows.Forms.OpenFileDialog]::new()
    $dialog.Title = $Title
    $dialog.Filter = 'Folder exports (*.json)|*.json|All files (*.*)|*.*'
    $dialog.Multiselect = $false
    $dialog.CheckFileExists = $true
    if ($StartPath -and (Test-Path -Path $StartPath -PathType Container)) { $dialog.InitialDirectory = (Resolve-Path $StartPath).Path }
    $owner = [System.Windows.Forms.Form]::new()
    $owner.TopMost = $true
    $owner.ShowInTaskbar = $false
    $owner.WindowState = 'Minimized'
    try {
        if ($dialog.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { return $dialog.FileName }
        return $null
    }
    finally {
        $dialog.Dispose()
        $owner.Dispose()
    }
}

# Import and Compare read an export, Revert reads an undo journal (#22, #23);
# all three pick that file the same way.
$readsFile = $Mode -in @('Import', 'Compare', 'Revert')
$fileWord  = if ($Mode -eq 'Revert') { 'undo journal' } else { 'export' }

function Get-BackupCount {
    param([string]$Path)
    $files = @(Get-ChildItem -Path $Path -Filter '*.json' -File -ErrorAction SilentlyContinue)
    if ($Mode -eq 'Revert') { return @($files | Where-Object { $_.Name -like "*$undoSuffix" }).Count }
    return @($files | Where-Object { Test-ExportFileName $_.Name }).Count
}

$fileParam = if ($Mode -eq 'Revert') { $UndoFile } else { $ExportFile }
$askBackupDir = -not $PSBoundParameters.ContainsKey('BackupDirectory') -and (
    ($Mode -eq 'Export' -and $Datacenter.Count -eq 0) -or
    ($readsFile -and -not $fileParam))

# The export file (or undo journal) when it is chosen directly (#21): a full
# path in -ExportFile/-UndoFile, F (file dialog) or a typed .json path at the
# backup directory question, or B in the file list. $null means: pick from
# the backup directory.
$importFile = $null
if ($readsFile -and $fileParam -and ([System.IO.Path]::IsPathRooted($fileParam) -or $fileParam -match '[\\/]')) {
    if (-not (Test-Path -LiteralPath $fileParam -PathType Leaf)) {
        Write-Host "  [ERROR] File not found: $fileParam" -ForegroundColor Red
        exit 1
    }
    $importFile = Get-Item -LiteralPath $fileParam
    if (-not $PSBoundParameters.ContainsKey('BackupDirectory')) { $BackupDirectory = $importFile.DirectoryName }
}

if ($askBackupDir) {
    $canBrowse = Test-FolderDialogAvailable
    $purpose   = switch ($Mode) { 'Import' { 'to import from' } 'Compare' { 'with the export to compare' } 'Revert' { 'with the undo journals' } default { 'to export to' } }
    while ($true) {
        Write-Host "`n  Backup directory ${purpose}:" -ForegroundColor Cyan
        Write-Host "    $BackupDirectory"
        if ($readsFile -and (Test-Path -Path $BackupDirectory -PathType Container)) {
            Write-Host "    ($(Get-BackupCount $BackupDirectory) ${fileWord}(s) here)" -ForegroundColor DarkGray
        }
        $hint = if ($readsFile) {
            if ($canBrowse) { "  [Enter] use it, [B] browse, [F] pick an $fileWord file, or type a folder or .json path ('q' to quit)" }
            else { "  [Enter] use it, or type a folder or .json path ('q' to quit)" }
        } elseif ($canBrowse) { "  [Enter] use it, [B] browse, or type a path ('q' to quit)" } else { "  [Enter] use it, or type a path ('q' to quit)" }
        $answer = Read-Input $hint
        if (Test-CancelInput $answer) {
            Write-Host '  Cancelled.' -ForegroundColor Yellow
            exit 0
        }

        # Import, Compare, Revert: pick the file itself (#21)
        if ($readsFile -and $canBrowse -and $answer -match '^[Ff]$') {
            $picked = Select-FileDialog -Title "Select the $fileWord (.json)" -StartPath $BackupDirectory
            if (-not $picked) { Write-Host '  No file chosen.' -ForegroundColor Yellow; continue }
            $importFile = Get-Item -LiteralPath $picked
            $BackupDirectory = $importFile.DirectoryName
            Write-Host "  [OK]   File: $($importFile.FullName)" -ForegroundColor Green
            break
        }
        if ($readsFile -and $answer -and (Test-Path -LiteralPath $answer.Trim('"', "'") -PathType Leaf)) {
            $importFile = Get-Item -LiteralPath $answer.Trim('"', "'")
            $BackupDirectory = $importFile.DirectoryName
            Write-Host "  [OK]   File: $($importFile.FullName)" -ForegroundColor Green
            break
        }

        $candidate = $BackupDirectory
        if ($canBrowse -and $answer -match '^[Bb]$') {
            $desc = if ($readsFile) { "Select the folder with the ${fileWord}s (.json)" } else { 'Select the folder for the folder exports' }
            $picked = Select-FolderDialog -Description $desc -StartPath $BackupDirectory
            if (-not $picked) { Write-Host '  No folder chosen.' -ForegroundColor Yellow; continue }
            $candidate = $picked
        }
        elseif ($answer) {
            $candidate = $answer.Trim('"', "'")
        }

        if ($readsFile) {
            if (-not (Test-Path -Path $candidate -PathType Container)) {
                Write-Host "  Folder not found: $candidate" -ForegroundColor Red
                continue
            }
            $count = Get-BackupCount $candidate
            if ($count -eq 0) {
                Write-Host "  No ${fileWord}s (.json) in $candidate. Choose another folder." -ForegroundColor Red
                $BackupDirectory = $candidate
                continue
            }
            Write-Host "  [OK]   $count ${fileWord}(s) in $candidate." -ForegroundColor Green
        }
        elseif (Test-Path -Path $candidate -PathType Leaf) {
            Write-Host "  That is a file, not a folder: $candidate" -ForegroundColor Red
            continue
        }
        $BackupDirectory = $candidate
        break
    }
}

if ($Mode -ne 'Import' -and ($PSBoundParameters.ContainsKey('MoveObjects') -or $PSBoundParameters.ContainsKey('ApplyPermissions'))) {
    Write-Host '  [WARN] -MoveObjects and -ApplyPermissions only apply in Import mode and will be ignored.' -ForegroundColor Yellow
}
if ($DryRun -and $Mode -notin @('Import', 'Revert')) {
    Write-Host "  [WARN] -DryRun only applies in Import and Revert mode$(if ($Mode -eq 'Compare') { ' (Compare never changes anything)' }) and will be ignored." -ForegroundColor Yellow
}

if ($Mode -ne 'Export' -and $Report) {
    Write-Host '  [WARN] -Report only applies in Export mode and will be ignored.' -ForegroundColor Yellow
}
if ($Mode -eq 'Revert' -and $Csv) {
    Write-Host '  [WARN] -Csv does not apply in Revert mode and will be ignored.' -ForegroundColor Yellow
}

# --- Credential Management ------------------------------------------------------
$safeVc = $vCenterServer -replace '[^\w\-.]', '_'
if (-not $CredentialPath) { $CredentialPath = Join-Path $scriptDir "$safeVc.cred" }

if ($ResetCredentials -or -not (Test-Path $CredentialPath)) {
    if ($ResetCredentials) {
        Write-Host '  [WARN] -ResetCredentials specified - prompting for new credentials.' -ForegroundColor Yellow
    } else {
        Write-Host '  [INFO] No saved credentials found - prompting.' -ForegroundColor Cyan
    }
    $credUser   = Read-Input "  Username for $vCenterServer"
    $credPass   = Read-Input '  Password' -AsSecureString
    $credential = [System.Management.Automation.PSCredential]::new($credUser, $credPass)
    $credential | Export-Clixml -Path $CredentialPath
    Write-Host "  [OK]   Credentials saved to $CredentialPath." -ForegroundColor Green
} else {
    Write-Host "  [INFO] Loading saved credentials from $CredentialPath." -ForegroundColor Cyan
    $credential = Import-Clixml -Path $CredentialPath
}

# --- Connect to vCenter ---------------------------------------------------------
Write-Log "===== VI Folder Manager started (Mode: $Mode$(if ($DryRun -and $Mode -in @('Import', 'Revert')) { ', DRY RUN' })) ====="
Write-Log "vCenter:          $vCenterServer"
Write-Log "Backup Directory: $BackupDirectory"
Write-Log "Log File:         $LogFile"

Write-Log "Connecting to vCenter: $vCenterServer ..."
# An untrusted certificate is no longer accepted silently (#9, W20):
# without -SkipCertificateValidation PowerCLI fails on it, and the script asks
# whether to go on without the check for this run.
$certAction = if ($SkipCertificateValidation) { 'Ignore' } else { 'Fail' }
$viConn = $null
while (-not $viConn) {
    try {
        $null = Set-PowerCLIConfiguration -InvalidCertificateAction $certAction `
            -Confirm:$false -Scope Session -WarningAction SilentlyContinue
        $viConn = Connect-VIServer -Server $vCenterServer -Credential $credential -ErrorAction Stop -WarningAction SilentlyContinue
        Write-Log "Connected to $vCenterServer (version $($viConn.Version), build $($viConn.Build))." -Level SUCCESS
    } catch {
        $reason = Get-FailReason $_
        if ($certAction -eq 'Fail' -and $reason -match '(?i)certificate') {
            Write-Log "The certificate of $vCenterServer is not trusted by this machine (self-signed, or its CA is not imported)." -Level WARNING
            Write-Host '  Unattended runs: pass -SkipCertificateValidation, or trust the certificate.' -ForegroundColor DarkGray
            $answer = Read-Input '  Continue without checking the certificate for this run? (y/N)'
            if ($answer -match '^(y|yes|j|ja)$') {
                $certAction = 'Ignore'
                $SkipCertificateValidation = [switch]$true
                Write-Log 'Certificate check off for this run. Next time add -SkipCertificateValidation.' -Level WARNING
                continue
            }
        }
        Write-Log "Failed to connect to vCenter '$vCenterServer': $reason" -Level ERROR
        exit 1
    }
}
# --- vCenter Helper Functions ---------------------------------------------------
$serviceInstance = Get-View -Server $viConn ServiceInstance
$authManager     = Get-View -Server $viConn -Id $serviceInstance.Content.AuthorizationManager

function Get-ErrorDetail {
    param($ErrorRecord)
    # PowerCLI VimException messages are tab-separated: timestamp, cmdlet, detail
    $reason = "$($ErrorRecord.Exception.Message)"
    if ($reason -match "`t") {
        $reason = @($reason -split "`t" | Where-Object { $_.Trim() })[-1].Trim()
    }
    return $reason
}

function ConvertTo-PathArray {
    # JSON round-trips can turn an empty path into $null; always return an array
    param($Path)
    if ($null -eq $Path) { return ,@() }
    return ,@($Path | ForEach-Object { [string]$_ })
}

function Get-PathKey {
    param([object[]]$Path)
    if ($Path.Count -eq 0) { return '' }
    return ($Path -join [char]31)
}

function Format-Path {
    param([object[]]$Path)
    return '/' + ($Path -join '/')
}

function Get-DatacenterViews {
    return @(Get-View -Server $viConn -ViewType Datacenter -Property Name, VmFolder, HostFolder, DatastoreFolder, NetworkFolder |
        Sort-Object Name)
}

function Stop-UnknownDatacenter {
    # -Datacenter matched nothing: stop with the list, like -VDSwitchName in VDSPortGroupManager
    param([string]$Name, [array]$Views)
    Write-Log "Datacenter '$Name' not found on $vCenterServer. Datacenters: $(@($Views | ForEach-Object { $_.Name }) -join ', ')" -Level ERROR
    Disconnect-VIServer -Server $viConn -Confirm:$false
    exit 1
}

function Get-FolderIndex {
    # All folders below a datacenter, keyed by MoRef value
    param([Parameter(Mandatory = $true)]$DatacenterView)
    $index = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    $views = @(Get-View -Server $viConn -ViewType Folder -SearchRoot $DatacenterView.MoRef -Property Name, ChildEntity)
    foreach ($v in $views) { $index[$v.MoRef.Value] = $v }
    # Make sure the four hidden root folders (vm, host, datastore, network) are present
    foreach ($prop in @('VmFolder', 'HostFolder', 'DatastoreFolder', 'NetworkFolder')) {
        $rootRef = $DatacenterView.$prop
        if ($rootRef -and -not $index.ContainsKey($rootRef.Value)) {
            $index[$rootRef.Value] = Get-View -Server $viConn -Id $rootRef -Property Name, ChildEntity
        }
    }
    return ,$index
}

function Get-FolderTree {
    # Walks one folder type tree from its datacenter root folder.
    # Returns the folders (path + MoRef) and the member objects (MoRef + type + path).
    param(
        [Parameter(Mandatory = $true)]$RootMoRef,
        [Parameter(Mandatory = $true)]$Index,
        [Parameter(Mandatory = $true)][string]$Type,
        [switch]$SkipSystemFolders
    )
    $memberTypes = $folderTypeMap[$Type].MemberTypes
    $folders = New-Object System.Collections.Generic.List[object]
    $members = New-Object System.Collections.Generic.List[object]
    $queue   = New-Object System.Collections.Generic.Queue[object]
    $queue.Enqueue([pscustomobject]@{ MoRef = $RootMoRef; Path = @() })
    while ($queue.Count -gt 0) {
        $node = $queue.Dequeue()
        if (-not $Index.ContainsKey($node.MoRef.Value)) { continue }
        $view = $Index[$node.MoRef.Value]
        $folders.Add([pscustomobject]@{ MoRef = $node.MoRef; Path = $node.Path })
        if (-not $view.ChildEntity) { continue }
        foreach ($child in $view.ChildEntity) {
            if ($child.Type -eq 'Folder') {
                if (-not $Index.ContainsKey($child.Value)) { continue }
                $childName = $Index[$child.Value].Name
                # Top-level folders that vCenter, the Supervisor or NSX create and manage
                if ($SkipSystemFolders -and $node.Path.Count -eq 0 -and @($systemFolders[$Type]) -contains $childName) {
                    Write-Log "Skipped system folder '$Type`:/$childName' and everything below it (managed by vCenter/Supervisor/NSX; use -IncludeSystemFolders to export it)."
                    continue
                }
                $queue.Enqueue([pscustomobject]@{ MoRef = $child; Path = @($node.Path + $childName) })
            }
            elseif ($memberTypes -contains $child.Type) {
                $members.Add([pscustomobject]@{ MoRef = $child; Type = $child.Type; Path = $node.Path })
            }
        }
    }
    return [pscustomobject]@{ Folders = $folders; Members = $members }
}

function Get-PermissionIndex {
    # Every permission defined in vCenter, in one call, keyed by entity MoRef
    # value (#16): one RetrieveEntityPermissions call per folder took 78 s
    # for 3000 folders in the lab. $null when the call fails; the export then
    # reads per folder as before. RetrieveAllPermissions leaves out the
    # datacenter's hidden root folders (vm, host, datastore, network; seen on
    # 9.1.1 with the Supervisor's wcp-* permissions there), so those are
    # always read per folder (-Direct).
    try {
        $byEntity = @{}
        foreach ($p in @($authManager.RetrieveAllPermissions())) {
            if ($null -eq $p -or $null -eq $p.Entity) { continue }
            $k = $p.Entity.Value
            if (-not $byEntity.ContainsKey($k)) { $byEntity[$k] = New-Object System.Collections.Generic.List[object] }
            $byEntity[$k].Add($p)
        }
        return ,$byEntity
    } catch {
        Write-Log "Could not read all permissions in one call ($(Get-ErrorDetail $_)); reading them per folder instead (slower)." -Level WARNING
        return $null
    }
}

function Write-ExportReport {
    # -Report: the VI Export Viewer (report\viewer.html) with the export
    # embedded, written next to the JSON. Same code as New-VIExportReport.ps1
    # 0.1.1 in the VIExportViewer repo. The file is embedded as it is; every
    # '<' becomes the JSON escape backslash-u003c (backslash built with
    # [char]92, so no editor can strip it), so no export text can close the
    # script element; JSON.parse in the browser turns it back into '<'.
    param([string]$JsonPath)
    $viewer = Join-Path (Join-Path $scriptDir 'report') 'viewer.html'
    $marker = '<script type="application/json" id="vi-embedded">[]</script>'
    try {
        if (-not (Test-Path -Path $viewer -PathType Leaf)) { throw "report\viewer.html not found next to the script" }
        $html = Get-Content -Path $viewer -Raw -Encoding UTF8
        if (-not $html.Contains($marker)) { throw "report\viewer.html has no embed block" }
        $raw  = (Get-Content -Path $JsonPath -Raw -Encoding UTF8).TrimStart([char]0xFEFF)
        $item = '{"fileName":' + (ConvertTo-Json -InputObject (Split-Path $JsonPath -Leaf) -Compress) + ',"data":' + $raw + '}'
        $json = ('[' + $item + ']').Replace('<', ([string][char]92 + 'u003c'))
        $out  = [System.IO.Path]::ChangeExtension($JsonPath, '.html')
        Set-Content -Path $out -Value ($html.Replace($marker, '<script type="application/json" id="vi-embedded">' + $json + '</script>')) -Encoding UTF8 -NoNewline
        Write-Log "Report: $out (open it in a browser; drop a second export on it to compare)" -Level SUCCESS
    } catch {
        Write-Log "Report not written: $($_.Exception.Message). The export itself is fine." -Level WARNING
    }
}

function Get-FolderPermissions {
    # Permissions defined directly on the folder (not inherited)
    param([Parameter(Mandatory = $true)]$MoRef, [Parameter(Mandatory = $true)]$RoleNameById, $PermissionIndex = $null, [switch]$Direct)
    $result = @()
    if ($null -ne $PermissionIndex -and -not $Direct) {
        $perms = if ($PermissionIndex.ContainsKey($MoRef.Value)) { $PermissionIndex[$MoRef.Value].ToArray() } else { @() }
    } else {
        try {
            $perms = @($authManager.RetrieveEntityPermissions($MoRef, $false))
        } catch {
            Write-Log "Could not read permissions of folder $($MoRef.Value): $(Get-ErrorDetail $_)" -Level WARNING
            return ,@()
        }
    }
    foreach ($p in $perms) {
        if ($null -eq $p) { continue }
        $roleName = if ($RoleNameById.ContainsKey([int]$p.RoleId)) { $RoleNameById[[int]$p.RoleId] } else { "roleId:$($p.RoleId)" }
        $result += [pscustomobject]@{
            Principal = $p.Principal
            Group     = [bool]$p.Group
            Role      = $roleName
            Propagate = [bool]$p.Propagate
        }
    }
    return ,$result
}

# =============================================================================
# EXPORT
# =============================================================================
if ($Mode -eq 'Export') {
    Write-Log '--- EXPORT MODE ---'
    $dcViews = @(Get-DatacenterViews)
    $dcItems = @($dcViews | ForEach-Object { [pscustomobject]@{ Label = $_.Name; Name = $_.Name; Item = $_ } })
    $dcChoices = if ($Datacenter.Count -gt 0) {
        Select-ItemsByName -Items $dcItems -NameProperty 'Name' -DisplayProperty 'Label' -Patterns $Datacenter -What 'datacenter'
    } else {
        Select-MultipleItems -Items $dcItems -DisplayProperty 'Label' -Title 'Select datacenter(s) to EXPORT'
    }
    if ($Datacenter.Count -gt 0 -and @($dcChoices).Count -eq 0) {
        Stop-UnknownDatacenter -Name ($Datacenter -join ', ') -Views $dcViews
    }
    $types = if ($FolderType.Count -gt 0) { $FolderType } else { Select-FolderTypes }
    $exportOk = 0

    if (@($dcChoices).Count -eq 0 -or @($types).Count -eq 0) {
        Write-Log 'No datacenter or folder type selected. Skipping export.' -Level WARNING
    }
    else {
        if (-not (Test-Path -Path $BackupDirectory)) {
            Write-Log "Backup directory not found. Creating: $BackupDirectory"
            New-Item -ItemType Directory -Path $BackupDirectory -Force | Out-Null
        }
        $roleNameById = @{}
        foreach ($r in $authManager.RoleList) { $roleNameById[[int]$r.RoleId] = $r.Name }
        $permIndex = Get-PermissionIndex

        $dcNo = 0
        foreach ($dcChoice in $dcChoices) {
            $dcView = $dcChoice.Item
            $dcNo++
            Write-Log "Exporting datacenter '$($dcView.Name)' (folder types: $($types -join ', ')) ..."
            try {
                $index       = Get-FolderIndex -DatacenterView $dcView
                $typeResults = @()
                $typeNo      = 0
                foreach ($t in $types) {
                    $typeNo++
                    Show-Progress -Id 1 -Activity "Export of datacenter '$($dcView.Name)' ($dcNo of $(@($dcChoices).Count))" -Index $typeNo -Total @($types).Count -Item "$t folders"
                    $rootRef = $dcView.($folderTypeMap[$t].RootProperty)
                    $tree    = Get-FolderTree -RootMoRef $rootRef -Index $index -Type $t -SkipSystemFolders:(-not $IncludeSystemFolders)

                    # Resolve member names in one call
                    $nameById = @{}
                    if ($tree.Members.Count -gt 0) {
                        $refs = [VMware.Vim.ManagedObjectReference[]]@($tree.Members | ForEach-Object { $_.MoRef })
                        foreach ($v in @(Get-View -Server $viConn -Id $refs -Property Name)) {
                            $nameById[$v.MoRef.Value] = $v.Name
                        }
                    }

                    # Permissions from the index read once above; per folder only
                    # when that failed. Also a log line: some consoles show no
                    # progress bar (#16)
                    $fNo = 0; $fTotal = $tree.Folders.Count
                    Write-Log "  $t`: $fTotal folder(s), reading their permissions ..."
                    $folderEntries = @($tree.Folders | ForEach-Object {
                        $fNo++
                        Show-Progress -Id 2 -ParentId 1 -Activity "Reading $t folders and their permissions" -Index $fNo -Total $fTotal -Item (Format-Path $_.Path)
                        [pscustomobject]@{
                            Path        = @($_.Path)
                            Id          = $_.MoRef.Value
                            Permissions = (Get-FolderPermissions -MoRef $_.MoRef -RoleNameById $roleNameById -PermissionIndex $permIndex -Direct:(@($_.Path).Count -eq 0))
                        }
                    })
                    Complete-Progress -Id 2
                    # IDs (#14): the vCenter MoRef of every folder and object, so the
                    # export also says which object (vm-17) sits in which folder
                    # (group-v4). Import still matches by type and name.
                    $folderIdByPath = @{}
                    foreach ($fo in $tree.Folders) { $folderIdByPath[(Get-PathKey $fo.Path)] = $fo.MoRef.Value }
                    $memberEntries = @($tree.Members | Where-Object { $nameById.ContainsKey($_.MoRef.Value) } | ForEach-Object {
                        [pscustomobject]@{
                            Name     = $nameById[$_.MoRef.Value]
                            Type     = $_.Type
                            Path     = @($_.Path)
                            Id       = $_.MoRef.Value
                            FolderId = $folderIdByPath[(Get-PathKey $_.Path)]
                        }
                    })
                    $permCount = 0
                    foreach ($f in $folderEntries) { $permCount += @($f.Permissions).Count }
                    Write-Log ("  {0,-9} {1} folder(s) (root included), {2} object(s), {3} folder permission(s)" -f $t, $folderEntries.Count, $memberEntries.Count, $permCount)
                    $typeResults += [pscustomobject]@{
                        Type    = $t
                        Folders = $folderEntries
                        Members = $memberEntries
                    }
                }

                $export = [pscustomobject]@{
                    Tool          = 'VIFolderManager'
                    ToolVersion   = $scriptVersion
                    ExportedAt    = (Get-Date -Format 'o')
                    SourceVCenter = $vCenterServer
                    Datacenter    = $dcView.Name
                    FolderTypes   = @($typeResults)
                }
                $safeDc   = $dcView.Name -replace '[\\/:*?"<>|]', '_'
                $jsonPath = Join-Path $BackupDirectory "Folders_${safeDc}_$timestamp.json"
                ConvertTo-Json -InputObject $export -Depth 10 | Set-Content -Path $jsonPath -Encoding UTF8
                Write-Log "Exported: $jsonPath" -Level SUCCESS
                if ($Csv) {
                    # -Csv (#14): one row per object, for a quick look in Excel
                    $csvPath = Join-Path $BackupDirectory "Folders_${safeDc}_${timestamp}_placement.csv"
                    $rows = foreach ($tr in $typeResults) {
                        foreach ($m in @($tr.Members)) {
                            [pscustomobject]@{
                                FolderType = $tr.Type
                                Path       = Format-Path $m.Path
                                FolderId   = $m.FolderId
                                ObjectType = $m.Type
                                Name       = $m.Name
                                Id         = $m.Id
                            }
                        }
                    }
                    @($rows) | Sort-Object FolderType, Path, Name | Export-Csv -Path $csvPath -NoTypeInformation -Encoding UTF8
                    Write-Log "Placement list: $csvPath ($(@($rows).Count) object(s))" -Level SUCCESS
                }
                if ($Report) { Write-ExportReport -JsonPath $jsonPath }
                $exportOk++
            }
            catch {
                Add-RunFailure -Action 'Export' -Name $dcView.Name -Reason (Get-FailReason $_)
            }
            Complete-Progress -Id 2
            Complete-Progress -Id 1
        }
        $exportFail = @($script:RunFailures | Where-Object { $_.Action -eq 'Export' }).Count
        Write-RunSummary -Line "Export complete: $exportOk datacenter(s) exported, $exportFail failed." -Failed $exportFail -Actions 'Export'
    }
}

# =============================================================================
# IMPORT
# =============================================================================
# Undo journal (#22): every real import records what it changed, so Revert
# can undo it. Written after each folder type, at the end, and when the run
# stops on an unexpected error.
$script:UndoJournal     = $null
$script:UndoJournalPath = $null
function Save-UndoJournal {
    $j = $script:UndoJournal
    if ($null -eq $j -or -not $script:UndoJournalPath) { return }
    if (($j.Folders.Count + $j.Moves.Count + $j.Permissions.Count) -eq 0) { return }
    $out = [pscustomobject]@{
        Tool                = 'VIFolderManager'
        Kind                = 'UndoJournal'
        ToolVersion         = $scriptVersion
        CreatedAt           = $j.CreatedAt
        vCenter             = $j.vCenter
        vCenterInstanceUuid = $j.vCenterInstanceUuid
        Datacenter          = $j.Datacenter
        DatacenterId        = $j.DatacenterId
        ExportFile          = $j.ExportFile
        Folders             = $j.Folders.ToArray()
        Moves               = $j.Moves.ToArray()
        Permissions         = $j.Permissions.ToArray()
    }
    ConvertTo-Json -InputObject $out -Depth 6 | Set-Content -Path $script:UndoJournalPath -Encoding UTF8
}

# =============================================================================
# COMPARE (#23): read-only delta between an export and a live datacenter
# =============================================================================
$script:CompareDiffs = 0
function Invoke-FolderCompare {
    # Matches as Import does: folders by path, objects by type and name.
    # Export IDs are shown, not used: they differ on another vCenter.
    param($Data, $TargetDc, [string[]]$Types, $ExportItem)
    $rows = [System.Collections.Generic.List[object]]::new()
    function Add-Diff {
        param([string]$Category, [string]$FolderType, [string]$Path, [string]$ObjectType = '', [string]$Name = '', [string]$Export = '', [string]$Target = '')
        $rows.Add([pscustomobject]@{ Category = $Category; FolderType = $FolderType; Path = $Path; ObjectType = $ObjectType; Name = $Name; Export = $Export; Target = $Target })
        $what = if ($Name) { "$ObjectType '$Name'" } else { $Path }
        Write-Log ("  {0,-18} {1}: {2}{3}{4}" -f $Category, $FolderType, $what,
            $(if ($Export) { " | export: $Export" } else { '' }), $(if ($Target) { " | target: $Target" } else { '' })) -FileOnly
    }
    function Format-Perm { param($P) return "$($P.Role)$(if ($P.Propagate) { ', propagate' } else { ', this object only' })" }

    $roleNameById = @{}
    foreach ($r in $authManager.RoleList) { $roleNameById[[int]$r.RoleId] = $r.Name }
    $index     = Get-FolderIndex -DatacenterView $TargetDc
    $permIndex = Get-PermissionIndex
    $summary   = [System.Collections.Generic.List[string]]::new()

    foreach ($t in $Types) {
        $typeData = @($Data.FolderTypes | Where-Object { $_.Type -eq $t })[0]
        Write-Log "--- $t folders ---"
        $rootRef = $TargetDc.($folderTypeMap[$t].RootProperty)
        $tree    = Get-FolderTree -RootMoRef $rootRef -Index $index -Type $t -SkipSystemFolders:(-not $IncludeSystemFolders)
        $targetByPath = @{}
        $pathById     = @{}
        foreach ($f in $tree.Folders) { $targetByPath[(Get-PathKey $f.Path)] = $f; $pathById[$f.MoRef.Value] = @($f.Path) }
        $exportByPath = @{}
        foreach ($f in @($typeData.Folders)) { $exportByPath[(Get-PathKey (ConvertTo-PathArray $f.Path))] = $f }
        $c = @{ FolderMissing = 0; FolderExtra = 0; ObjectElsewhere = 0; ObjectNotFound = 0; PermMissing = 0; PermExtra = 0; PermDiffers = 0 }

        # 1. Folders
        foreach ($k in $exportByPath.Keys) {
            if (-not $targetByPath.ContainsKey($k)) {
                $c.FolderMissing++
                $f = $exportByPath[$k]
                Add-Diff -Category 'FolderMissing' -FolderType $t -Path (Format-Path (ConvertTo-PathArray $f.Path)) -Export $(if ($f.PSObject.Properties.Name -contains 'Id') { $f.Id } else { 'present' })
            }
        }
        foreach ($k in $targetByPath.Keys) {
            if (-not $exportByPath.ContainsKey($k)) {
                $c.FolderExtra++
                $f = $targetByPath[$k]
                Add-Diff -Category 'FolderExtra' -FolderType $t -Path (Format-Path $f.Path) -Target $f.MoRef.Value
            }
        }

        # 2. Objects: where does each exported object sit on the target?
        $objIndex = @{}
        foreach ($mt in $folderTypeMap[$t].MemberTypes) {
            foreach ($v in @(Get-View -Server $viConn -ViewType $mt -SearchRoot $TargetDc.MoRef -Property Name, Parent)) {
                if ($v.MoRef.Type -ne $mt) { continue }
                $k = "$mt|$($v.Name)"
                if (-not $objIndex.ContainsKey($k)) { $objIndex[$k] = New-Object System.Collections.Generic.List[object] }
                $objIndex[$k].Add($v)
            }
        }
        foreach ($m in @($typeData.Members)) {
            $path = ConvertTo-PathArray $m.Path
            $k    = "$($m.Type)|$($m.Name)"
            if (-not $objIndex.ContainsKey($k)) {
                $c.ObjectNotFound++
                Add-Diff -Category 'ObjectNotFound' -FolderType $t -Path (Format-Path $path) -ObjectType $m.Type -Name $m.Name -Export (Format-Path $path)
                continue
            }
            $where = @($objIndex[$k] | ForEach-Object {
                if ($null -ne $_.Parent -and $pathById.ContainsKey($_.Parent.Value)) { Format-Path $pathById[$_.Parent.Value] }
                elseif ($null -ne $_.Parent -and $_.Parent.Type -ne 'Folder') { "(in $($_.Parent.Type) $($_.Parent.Value))" }
                else { '(system folder)' }
            })
            if ($where -contains (Format-Path $path)) { continue }
            $c.ObjectElsewhere++
            Add-Diff -Category 'ObjectElsewhere' -FolderType $t -Path (Format-Path $path) -ObjectType $m.Type -Name $m.Name -Export (Format-Path $path) -Target ($where -join '; ')
        }

        # 3. Permissions on folders present on both sides. The hidden root
        # folder is left out: vCenter refuses permissions there via the API.
        $rootSkipped = 0
        foreach ($k in $exportByPath.Keys) {
            if (-not $targetByPath.ContainsKey($k)) { continue }
            $ef   = $exportByPath[$k]
            $path = ConvertTo-PathArray $ef.Path
            if ($path.Count -eq 0) { $rootSkipped += @($ef.Permissions | Where-Object { $null -ne $_ }).Count; continue }
            $tf   = $targetByPath[$k]
            $exp  = @{}
            foreach ($p in @($ef.Permissions | Where-Object { $null -ne $_ })) { $exp[$p.Principal.ToLowerInvariant()] = $p }
            $tgt  = @{}
            # Get-FolderPermissions returns ,$list: assign it, never wrap it in @()
            $tPerms = Get-FolderPermissions -MoRef $tf.MoRef -RoleNameById $roleNameById -PermissionIndex $permIndex
            foreach ($p in $tPerms) { if ($null -ne $p) { $tgt[$p.Principal.ToLowerInvariant()] = $p } }
            foreach ($pk in $exp.Keys) {
                $ep = $exp[$pk]
                if (-not $tgt.ContainsKey($pk)) {
                    $c.PermMissing++
                    Add-Diff -Category 'PermissionMissing' -FolderType $t -Path (Format-Path $path) -ObjectType 'Permission' -Name $ep.Principal -Export (Format-Perm $ep)
                    continue
                }
                $tp = $tgt[$pk]
                if ($tp.Role -ne $ep.Role -or [bool]$tp.Propagate -ne [bool]$ep.Propagate) {
                    $c.PermDiffers++
                    Add-Diff -Category 'PermissionDiffers' -FolderType $t -Path (Format-Path $path) -ObjectType 'Permission' -Name $ep.Principal -Export (Format-Perm $ep) -Target (Format-Perm $tp)
                }
            }
            foreach ($pk in $tgt.Keys) {
                if ($exp.ContainsKey($pk)) { continue }
                $c.PermExtra++
                Add-Diff -Category 'PermissionExtra' -FolderType $t -Path (Format-Path $path) -ObjectType 'Permission' -Name $tgt[$pk].Principal -Target (Format-Perm $tgt[$pk])
            }
        }
        if ($rootSkipped -gt 0) { Write-Log "  $rootSkipped permission(s) on the hidden $t root folder not compared (not settable via the API)." -FileOnly }

        $n = ($c.Values | Measure-Object -Sum).Sum
        $script:CompareDiffs += $n
        $line = "$t`: folders $($c.FolderMissing) missing on target, $($c.FolderExtra) extra; objects $($c.ObjectElsewhere) in another folder, $($c.ObjectNotFound) not found; permissions $($c.PermMissing) missing, $($c.PermExtra) extra, $($c.PermDiffers) different."
        $summary.Add($line)
        Write-Log "  $n difference(s)" -Level $(if ($n -gt 0) { 'WARNING' } else { 'SUCCESS' })
    }

    Write-Log '--- Compare summary ---'
    foreach ($l in $summary) { Write-Log $l -Level $(if ($l -match ' [1-9]\d* (missing|extra|in another|not found|different)') { 'WARNING' } else { 'SUCCESS' }) }
    if ($script:CompareDiffs -eq 0) {
        Write-Log "No differences between $($ExportItem.Name) and datacenter '$($TargetDc.Name)'." -Level SUCCESS
    } else {
        Write-Log "$($script:CompareDiffs) difference(s) in total; every one is listed in the log file$(if (-not $Csv) { ' (or use -Csv for a list)' })." -Level WARNING
    }
    if ($Csv) {
        $safeTarget = $TargetDc.Name -replace '[\\/:*?"<>|]', '_'
        $csvPath    = Join-Path $ExportItem.DirectoryName ("{0}_compare-{1}_{2}.csv" -f [System.IO.Path]::GetFileNameWithoutExtension($ExportItem.Name), $safeTarget, $timestamp)
        @($rows) | Sort-Object FolderType, Category, Path, Name | Export-Csv -Path $csvPath -NoTypeInformation -Encoding UTF8
        Write-Log "Compare list: $csvPath ($($rows.Count) row(s))" -Level SUCCESS
    }
}

if ($Mode -in @('Import', 'Compare')) {
    Write-Log "--- $($Mode.ToUpper()) MODE ---"
    if (-not $importFile -and -not (Test-Path -Path $BackupDirectory)) {
        Write-Log "Backup directory does not exist: $BackupDirectory" -Level ERROR
        Disconnect-VIServer -Server $viConn -Confirm:$false
        exit 1
    }
    $allJson = if ($importFile) { @() } else { @(Get-ChildItem -Path $BackupDirectory -Filter '*.json' -File | Where-Object { Test-ExportFileName $_.Name } | Sort-Object Name) }
    $fileChoice = $null
    if ($importFile) {
        # Chosen directly (#21): full path in -ExportFile, F or a .json path at the folder question
        $fileChoice = $importFile
    }
    elseif ($ExportFile) {
        # Unattended: a name or wildcard, with or without .json; the newest match wins
        $pattern = if ($ExportFile -like '*.json') { $ExportFile } else { "$ExportFile.json" }
        $hits = @($allJson | Where-Object { $_.Name -like $pattern } | Sort-Object LastWriteTime -Descending)
        if ($hits.Count -eq 0) {
            Write-Log "No export matches '$ExportFile' in '$BackupDirectory'." -Level ERROR
            Disconnect-VIServer -Server $viConn -Confirm:$false
            exit 1
        }
        $fileChoice = $hits[0]
        if ($hits.Count -gt 1) {
            Write-Log "'$ExportFile' matches $($hits.Count) exports; using the newest: $($fileChoice.Name)" -Level WARNING
        }
    }
    elseif ($allJson.Count -eq 0) {
        Write-Log "No .json files found in '$BackupDirectory'. Nothing to import." -Level WARNING
    }
    else {
        $fileItems  = @($allJson | ForEach-Object { [pscustomobject]@{ Label = $_.Name; Name = $_.Name; Item = $_ } })
        $fileCmds   = if (Test-FolderDialogAvailable) { @{ B = 'pick an export file anywhere in the Windows file dialog' } } else { @{} }
        while ($true) {
            $fileChoice = Select-SingleItem -Items $fileItems -DisplayProperty 'Label' -Title "Select folder export to $($Mode.ToUpper())" -Filter -Commands $fileCmds
            if (-not $fileChoice -or -not ($fileChoice.PSObject.Properties.Name -contains 'Command')) { break }
            $picked = Select-FileDialog -Title 'Select the folder export (.json)' -StartPath $BackupDirectory
            if ($picked) { $fileChoice = [pscustomobject]@{ Item = (Get-Item -LiteralPath $picked) }; break }
            Write-Host '  No file chosen.' -ForegroundColor Yellow
        }
        if ($fileChoice) { $fileChoice = $fileChoice.Item }
    }

    $data = $null
    if ($fileChoice) {
        try {
            $data = Get-Content -Path $fileChoice.FullName -Raw | ConvertFrom-Json
            if (-not ($data.PSObject.Properties.Name -contains 'Tool') -or $data.Tool -ne 'VIFolderManager' -or
                -not ($data.PSObject.Properties.Name -contains 'FolderTypes')) {
                Add-RunFailure -Action 'Read' -Name $fileChoice.Name -Reason 'not a VIFolderManager export'
                $data = $null
            }
        } catch {
            Add-RunFailure -Action 'Read' -Name $fileChoice.Name -Reason $_.Exception.Message
            $data = $null
        }
    }

    if ($data) {
        Write-Log "Export file: $($fileChoice.FullName) (datacenter '$($data.Datacenter)' on $($data.SourceVCenter), exported $($data.ExportedAt))"

        # Target datacenter
        $dcViews = @(Get-DatacenterViews)
        $dcItems = @($dcViews | ForEach-Object {
            $mark = if ($_.Name -eq $data.Datacenter) { '  [same name as export]' } else { '' }
            [pscustomobject]@{ Label = "$($_.Name)$mark"; Item = $_ }
        })
        if ($Datacenter.Count -gt 0) {
            if ($Datacenter.Count -gt 1) { Write-Log "Import goes into one datacenter; using '$($Datacenter[0])'." -Level WARNING }
            $dcChoice = @($dcItems | Where-Object { $_.Item.Name -eq $Datacenter[0] })[0]
            if (-not $dcChoice) { Stop-UnknownDatacenter -Name $Datacenter[0] -Views $dcViews }
        } else {
            $dcTitle  = if ($Mode -eq 'Compare') { 'Select datacenter to COMPARE with' } else { 'Select datacenter to IMPORT into' }
            $dcChoice = Select-SingleItem -Items $dcItems -DisplayProperty 'Label' -Title $dcTitle
        }

        # Folder types present in the file
        $availableTypes = @($data.FolderTypes | ForEach-Object { $_.Type })
        if ($FolderType.Count -gt 0) {
            $types = @($FolderType | Where-Object { $availableTypes -contains $_ })
            $missing = @($FolderType | Where-Object { $availableTypes -notcontains $_ })
            if ($missing.Count -gt 0) { Write-Log "Not in this export, ignored: $($missing -join ', ')" -Level WARNING }
        } else {
            $types = @(Select-FolderTypes -Available $availableTypes)
        }

        if (-not $dcChoice -or $types.Count -eq 0) {
            Write-Log "No target datacenter or folder type selected. Skipping $($Mode.ToLower())." -Level WARNING
        }
        elseif ($Mode -eq 'Compare') {
            $targetDc = $dcChoice.Item
            Write-Log "Compare with datacenter: $($targetDc.Name); folder types: $($types -join ', ') (read-only)"
            Invoke-FolderCompare -Data $data -TargetDc $targetDc -Types $types -ExportItem $fileChoice
        }
        else {
            $targetDc = $dcChoice.Item
            Write-Log "Target datacenter: $($targetDc.Name); folder types: $($types -join ', ')"

            if (-not $PSBoundParameters.ContainsKey('MoveObjects')) {
                $MoveObjects = [switch]((Read-Input '  Move existing objects (VMs, hosts, datastores, switches) into their exported folder? (y/N)') -match '^[Yy]')
            }
            if (-not $PSBoundParameters.ContainsKey('ApplyPermissions')) {
                $ApplyPermissions = [switch]((Read-Input '  Re-apply folder permissions? (y/N)') -match '^[Yy]')
            }
            Write-Log "Move objects: $([bool]$MoveObjects); apply permissions: $([bool]$ApplyPermissions); dry run: $([bool]$DryRun)"

            # A fully parameterised import (#10) runs without the Proceed question
            $unattended = $ExportFile -and $Datacenter.Count -gt 0 -and $FolderType.Count -gt 0 -and
                $PSBoundParameters.ContainsKey('MoveObjects') -and $PSBoundParameters.ContainsKey('ApplyPermissions')
            $proceed = $true
            if ($unattended -and -not $DryRun) {
                Write-Log 'Unattended import (all choices given as parameters): no Proceed question.'
            }
            elseif (-not $DryRun) {
                $answer = Read-Input "  Proceed with changes in datacenter '$($targetDc.Name)'? (y/N)"
                if ($answer -notmatch '^[Yy]') {
                    Write-Log 'Import cancelled by user.' -Level WARNING
                    $proceed = $false
                }
            }

            if ($proceed) {
                $stats = @{ Created = 0; Existing = 0; FolderFail = 0; Moved = 0; InPlace = 0; NotFound = 0; Ambiguous = 0; NotMovable = 0; MoveSkip = 0; MoveFail = 0; PermSet = 0; PermPresent = 0; PermSkip = 0; PermFail = 0; PermRoot = 0 }

                $roleIdByName = @{}
                foreach ($r in $authManager.RoleList) { $roleIdByName[$r.Name] = [int]$r.RoleId }

                $targetIndex = Get-FolderIndex -DatacenterView $targetDc
                # Parent folder views, fetched once per parent instead of once per
                # new child folder (#16)
                $parentViews = @{}

                # Undo journal (#22), not in a dry run
                if (-not $DryRun) {
                    $safeTarget = $targetDc.Name -replace '[\\/:*?"<>|]', '_'
                    $script:UndoJournalPath = Join-Path $fileChoice.DirectoryName ("{0}_import-{1}_{2}{3}" -f [System.IO.Path]::GetFileNameWithoutExtension($fileChoice.Name), $safeTarget, $timestamp, $undoSuffix)
                    $script:UndoJournal = [pscustomobject]@{
                        CreatedAt           = (Get-Date -Format 'o')
                        vCenter             = $vCenterServer
                        vCenterInstanceUuid = $serviceInstance.Content.About.InstanceUuid
                        Datacenter          = $targetDc.Name
                        DatacenterId        = $targetDc.MoRef.Value
                        ExportFile          = $fileChoice.Name
                        Folders             = [System.Collections.Generic.List[object]]::new()
                        Moves               = [System.Collections.Generic.List[object]]::new()
                        Permissions         = [System.Collections.Generic.List[object]]::new()
                    }
                }

                function Resolve-TargetFolder {
                    # Returns the MoRef of the folder at $Path, creating missing
                    # folders on the way. Returns 'DRYRUN' for folders that would
                    # be created, or $null when creation failed.
                    param([object[]]$Path, $PathMap)
                    $current = $PathMap['']
                    for ($i = 0; $i -lt $Path.Count; $i++) {
                        $prefix = @($Path[0..$i])
                        $key    = Get-PathKey $prefix
                        if ($PathMap.ContainsKey($key)) {
                            $current = $PathMap[$key]
                            if ($null -eq $current) { return $null }
                            continue
                        }
                        if ($DryRun -or $current -is [string]) {
                            Write-Log "[DryRun] Would create folder $(Format-Path $prefix)"
                            $stats.Created++
                            $PathMap[$key] = 'DRYRUN'
                            $current = 'DRYRUN'
                            continue
                        }
                        try {
                            if (-not $parentViews.ContainsKey($current.Value)) {
                                $parentViews[$current.Value] = Get-View -Server $viConn -Id $current -Property Name
                            }
                            $parentView = $parentViews[$current.Value]
                            $newRef     = $parentView.CreateFolder([string]$Path[$i])
                            Write-Log "Created folder $(Format-Path $prefix)" -Level SUCCESS
                            $stats.Created++
                            if ($script:UndoJournal) {
                                $script:UndoJournal.Folders.Add([pscustomobject]@{ FolderType = $t; Path = @($prefix); Id = $newRef.Value })
                            }
                            $PathMap[$key] = $newRef
                            $current = $newRef
                        } catch {
                            Add-RunFailure -Action 'Create folder' -Name "$t`:$(Format-Path $prefix)" -Reason (Get-FailReason $_)
                            $stats.FolderFail++
                            $PathMap[$key] = $null
                            return $null
                        }
                    }
                    return $current
                }

                $typeNo = 0
                $placementRows = [System.Collections.Generic.List[object]]::new()
                foreach ($t in $types) {
                    $typeNo++
                    Show-Progress -Id 1 -Activity "Import into datacenter '$($targetDc.Name)'" -Index $typeNo -Total @($types).Count -Item "$t folders"
                    Save-UndoJournal   # what the previous folder type changed
                    $typeData = @($data.FolderTypes | Where-Object { $_.Type -eq $t })[0]
                    Write-Log "--- $t folders ---"

                    # Existing folder tree in the target, keyed by path
                    $rootRef  = $targetDc.($folderTypeMap[$t].RootProperty)
                    $existing = Get-FolderTree -RootMoRef $rootRef -Index $targetIndex -Type $t
                    $pathMap  = New-Object 'System.Collections.Generic.Dictionary[string,object]'
                    # Folder MoRef -> path, for the original folder in the undo journal (#22)
                    $pathById = @{}
                    foreach ($f in $existing.Folders) { $pathMap[(Get-PathKey $f.Path)] = $f.MoRef; $pathById[$f.MoRef.Value] = @($f.Path) }

                    # 1. Folders (parents first)
                    $folderEntries = @($typeData.Folders | Sort-Object { (ConvertTo-PathArray $_.Path).Count })
                    Write-Log "  $($folderEntries.Count) folder(s) in the export, $($existing.Folders.Count) in the target ..."
                    $fNo = 0
                    foreach ($f in $folderEntries) {
                        $fNo++
                        $path = ConvertTo-PathArray $f.Path
                        Show-Progress -Id 2 -ParentId 1 -Activity "$t folders" -Index $fNo -Total $folderEntries.Count -Item (Format-Path $path)
                        if ($path.Count -eq 0) { continue }
                        if ($pathMap.ContainsKey((Get-PathKey $path))) {
                            $stats.Existing++
                            Write-Log "Folder exists: $(Format-Path $path)" -FileOnly
                            continue
                        }
                        $null = Resolve-TargetFolder -Path $path -PathMap $pathMap
                    }

                    # Target placement list (-Csv, #14): per exported object the folder
                    # on THIS vCenter and its ID, e.g. as the destination folder in HCX
                    if ($Csv) {
                        foreach ($m in @($typeData.Members)) {
                            $path   = ConvertTo-PathArray $m.Path
                            $key    = Get-PathKey $path
                            $target = if ($pathMap.ContainsKey($key)) { $pathMap[$key] } else { $null }
                            $tid    = if ($null -eq $target) { '' } elseif ($target -is [string]) { '' } else { $target.Value }
                            $note   = if ($null -eq $target) { 'folder missing' } elseif ($target -is [string]) { 'created on a real run' } else { '' }
                            $placementRows.Add([pscustomobject]@{
                                FolderType     = $t
                                ObjectType     = $m.Type
                                Name           = $m.Name
                                SourceId       = if ($m.PSObject.Properties.Name -contains 'Id') { $m.Id } else { '' }
                                Path           = Format-Path $path
                                TargetFolderId = $tid
                                Note           = $note
                            })
                        }
                    }

                    # 2. Move objects
                    if ($MoveObjects) {
                        $objIndex = @{}
                        foreach ($mt in $folderTypeMap[$t].MemberTypes) {
                            foreach ($v in @(Get-View -Server $viConn -ViewType $mt -SearchRoot $targetDc.MoRef -Property Name, Parent)) {
                                # ComputeResource also returns clusters; keep exact types only
                                if ($v.MoRef.Type -ne $mt) { continue }
                                $k = "$mt|$($v.Name)"
                                if (-not $objIndex.ContainsKey($k)) { $objIndex[$k] = New-Object System.Collections.Generic.List[object] }
                                $objIndex[$k].Add($v)
                            }
                        }
                        $members = @($typeData.Members)
                        $mNo = 0
                        foreach ($m in $members) {
                            $mNo++
                            Show-Progress -Id 2 -ParentId 1 -Activity "Moving objects into their $t folders" -Index $mNo -Total $members.Count -Item $m.Name
                            $path = ConvertTo-PathArray $m.Path
                            $k    = "$($m.Type)|$($m.Name)"
                            if (-not $objIndex.ContainsKey($k)) {
                                $stats.NotFound++
                                Write-Log "Not found in target: $($m.Type) '$($m.Name)'" -FileOnly
                                continue
                            }
                            $candidates = $objIndex[$k]
                            if ($candidates.Count -gt 1) {
                                # Same name in several folders: fine if one of them already sits in the exported folder
                                $pathKey = Get-PathKey $path
                                if ($pathMap.ContainsKey($pathKey) -and $pathMap[$pathKey] -isnot [string] -and $null -ne $pathMap[$pathKey]) {
                                    $targetValue = $pathMap[$pathKey].Value
                                    if (@($candidates | Where-Object { $null -ne $_.Parent -and $_.Parent.Value -eq $targetValue }).Count -gt 0) {
                                        $stats.InPlace++
                                        continue
                                    }
                                }
                                $stats.Ambiguous++
                                Write-Log "Skipped $($m.Type) '$($m.Name)': $($candidates.Count) objects with this name in the target datacenter." -Level WARNING
                                continue
                            }
                            $obj = $candidates[0]
                            if ($null -eq $obj.Parent -or $obj.Parent.Type -ne 'Folder') {
                                # e.g. VM inside a vApp, datastore inside a datastore cluster
                                $stats.NotMovable++
                                Write-Log "Skipped $($m.Type) '$($m.Name)': not directly in a folder (vApp or datastore cluster member)." -FileOnly
                                continue
                            }
                            $target = Resolve-TargetFolder -Path $path -PathMap $pathMap
                            if ($null -eq $target) {
                                $stats.MoveSkip++
                                Write-Log "Skipped $($m.Type) '$($m.Name)': target folder $(Format-Path $path) could not be created." -Level WARNING
                                continue
                            }
                            if ($target -isnot [string] -and $obj.Parent.Value -eq $target.Value) {
                                $stats.InPlace++
                                continue
                            }
                            if ($DryRun -or $target -is [string]) {
                                Write-Log "[DryRun] Would move $($m.Type) '$($m.Name)' to $(Format-Path $path)"
                                $stats.Moved++
                                continue
                            }
                            try {
                                $folderView = Get-View -Server $viConn -Id $target -Property Name
                                $folderView.MoveIntoFolder([VMware.Vim.ManagedObjectReference[]]@($obj.MoRef))
                                Write-Log "Moved $($m.Type) '$($m.Name)' to $(Format-Path $path)" -Level SUCCESS
                                $stats.Moved++
                                if ($script:UndoJournal) {
                                    $fromPath = if ($pathById.ContainsKey($obj.Parent.Value)) { $pathById[$obj.Parent.Value] } else { $null }
                                    $script:UndoJournal.Moves.Add([pscustomobject]@{
                                        FolderType   = $t
                                        Type         = $m.Type
                                        Name         = $m.Name
                                        Id           = $obj.MoRef.Value
                                        FromFolderId = $obj.Parent.Value
                                        FromPath     = $fromPath
                                        ToFolderId   = $target.Value
                                        ToPath       = @($path)
                                    })
                                }
                            } catch {
                                Add-RunFailure -Action 'Move' -Name "$($m.Type) '$($m.Name)' to $(Format-Path $path)" -Reason (Get-FailReason $_)
                                $stats.MoveFail++
                            }
                        }
                    }

                    # 3. Permissions
                    if ($ApplyPermissions) {
                        # Current permissions of the target folders in one call (#16);
                        # per folder when that fails
                        $permIndex = Get-PermissionIndex
                        $pNo = 0
                        foreach ($f in $folderEntries) {
                            $pNo++
                            Show-Progress -Id 2 -ParentId 1 -Activity "Permissions on $t folders" -Index $pNo -Total $folderEntries.Count -Item (Format-Path (ConvertTo-PathArray $f.Path))
                            $perms = @($f.Permissions | Where-Object { $null -ne $_ })
                            if ($perms.Count -eq 0) { continue }
                            $path   = ConvertTo-PathArray $f.Path
                            if ($path.Count -eq 0) {
                                # vCenter refuses SetEntityPermissions on the hidden datacenter root
                                # folders ("Operation not allowed on sub-entity"); these are usually
                                # Supervisor service accounts anyway
                                $stats.PermRoot += $perms.Count
                                foreach ($p in $perms) { Write-Log "Skipped permission $($p.Principal) as '$($p.Role)' on the hidden $t root folder (not settable via the API)." -FileOnly }
                                continue
                            }
                            $target = Resolve-TargetFolder -Path $path -PathMap $pathMap
                            if ($null -eq $target) {
                                # The folder could not be created; that failure is already listed
                                $stats.PermSkip += $perms.Count
                                continue
                            }
                            $current = @()
                            if ($target -isnot [string]) {
                                if ($null -ne $permIndex) {
                                    $current = if ($permIndex.ContainsKey($target.Value)) { $permIndex[$target.Value].ToArray() } else { @() }
                                } else {
                                    try { $current = @($authManager.RetrieveEntityPermissions($target, $false)) } catch { $current = @() }
                                }
                            }
                            foreach ($p in $perms) {
                                $label = "$($p.Principal) as '$($p.Role)' on $(Format-Path $path)"
                                if (-not $roleIdByName.ContainsKey($p.Role)) {
                                    Write-Log "Skipped permission $label`: role not present on this vCenter (import it first, e.g. with VIRoleManager)." -Level WARNING
                                    $stats.PermSkip++
                                    continue
                                }
                                $roleId = $roleIdByName[$p.Role]
                                $already = @($current | Where-Object {
                                    $null -ne $_ -and $_.Principal -eq $p.Principal -and $_.RoleId -eq $roleId -and [bool]$_.Propagate -eq [bool]$p.Propagate
                                })
                                if ($already.Count -gt 0) {
                                    $stats.PermPresent++
                                    continue
                                }
                                if ($DryRun -or $target -is [string]) {
                                    Write-Log "[DryRun] Would set permission $label"
                                    $stats.PermSet++
                                    continue
                                }
                                try {
                                    $perm = New-Object VMware.Vim.Permission
                                    $perm.Principal = $p.Principal
                                    $perm.Group     = [bool]$p.Group
                                    $perm.RoleId    = $roleId
                                    $perm.Propagate = [bool]$p.Propagate
                                    # vCenter keeps one permission per principal per entity:
                                    # setting one replaces what that principal had here (#22)
                                    $replaced = @($current | Where-Object { $null -ne $_ -and $_.Principal -eq $p.Principal })[0]
                                    $authManager.SetEntityPermissions($target, [VMware.Vim.Permission[]]@($perm))
                                    Write-Log "Set permission $label" -Level SUCCESS
                                    $stats.PermSet++
                                    if ($script:UndoJournal) {
                                        $was = $null
                                        if ($replaced) {
                                            $wasRole = @($authManager.RoleList | Where-Object { $_.RoleId -eq $replaced.RoleId })[0]
                                            $was = [pscustomobject]@{
                                                Role      = if ($wasRole) { $wasRole.Name } else { "roleId:$($replaced.RoleId)" }
                                                RoleId    = [int]$replaced.RoleId
                                                Group     = [bool]$replaced.Group
                                                Propagate = [bool]$replaced.Propagate
                                            }
                                        }
                                        $script:UndoJournal.Permissions.Add([pscustomobject]@{
                                            FolderType = $t
                                            Path       = @($path)
                                            FolderId   = $target.Value
                                            Principal  = $p.Principal
                                            Group      = [bool]$p.Group
                                            Role       = $p.Role
                                            RoleId     = $roleId
                                            Propagate  = [bool]$p.Propagate
                                            Replaced   = $was
                                        })
                                    }
                                } catch {
                                    Add-RunFailure -Action 'Set permission' -Name $label -Reason "$(Get-FailReason $_) (check that the principal exists in this vCenter's identity source)"
                                    $stats.PermFail++
                                }
                            }
                        }
                    }
                }

                Complete-Progress -Id 2
                Complete-Progress -Id 1

                if ($script:UndoJournal) {
                    $j = $script:UndoJournal
                    if (($j.Folders.Count + $j.Moves.Count + $j.Permissions.Count) -gt 0) {
                        Save-UndoJournal
                        Write-Log "Undo journal: $($script:UndoJournalPath) ($($j.Folders.Count) folder(s) created, $($j.Moves.Count) object(s) moved, $($j.Permissions.Count) permission(s) set; undo with -Mode Revert)" -Level SUCCESS
                    } else {
                        Write-Log 'Nothing changed, so no undo journal was written.'
                    }
                }

                if ($Csv) {
                    $safeTarget = $targetDc.Name -replace '[\\/:*?"<>|]', '_'
                    $csvPath    = Join-Path $fileChoice.DirectoryName ("{0}_target-{1}.csv" -f [System.IO.Path]::GetFileNameWithoutExtension($fileChoice.Name), $safeTarget)
                    @($placementRows) | Sort-Object FolderType, Path, Name | Export-Csv -Path $csvPath -NoTypeInformation -Encoding UTF8
                    Write-Log "Target placement list: $csvPath ($($placementRows.Count) object(s); TargetFolderId is the folder ID on $vCenterServer)" -Level SUCCESS
                    if ($DryRun) { Write-Log 'Dry run: folders that do not exist yet have no TargetFolderId; run the import without -DryRun (with -MoveObjects:$false) to get them.' -Level WARNING }
                }

                # Summaries (#10): red with failures, yellow with only skips, green otherwise.
                # Objects not found in the target are normal during a migration (not moved
                # yet), so they don't colour the line; they are listed in the log file.
                $verb = if ($DryRun) { 'would be ' } else { '' }
                Write-RunSummary -Line "Folders: $($stats.Created) ${verb}created, $($stats.Existing) already present, $($stats.FolderFail) failed." `
                    -Failed $stats.FolderFail -Actions 'Create folder'
                if ($MoveObjects) {
                    Write-RunSummary -Line "Objects: $($stats.Moved) ${verb}moved, $($stats.InPlace) already in place, $($stats.NotFound) not found in target, $($stats.Ambiguous) ambiguous name, $($stats.NotMovable) not directly in a folder, $($stats.MoveSkip) skipped (folder missing), $($stats.MoveFail) failed." `
                        -Failed $stats.MoveFail -Skipped ($stats.Ambiguous + $stats.NotMovable + $stats.MoveSkip) -Actions 'Move'
                    if ($stats.NotFound -gt 0) { Write-Log 'Objects not found in the target are listed in the log file.' }
                }
                if ($ApplyPermissions) {
                    Write-RunSummary -Line "Permissions: $($stats.PermSet) ${verb}set, $($stats.PermPresent) already present, $($stats.PermRoot) on hidden root folders skipped (listed in the log file), $($stats.PermSkip) skipped (role or folder missing), $($stats.PermFail) failed." `
                        -Failed $stats.PermFail -Skipped $stats.PermSkip -Actions 'Set permission'
                }
                if ($DryRun) { Write-Log 'Dry run: nothing was changed.' -Level WARNING }
            }
        }
    }
}

# =============================================================================
# REVERT (#22): undo an import from its undo journal
# =============================================================================
# Order (decided 2026-11-25): permissions back, objects back to their original
# folder (only when still in the folder the import put them in), created
# folders removed only when empty, deepest first. A folder with content stays.
if ($Mode -eq 'Revert') {
    Write-Log '--- REVERT MODE ---'
    $journalFile = $null
    if ($importFile) {
        $journalFile = $importFile
    }
    elseif (-not (Test-Path -Path $BackupDirectory)) {
        Write-Log "Backup directory does not exist: $BackupDirectory" -Level ERROR
    }
    else {
        $allUndo = @(Get-ChildItem -Path $BackupDirectory -Filter "*$undoSuffix" -File | Sort-Object LastWriteTime -Descending)
        if ($UndoFile) {
            $pattern = if ($UndoFile -like '*.json') { $UndoFile } else { "$UndoFile$undoSuffix" }
            $hits = @($allUndo | Where-Object { $_.Name -like $pattern })
            if ($hits.Count -eq 0) { Write-Log "No undo journal matches '$UndoFile' in '$BackupDirectory'." -Level ERROR }
            else {
                $journalFile = $hits[0]
                if ($hits.Count -gt 1) { Write-Log "'$UndoFile' matches $($hits.Count) journals; using the newest: $($journalFile.Name)" -Level WARNING }
            }
        }
        elseif ($allUndo.Count -eq 0) {
            Write-Log "No undo journals (*$undoSuffix) in '$BackupDirectory'. Only imports made with version 1.9.0 or later can be reverted." -Level WARNING
        }
        else {
            $items = @($allUndo | ForEach-Object { [pscustomobject]@{ Label = "$($_.Name)  ($($_.LastWriteTime.ToString('yyyy-MM-dd HH:mm')))"; Item = $_ } })
            $pick  = Select-SingleItem -Items $items -DisplayProperty 'Label' -Title 'Select the import to REVERT (newest first)' -Filter
            if ($pick) { $journalFile = $pick.Item }
        }
    }

    $journal = $null
    if ($journalFile) {
        try {
            $journal = Get-Content -Path $journalFile.FullName -Raw | ConvertFrom-Json
            if (-not ($journal.PSObject.Properties.Name -contains 'Kind') -or $journal.Kind -ne 'UndoJournal') {
                Add-RunFailure -Action 'Read' -Name $journalFile.Name -Reason 'not a VIFolderManager undo journal'
                $journal = $null
            }
        } catch {
            Add-RunFailure -Action 'Read' -Name $journalFile.Name -Reason $_.Exception.Message
            $journal = $null
        }
    }

    $dcView = $null
    if ($journal) {
        Write-Log "Undo journal: $($journalFile.FullName) (import of $($journal.ExportFile) into datacenter '$($journal.Datacenter)' on $($journal.vCenter), $($journal.CreatedAt))"
        # MoRef IDs only mean something on the vCenter that made them
        $myUuid = $serviceInstance.Content.About.InstanceUuid
        if ($journal.vCenterInstanceUuid -and $journal.vCenterInstanceUuid -ne $myUuid) {
            Write-Log "This journal belongs to another vCenter ($($journal.vCenter)); connect to that one to revert it." -Level ERROR
            $script:RunFailures.Add([pscustomobject]@{ Action = 'Read'; Name = $journalFile.Name; Reason = 'other vCenter' })
        }
        else {
            $dcView = @(Get-DatacenterViews | Where-Object { $_.MoRef.Value -eq $journal.DatacenterId })[0]
            if (-not $dcView) {
                Write-Log "Datacenter '$($journal.Datacenter)' ($($journal.DatacenterId)) no longer exists on $vCenterServer." -Level ERROR
                $script:RunFailures.Add([pscustomobject]@{ Action = 'Read'; Name = $journalFile.Name; Reason = 'datacenter gone' })
            }
            elseif ($journal.PSObject.Properties.Name -contains 'RevertedAt') {
                Write-Log "This import was already reverted on $($journal.RevertedAt); running it again only redoes what is still left." -Level WARNING
            }
        }
    }

    if ($dcView) {
        $jFolders = @($journal.Folders | Where-Object { $null -ne $_ })
        $jMoves   = @($journal.Moves | Where-Object { $null -ne $_ })
        $jPerms   = @($journal.Permissions | Where-Object { $null -ne $_ })
        Write-Log "The import set $($jPerms.Count) permission(s), moved $($jMoves.Count) object(s) and created $($jFolders.Count) folder(s)."

        $proceed = $true
        if ($UndoFile -and -not $DryRun) {
            Write-Log 'Unattended revert (-UndoFile given): no Proceed question.'
        }
        elseif (-not $DryRun) {
            $answer = Read-Input "  Revert this import in datacenter '$($dcView.Name)'? (y/N)"
            if ($answer -notmatch '^[Yy]') { Write-Log 'Revert cancelled by user.' -Level WARNING; $proceed = $false }
        }

        if ($proceed) {
            $rs = @{ PermUndone = 0; PermRestored = 0; PermChanged = 0; PermGone = 0; PermFail = 0
                     Moved = 0; MoveChanged = 0; MoveGone = 0; MoveFail = 0
                     FolderRemoved = 0; FolderNotEmpty = 0; FolderGone = 0; FolderFail = 0 }
            $roleIdByName = @{}
            foreach ($r in $authManager.RoleList) { $roleIdByName[$r.Name] = [int]$r.RoleId }
            $index = Get-FolderIndex -DatacenterView $dcView

            # 1. Permissions, last set first
            $pNo = 0
            for ($i = $jPerms.Count - 1; $i -ge 0; $i--) {
                $jp = $jPerms[$i]; $pNo++
                $label = "$($jp.Principal) as '$($jp.Role)' on $(Format-Path (ConvertTo-PathArray $jp.Path))"
                Show-Progress -Id 1 -Activity 'Reverting permissions' -Index $pNo -Total $jPerms.Count -Item $label
                if (-not $index.ContainsKey($jp.FolderId)) { $rs.PermGone++; Write-Log "Skipped permission ${label}: the folder no longer exists." -FileOnly; continue }
                $ref = $index[$jp.FolderId].MoRef
                try { $now = @($authManager.RetrieveEntityPermissions($ref, $false) | Where-Object { $null -ne $_ -and $_.Principal -eq $jp.Principal })[0] }
                catch { $now = $null }
                if (-not $now) { $rs.PermGone++; Write-Log "Skipped permission ${label}: no longer set." -FileOnly; continue }
                if ($now.RoleId -ne $jp.RoleId -or [bool]$now.Propagate -ne [bool]$jp.Propagate) {
                    $rs.PermChanged++
                    Write-Log "Skipped permission ${label}: changed since the import, left as it is." -Level WARNING
                    continue
                }
                $was = $jp.Replaced
                if ($was) {
                    $wasRoleId = if ($roleIdByName.ContainsKey($was.Role)) { $roleIdByName[$was.Role] } else { [int]$was.RoleId }
                    $wasLabel  = "$($jp.Principal) as '$($was.Role)' on $(Format-Path (ConvertTo-PathArray $jp.Path))"
                    if ($DryRun) { Write-Log "[DryRun] Would put back permission $wasLabel (replaced by the import)"; $rs.PermRestored++; continue }
                    try {
                        $perm = New-Object VMware.Vim.Permission
                        $perm.Principal = $jp.Principal
                        $perm.Group     = [bool]$was.Group
                        $perm.RoleId    = $wasRoleId
                        $perm.Propagate = [bool]$was.Propagate
                        $authManager.SetEntityPermissions($ref, [VMware.Vim.Permission[]]@($perm))
                        Write-Log "Put back permission $wasLabel" -Level SUCCESS
                        $rs.PermRestored++
                    } catch {
                        Add-RunFailure -Action 'Revert permission' -Name $wasLabel -Reason (Get-FailReason $_)
                        $rs.PermFail++
                    }
                }
                else {
                    if ($DryRun) { Write-Log "[DryRun] Would remove permission $label"; $rs.PermUndone++; continue }
                    try {
                        $authManager.RemoveEntityPermission($ref, $jp.Principal, [bool]$now.Group)
                        Write-Log "Removed permission $label" -Level SUCCESS
                        $rs.PermUndone++
                    } catch {
                        Add-RunFailure -Action 'Revert permission' -Name $label -Reason (Get-FailReason $_)
                        $rs.PermFail++
                    }
                }
            }
            Complete-Progress -Id 1

            # 2. Objects back to their original folder, last moved first
            $objById = @{}
            if ($jMoves.Count -gt 0) {
                foreach ($mt in @($jMoves | ForEach-Object { $_.Type } | Select-Object -Unique)) {
                    foreach ($v in @(Get-View -Server $viConn -ViewType $mt -SearchRoot $dcView.MoRef -Property Name, Parent)) { $objById[$v.MoRef.Value] = $v }
                }
            }
            $mNo = 0
            for ($i = $jMoves.Count - 1; $i -ge 0; $i--) {
                $jm = $jMoves[$i]; $mNo++
                $back  = if ($null -ne $jm.FromPath) { Format-Path (ConvertTo-PathArray $jm.FromPath) } else { "folder $($jm.FromFolderId)" }
                $label = "$($jm.Type) '$($jm.Name)' back to $back"
                Show-Progress -Id 1 -Activity 'Moving objects back' -Index $mNo -Total $jMoves.Count -Item $jm.Name
                if (-not $objById.ContainsKey($jm.Id)) { $rs.MoveGone++; Write-Log "Skipped ${label}: the object is no longer in this datacenter." -FileOnly; continue }
                $obj = $objById[$jm.Id]
                if ($null -eq $obj.Parent -or $obj.Parent.Value -ne $jm.ToFolderId) {
                    $rs.MoveChanged++
                    Write-Log "Skipped ${label}: moved since the import (no longer in $(Format-Path (ConvertTo-PathArray $jm.ToPath))), left where it is." -Level WARNING
                    continue
                }
                if (-not $index.ContainsKey($jm.FromFolderId)) {
                    $rs.MoveGone++
                    Write-Log "Skipped ${label}: the original folder no longer exists." -Level WARNING
                    continue
                }
                if ($DryRun) { Write-Log "[DryRun] Would move $label"; $rs.Moved++; continue }
                try {
                    $index[$jm.FromFolderId].MoveIntoFolder([VMware.Vim.ManagedObjectReference[]]@($obj.MoRef))
                    Write-Log "Moved $label" -Level SUCCESS
                    $rs.Moved++
                } catch {
                    Add-RunFailure -Action 'Revert move' -Name $label -Reason (Get-FailReason $_)
                    $rs.MoveFail++
                }
            }
            Complete-Progress -Id 1

            # 3. Created folders, deepest first, only when empty. In a dry run
            # the objects that would move back count as gone.
            $leaving = @{}
            if ($DryRun) {
                foreach ($jm in $jMoves) {
                    if ($objById.ContainsKey($jm.Id) -and $null -ne $objById[$jm.Id].Parent -and $objById[$jm.Id].Parent.Value -eq $jm.ToFolderId -and $index.ContainsKey($jm.FromFolderId)) { $leaving[$jm.Id] = $true }
                }
            }
            else {
                # Re-read the folders: the moves above changed their content
                $index = Get-FolderIndex -DatacenterView $dcView
            }
            $removed = @{}
            $ordered = @($jFolders | Sort-Object { @(ConvertTo-PathArray $_.Path).Count } -Descending)
            $fNo = 0
            foreach ($jf in $ordered) {
                $fNo++
                $label = "$($jf.FolderType):$(Format-Path (ConvertTo-PathArray $jf.Path))"
                Show-Progress -Id 1 -Activity 'Removing created folders (empty ones only)' -Index $fNo -Total $ordered.Count -Item $label
                if (-not $index.ContainsKey($jf.Id)) { $rs.FolderGone++; Write-Log "Skipped folder ${label}: no longer exists." -FileOnly; continue }
                $fv   = $index[$jf.Id]
                $left = @($fv.ChildEntity | Where-Object { $null -ne $_ -and -not $removed.ContainsKey($_.Value) -and -not $leaving.ContainsKey($_.Value) })
                if ($left.Count -gt 0) {
                    $rs.FolderNotEmpty++
                    Write-Log "Kept folder ${label}: not empty ($($left.Count) item(s) in it)." -Level WARNING
                    continue
                }
                if ($DryRun) { Write-Log "[DryRun] Would remove empty folder $label"; $rs.FolderRemoved++; $removed[$jf.Id] = $true; continue }
                try {
                    # Last check right before the remove: Destroy takes everything inside with it
                    $fresh = Get-View -Server $viConn -Id $fv.MoRef -Property Name, ChildEntity
                    if (@($fresh.ChildEntity | Where-Object { $null -ne $_ }).Count -gt 0) {
                        $rs.FolderNotEmpty++
                        Write-Log "Kept folder ${label}: not empty." -Level WARNING
                        continue
                    }
                    $fresh.Destroy()
                    Write-Log "Removed empty folder $label" -Level SUCCESS
                    $rs.FolderRemoved++
                    $removed[$jf.Id] = $true
                } catch {
                    Add-RunFailure -Action 'Remove folder' -Name $label -Reason (Get-FailReason $_)
                    $rs.FolderFail++
                }
            }
            Complete-Progress -Id 1

            if (-not $DryRun) {
                # Mark the journal, so a second revert says so
                try {
                    $journal | Add-Member -NotePropertyName RevertedAt -NotePropertyValue (Get-Date -Format 'o') -Force
                    ConvertTo-Json -InputObject $journal -Depth 6 | Set-Content -Path $journalFile.FullName -Encoding UTF8
                } catch {
                    Write-Log "Could not mark the journal as reverted: $($_.Exception.Message)" -Level WARNING
                }
            }

            $verb = if ($DryRun) { 'would be ' } else { '' }
            Write-RunSummary -Line "Permissions: $($rs.PermUndone) ${verb}removed, $($rs.PermRestored) ${verb}put back, $($rs.PermChanged) changed since the import (left), $($rs.PermGone) already gone, $($rs.PermFail) failed." `
                -Failed $rs.PermFail -Skipped $rs.PermChanged -Actions 'Revert permission'
            Write-RunSummary -Line "Objects: $($rs.Moved) ${verb}moved back, $($rs.MoveChanged) moved since the import (left), $($rs.MoveGone) gone or original folder gone, $($rs.MoveFail) failed." `
                -Failed $rs.MoveFail -Skipped $rs.MoveChanged -Actions 'Revert move'
            Write-RunSummary -Line "Folders: $($rs.FolderRemoved) ${verb}removed, $($rs.FolderNotEmpty) kept (not empty), $($rs.FolderGone) already gone, $($rs.FolderFail) failed." `
                -Failed $rs.FolderFail -Skipped $rs.FolderNotEmpty -Actions 'Remove folder'
            if ($DryRun) { Write-Log 'Dry run: nothing was changed.' -Level WARNING }
        }
    }
}

# =============================================================================
# DISCONNECT
# =============================================================================
Write-Log 'Disconnecting from vCenter...'
Disconnect-VIServer -Server $viConn -Confirm:$false
if ($script:RunFailures.Count -gt 0) {
    Write-Log "===== Script finished with $($script:RunFailures.Count) failure(s); see the summary above =====" -Level ERROR
    Write-Host "`n  Log file: $LogFile`n" -ForegroundColor DarkGray
    $script:LogWriter.Dispose()
    exit 1
}
Write-Log '===== Script finished =====' -Level SUCCESS
Write-Host "`n  Log file: $LogFile`n" -ForegroundColor DarkGray
$script:LogWriter.Dispose()
# Compare (#23): exit code 3 when the export and the target differ
if ($Mode -eq 'Compare' -and $script:CompareDiffs -gt 0) { exit 3 }
