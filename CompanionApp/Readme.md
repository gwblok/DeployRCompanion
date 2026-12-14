# DeployR Companion App

Create applications, manage content, and import community step definitions into
a local or remote DeployR server from Windows. Two editions share the same
PowerShell 7 worker and settings: a native WinUI 3 application and the original
PowerShell/WPF application. Both run without an app installer.

## Rebranding and existing data

Both editions now use `%ProgramData%\DeployRCompanion`; executables, scripts,
launchers, and release ZIPs use the Companion name. The source app is under
`CompanionApp`, and the GitHub repository is
[DeployRCompanion](https://github.com/gwblok/DeployRCompanion).

To keep data from the previous edition:

1. Close both app editions. Ensure the new data directory does not already exist:
   migration refuses to merge or overwrite an existing destination.
2. In PowerShell 7, review the migration:

   ```powershell
   .\Migrate-CompanionData.ps1 -WhatIf
   ```

3. Run `.\Migrate-CompanionData.ps1`. Write access to the old directory and
   destination parent is required; use an elevated terminal if needed.
4. Start DeployR Companion and verify your server, client, and Office profiles.
   Application and step-definition selections start fresh each launch.

The migration moves the existing data directory without copying large downloads.
Saved paths under that directory are updated; custom paths elsewhere and encrypted
passcodes are preserved. Decryption still requires the same Windows user/computer.
If migration fails, the error is explicit and the directory move is rolled back.
The previous data-directory name remains only in the migration tool for compatibility.
Historical release archives are preserved unchanged.

## WinUI 3 edition

The native edition has Fluent navigation, light/dark/system themes, a searchable
multi-select catalog, a selected-step details pane, native conflict dialogs, and
a collapsible activity drawer. Navigation adapts to the window width.
Scripts and Task Sequences remain explicitly marked as coming soon.

### Scheduled application updates

The native **Scheduled Tasks** page manages server-local Windows Task Scheduler
jobs under `\DeployRMarket\`. Companion does not need to remain open, and no user
needs to be logged in. This does not schedule deployments or activate content.

Prerequisites: run Companion **as administrator on the DeployR server**, with
PowerShell 7 installed at `%ProgramFiles%\PowerShell\7\pwsh.exe`, the DeployR client
module in its standard Program Files location, registry connection settings, and
access to the applications' vendor release/download endpoints. The runner uses
Local SYSTEM and the local registry passcode, not saved user credentials or the
selected server profile. It does not change server authentication settings.

1. Create the applications manually in DeployR first. Each must be a folder-type
   Application with a completed upload and a recognized numeric application build.
   The uploaded version needs its architecture tag (`x64`, `x86`, or `arm64`).
   Firefox/Thunderbird also need a matching tag such as `Language:en-US`.
   New Companion uploads add this language tag; use **Bulk edit content** to
   label older versions after verifying their language.
2. Open **Scheduled Tasks**, select **New job**, and give the job a name.
   Choose applications, architecture/language, daily or weekly timing in the
   server's local time zone, and completed-run retention (1-365 days; default 30).
3. Select **Save job (disabled)** and confirm. Initial supported application names
   are resolved to existing content GUIDs. Duplicate/missing names or incompatible
   variants are rejected. Later runs use those GUIDs, even if an item is renamed;
   deleted items are never silently recreated.
4. Select the saved job and **Verify SYSTEM**. A temporary, on-demand SYSTEM task
   checks registry/module access, DeployR connectivity, required capture/upload
   commands, matching completed content, and vendor release lookups without
   downloading or changing applications. It is removed afterward.
   This is a read-only check, not proof of upload write authorization; the first
   real update verifies the upload and reports any authorization failure.
5. After verification succeeds, select **Enable**. Use **Run now** for a first
   monitored run. Editing and saving a job replaces its task in a disabled state
   and requires verification again. Unsaved editor changes do not affect a task.

For each application, a run compares the latest stable vendor release against
completed uploads of the configured architecture/language. Same/older builds
are skipped before downloading. Newer installers are downloaded and validated
using the existing application pipeline, then uploaded as **new versions In
Development**. Existing active versions, deployment references, item names,
and existing item/version tags are preserved. Installers are not executed locally.
There is deliberately no unattended version-1 overwrite or automatic activation.

The page shows configured applications, scheduler state, last/next execution,
Task Scheduler result codes, the newest 100 reports for the selected job, per-app
results/errors, and the 15 most recent updates from the last seven days. It refreshes
every 15 seconds while visible. Use **Open logs** or **Open selected run log** for
details. **Disable**, **Stop**, and **Delete** are available; stopping does not roll
back completed server changes and can leave an incomplete upload. Deleting a job
removes its task/configuration but retains content and historical logs.

Jobs and logs are separate from regular app settings and application selections:

- `%ProgramData%\DeployRCompanionAutomation\Jobs`: saved job definitions, no passcodes.
- `%ProgramData%\DeployRCompanionAutomation\Runs\<job-id>\<run-id>`:
  `report.json`, `activity.log`, worker operation files, and downloaded payloads.
- `%ProgramData%\DeployRCompanionAutomation\Management`: configuration-check diagnostics.
- `%ProgramData%\DeployRCompanionAutomation\runner-errors.log`: runner startup errors.
- `%ProgramFiles%\DeployRCompanionAutomation\<content-hash>`: stable, versioned
  runner installations, independent of the extracted portable ZIP's location.

These are administrator/SYSTEM-managed paths; writable/untrusted code locations
and links/junctions are rejected. Old `%ProgramData%\DeployRMarket` app data is
not adopted or changed. Completed run folders and their downloads are pruned on
subsequent runs using the job's retention setting; the current SYSTEM verification
is retained so log cleanup does not invalidate an enabled job. Unfinished runs,
deleted-job history, management diagnostics, and old runner installations are
retained for review rather than automatically removed.

Jobs cannot overlap: each task ignores duplicate starts and the runner also takes
a cross-job lock. A busy runner returns a visible result instead of updating
concurrently. Missed starts run when available; failed tasks retry up to twice,
15 minutes apart. Runs time out after 110 minutes (Task Scheduler hard limit:
two hours). Unattended worker descendants are contained so terminating the runner
does not leave an upload worker running. Individual application failures do not
prevent other applications from being checked; partial failures return nonzero.
Scheduler exit codes are `0` success/no changes, `1` failure/partial failure,
`2` cancellation/timeout, and `3` another job running.

If verification fails, inspect the selected report and Task Scheduler last result.
Check trusted server certificates and vendor internet access under SYSTEM, not
just your signed-in account. Resolve authorization failures through supported
DeployR configuration; Companion does not bypass authentication. Saving a job
requires the complete portable release's `Runner` folder. Installed runner versions
are not overwritten while tasks are running.

### Support

The native edition's **Support** page sits immediately above **Settings** in the
navigation pane. It links to the Companion and DeployR GitHub repositories and
lists the public HTTPS hosts used for catalog access,
application release checks/downloads, and Office package creation. All support
is provided by the community. Log issues on [GitHub](https://github.com/gwblok/DeployRCompanion/issues);
ask for help in [r/DeployR](https://www.reddit.com/r/DeployR) or the
[2Pint community on WinAdmins Discord](https://discord.gg/winadmins). DeployR and StifleR Dashboard hosts are environment-specific and are shown by
the URLs configured in **Settings**. Application uploads on the DeployR server
use its authenticated DeployR API; remote application uploads use the StifleR
Dashboard and prompt for credentials after confirmation. The server's
**Bypass local authentication** setting does not apply to remote requests, so a
403 on upload indicates an authorization failure. Office uploads also use the
StifleR Dashboard.
setup and downloaded installers can contact additional CDN endpoints; use the
linked Microsoft 365 endpoint list and your
organization's network logs for the complete allowlist. URLs embedded in
imported step definitions are outside the Companion app's own network requests.
For official guidance, see the
[DeployR product documentation](https://documentation.2pintsoftware.com/deployr).

### Create or update applications

The **Applications** page provides expandable cards for Firefox, Thunderbird,
Notepad++, VLC Media Player, 7-Zip, Jiffshot, Paint.NET, OBS Studio, and VS Code.
The initial catalog follows the applications in the
[application-generation script](https://github.com/2pintsoftware/2Pint-DeployR/blob/main/Automation/Generate-AppContentItems.ps1)
in the separate 2Pint-DeployR repository; that script is not executed by the app.

1. Configure the DeployR API URL in **Settings** and select **Connect**. Application
   checks use this authenticated DeployR connection. Uploads on the DeployR
   server also use it; uploads from another system prompt for StifleR Dashboard
   credentials and use the Dashboard URL configured in **Settings**.
2. Open **Applications** or select **Refresh versions**. Each card shows the
   successfully uploaded version and last update from DeployR, the latest online
   version, and whether it is missing, current, or needs an update. Online checks
   query vendor metadata without downloading installers; they also work while
   disconnected. Unknown uploaded versions and failed lookups are shown explicitly.
3. Expand a card to choose its supported architecture, Mozilla language (when
   applicable), and separate **Content item tags** and **Version tags**. These
   fields load the content item's tags and version 1's tags from DeployR; if
   version 1 is absent, version tags come from the latest uploaded version. These
   settings, batch-selection checkboxes, and upload preferences last only for the
   current app session and reset on relaunch. Existing server tags load again from
   DeployR when connected. Changing architecture/language invalidates the displayed
   online version; refresh to check again.
4. Use a card's **Review and create/update**, or check multiple cards and select
   **Review selected applications**. A fresh DeployR preflight and online lookup
   precede confirmation. After confirmation, remote systems prompt for Dashboard
   credentials; credentials are not saved.
   Same or older versions are skipped without downloading. When existing content
   has no recognizable numeric version description, a confirmed upload is allowed.
5. Review the proposed actions. By default, uploads create or overwrite **version 1**;
   check **Create a new version instead of overwriting version 1** per app to keep
   version 1 and create another version. Other versions are unchanged. Downloads
   are retained under the configured download folder's `Applications` subfolder.
   On the DeployR server, Windows DISM creates a WIM for upload through DeployR;
   remote systems upload the prepared installer files through the Dashboard.
   Installers are not executed locally. Paint.NET's archive is extracted for MSI
   installation, and HTML/DOS-only EXE downloads are rejected.
6. Review and activate successful uploads under **Your DeployR server > Content items**.
   Versions remain in development with their silent installation command and an
   `Application version: ...` description. Existing content-item and version tags
   are loaded into their respective fields. On upload, each field replaces the
   user tags on that target, so removing a tag removes it; **Windows** and the
   selected architecture are always added automatically to both.

Downloads require an HTTPS vendor/release source and a matching published SHA-256
digest, or a valid expected-publisher signature when no digest is published.
Internet access and sufficient local/server space are required. Vendor naming
changes, missing architecture-specific assets, or public GitHub API rate limits
cause explicit lookup errors; retry refresh when appropriate. Application uploads
also require Windows' `New-WindowsImage` DISM command. The connected DeployR
identity must have permission to create and update content items and versions;
a successful read-only connection does not imply write access. These checks do
not prove that every installer works in every task sequence: validate licensing,
supported Windows versions, and silent installation in your environment.

Batch uploads run sequentially. A failed upload is reported on its card, and
remaining apps continue; preflight failures abort before any uploads. Completed
changes are not rolled back. Build comparisons are version-only, so changing tags,
language, or architecture at the same version does not force re-upload. Use the
existing bulk content editor for tag-only changes to already-current content.

### Build an offline Office application

The **Office** page downloads the current Microsoft Office Deployment Tool (ODT),
uses it to download Office files, and uploads a folder-type Application through
the StifleR Dashboard. You need internet access, enough local space for the
download, server space for packaging, and a dashboard account permitted to
create and upload content. Office downloads can be several gigabytes.

1. In **Settings**, enter the HTTPS StifleR Dashboard URL for the intended
   DeployR server, for example `https://server.example:9000/Dashboard`. Choose an Office working folder if the default
   `%ProgramData%\DeployRCompanion\Office` is not suitable. Files are retained
   in a unique subfolder for each attempt, including failed or cancelled attempts.
2. Open **Office**. Choose **Default**, **Variant 1**, **Variant 2**, or
   **Variant 3** from **Office Apps**, then choose
   a Microsoft 365 suite, optional Visio, Project, and Access Runtime products,
   architecture, update channel, primary language, and any additional language
   IDs. Select app-exclusion checkboxes and the display, license acceptance, and
   MSI-removal settings. Office license acceptance defaults to checked.
   Alternatively, import an XML
   exported from the [Office Customization Tool](https://config.office.com/deploymentsettings);
   imported XML takes precedence over the page's common settings.
   The default application name is **Microsoft Office 365**.
   Each variant keeps its own complete set of Office selections, including the
   XML path, separate **Content item tags** and **Version tags**, and upload-version
   preference. Variant names default to
   **Microsoft Office 365 variant 1** (and similarly for 2 and 3). Edit
   **Variant name suffix** to customize the part after **Microsoft Office 365**;
   clearing it restores the numbered default. The displayed application name is
   read-only. The selected profile is remembered across launches, and existing
   Office settings become the Default profile. Use distinct suffixes: these are
   separate installers/content items, not versions of one content item. Renaming
   a suffix targets the new name on the next upload; it does not rename or delete
   existing server items.
   When connected to DeployR, the status panel automatically checks the matching
   content item when you open the page or connect from it. It shows whether the
   item exists, its last-modified time (in local time, converting DeployR's
   Unix-second timestamps or ISO dates), and the highest build
   recorded on successfully uploaded versions. Below it, Microsoft's public
   release metadata supplies the latest build for the selected channel without
   downloading Office. Imported XML selects the channel; a pinned XML version is
   displayed separately from the latest online build.
   Use **Refresh status** after changing the name, channel, or XML path, or after
   an upload. Missing build/date metadata is shown as unknown/not recorded, and
   lookup failures are explicitly displayed. This read-only check uses your
   connected DeployR API session, not the independently configured Dashboard
   upload destination; ensure both settings refer to the intended server.
3. Choose **Review and build Office application** and enter your dashboard AD
   credentials when prompted. Credentials are not saved. By default, uploads
   overwrite version 1 (or create it if missing), leaving other versions unchanged.
   Check **Create a new version instead of overwriting version 1** to retain
   version 1 and upload a new version. If the name already exists,
   review its ID and explicitly confirm the selected operation. Duplicate names
   and existing items that are not folder-type Applications are rejected.
4. Confirm the download and upload. The app verifies the ODT's Microsoft signature,
   extracts it silently, runs `setup.exe /download`, and uploads the folder's
   files. The server creates the WIM; the app does not capture one locally.
   Silent ODT extraction accepts the ODT license. The separate
   Office installation license setting is controlled by the configuration XML.
5. In **Your DeployR server > Content items**, review and activate the new
   in-development version when ready. Its installation command is
   `setup.exe /configure configuration.xml`.
   The content item and uploaded version descriptions include the build number
   detected from the downloaded `Office\Data` folders. After a successful upload,
   the item description reflects the most recently uploaded build; other version
   descriptions are unchanged.

Before downloading, the app checks Microsoft's public Office release metadata for
the configured channel (or the explicit `Version` in imported XML) and compares it
with build numbers recorded on successfully uploaded versions of the matching item.
The review dialog shows when a newer build is available. Same or older builds skip
the download and upload; the worker repeats the comparison after downloading to
avoid uploading a build that is no longer newer. This also applies when creating a
new version. If existing versions have no recognized build description, the app
cannot compare them and permits a confirmed upload. Release lookup requires internet
access and a recognized channel; lookup failures are reported rather than assumed
to mean an update is available.

Successful uploads add **Windows**, **x64** or **x86**, and the configuration's
explicit language IDs (including additional languages) to both the content item and
uploaded version, preserving existing tags. Additional **Content item tags** and
**Version tags** are saved separately per Office profile and added only to the
chosen target during an upload. Imported configurations must specify
an architecture and explicit language IDs for tagging. Existing server items are
not renamed automatically.

The dashboard URL selects the server receiving the Office application independently
of the DeployR API connection. Confirm it points to the intended environment.
Office page selections are saved as they change and restored the next time the
app opens, including the optional XML path. Clear that path to use the page's
settings instead of the imported XML.

The app removes the imported `Add` element's `SourcePath` and `DownloadPath` so
the package uses its local Office files; other imported settings are preserved.
For form-generated XML, the primary language is listed first for every product;
additional language IDs are comma-separated and duplicates are removed. Visio and
Project support fewer languages than Microsoft 365 Apps. In particular, they
do not support `en-GB`, `fr-CA`, or `es-MX`. Check Microsoft's
[Visio language list](https://support.microsoft.com/en-us/visio/display-languages-supported-in-the-visio-desktop-app)
and verify language and licensing compatibility before building. Volume-licensed
Visio and Project must use the same update channel as Microsoft 365 Apps. Excluding
OneDrive adds both `OneDrive` and `Groove` exclusions, including to additional
products; other exclusions apply to the Microsoft 365 suite.
Review the XML carefully: product keys and other settings are stored in the
working folder and uploaded to DeployR. Settings such as `MatchOS` or CDN
fallback may require extra files or network access on target machines; test
your configuration before deployment. An upload or cancellation may leave a
content item or empty version on the server. Check the activity log and server
before retrying; the downloaded files remain in the working folder.

The **Your DeployR server** navigation section becomes available after connecting.
It provides searchable lists of custom step definitions (excluding
read-only built-in definitions), content items, and Windows x64 boot images.
Selecting a content item loads its full metadata, including content-item tags
and tags for each version. Untagged items and versions display **None**.
Select a boot image to see its status, relative path, and certificate, drivers,
StifleR client, Windows recovery environment, and extra-files content references,
including assigned versions. Unassigned references show **Not set**; unresolved
content IDs are identified explicitly. Click an assigned boot-image content
reference to open and select that content item, including its item and version tags.
Each page loads live data when opened;
use **Refresh server** to reload changes made elsewhere. Disconnecting or changing
connection settings clears these views and disables their navigation entries.
Boot-image assignments remain read-only; these pages never regenerate images.

### Activate versions and bulk-edit content metadata

Content metadata updates require permission to edit the corresponding content
items/versions on the connected DeployR server. No content files are uploaded.

1. In **Content items**, select an item and choose **Activate version** beside
   the desired version. Review the confirmation before applying the status change.
2. For multiple changes, open **Bulk edit content**. This loads full metadata
   for each content item and can take longer on large servers.
3. Explicitly select **item tags** rows for content-item tags and **vN** rows
   for version tags/status. No versions are selected automatically. Changing
   the search filter or refreshing clears the selection.
4. Choose a version status (**Active**, **In development**, **Deprecated**, or
   no change) and/or a tag operation (**Add**, **Remove**, **Replace all**,
   **Clear all**, or no change). Enter tags separated by commas. Status changes
   apply only to selected version rows; tags apply to each selected row.
5. Choose **Review and apply**, review the server, exact targets, and changes,
   then confirm. Cancelling makes no server changes.

All selected targets are read and their affected fields checked before the first
write. If those fields changed since loading, refresh and review again. Unrelated
metadata and unselected versions are preserved. Writes are not transactional:
successful updates remain if another target fails, or the operation is cancelled.
Each write is read back to verify its affected fields. The notification and activity
log report updated, unchanged, and failed targets, including permission errors.
If a connection is interrupted, refresh to verify the server's actual state.

1. Run `Start-CompanionApp-WinUI.cmd` from this checkout after building, or launch
   `WinUI\artifacts\win-x64\DeployRCompanion.exe` directly.
2. Existing settings and optionally saved passcodes load from
   `%ProgramData%\DeployRCompanion`. The native edition uses the same Windows DPAPI
   format as the PowerShell edition. It starts disconnected.
3. Use **Settings** to configure your server and client. **Check client** reads
   the module manifest and the client engine DLL's file version without importing
   or executing the client. **Download client** requires starting the EXE as
   administrator.
4. Connect, select **Step definitions**, and refresh the catalog if necessary.
   Select rows with the checkboxes, then choose **Import selected**. Conflict
   decisions and import safeguards are enforced by the same worker as before.
5. Expand **Activity & operation log** for progress and diagnostic details.
   Errors are also displayed in the page's notification bar.

The x64 publish folder is self-contained for .NET and the Windows App SDK, but
**PowerShell 7 must still be installed and available as `pwsh.exe`**. Copy or ZIP
the **entire** publish folder, including its `Worker` subfolder and
`DeployRCompanion.pri`; copying just the EXE will not work. The initial release is
approximately 215 MB uncompressed because it includes its runtimes. Windows 11
is recommended; validation was performed on Windows 11 x64.
Dependency licenses and notices are included under `ThirdPartyNotices`; retain
them when redistributing the release.

The original `Start-CompanionApp.cmd` still launches the WPF edition. Avoid editing
settings in both editions simultaneously: they share one settings file.

### Build the native edition

Requires Windows x64, a .NET 10 SDK, and NuGet access. The project restores
Windows build tools from NuGet; a full Visual Studio installation is not needed.
From the `CompanionApp` directory:

```powershell
.\Build-WinUI.ps1
```

The build script prefers the SDK at
`%LOCALAPPDATA%\DeployRCompanion\BuildTools\dotnet\dotnet.exe`, if present, then
`dotnet.exe` on PATH. An explicit SDK can be selected with `-DotNetPath`.
The default publish output remains `WinUI\artifacts\win-x64`. Each successful
build also creates `WinUI\releases\1.0.YYMM.DDHH\DeployRCompanion-1.0.YYMM.DDHH-win-x64.zip`
and sets the application version to `1.0.YYMM.DDHH` using local build time
(for example, `1.0.2612.1210` for December 12, 2026 at 10 AM). Both output
directories are excluded from Git. The version has hourly precision: an existing
release is never overwritten, so wait until the next hour to build again.
An `-OutputDirectory` override must not overlap `WinUI\releases`.
Source Link is disabled because its current GitHub provider rejects this
repository's SHA-256 Git object IDs. This does not affect application behavior.

For packaging details, see Microsoft's
[self-contained Windows App SDK deployment guide](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/self-contained-deploy/deploy-self-contained-apps).

## Prerequisites

- Windows x64, PowerShell 7, and access to GitHub.
- A DeployR server reachable over HTTPS with a certificate trusted by Windows.
- Permission to import content items and step definitions on that server.
- The DeployR.Utility module from an installed DeployR client, or permission to
  run the app as administrator to download and extract the client from the server.

Client download uses the x64 client WIM exposed by the DeployR bootstrap content
endpoint. It can be hundreds of megabytes. The app extracts it without running the
bootstrap or starting a task sequence. HTTPS certificate validation is required;
the app does not independently verify the client package signature.

## Get started with the PowerShell/WPF edition

1. Copy the entire `CompanionApp` folder to the Windows computer and run
   `Start-CompanionApp.cmd`. If downloading the client, run the launcher as
   administrator. The app does not install PowerShell.
2. Open **Settings** and enter the server URL, for example
   `https://deployr.example.com:7281`. Choose the download folder and theme.
3. If the client is installed, check its DeployR.Utility module path. Otherwise,
   select **Download client** to download and extract it under
   `C:\ProgramData\DeployRCompanion\Clients\<ClientVersion>`. The folder name is read
   from the downloaded client assembly, not generated randomly. An existing
   folder with matching client and module versions is reused. The module path
   is updated on success.
4. Enter a passcode if required. To remember it on this computer, select
   **Save passcode to settings file** beside **Passcode**. This option is off by
   default; when enabled, the settings file contains only a Windows-encrypted
   value, not plaintext. Settings are saved when you close the app, select
   **Save settings**, or start a connection/import. Passcodes are never included
   in operation request files or logs.
   When left blank, DeployR.Utility uses its normal authentication flow; any
   console output from that flow is shown in **Activity**.
5. Select **Connect** above the tabs to authenticate and verify read access to
   the server's step-definition metadata. The indicator turns amber while
   connecting, green on success, or red on failure. Review **Activity** for errors.
6. On **Step Definitions**, select **Refresh catalog**, search if desired, and
   select one or more rows using Ctrl or Shift. Select **Import selected**, review
   the initial confirmation, and review any conflicts found by the server scan.

The app downloads the selected JSON exports and each unique referenced content
item and scans both content items and step definitions before any server writes.
Approved content items are imported first, followed by their step definitions.
If referenced content already has matching configuration, versions, sizes, and
hashes on the server, it is reused without a write. Local names, descriptions,
and tags are preserved; timestamps and counts are ignored in this comparison.
Changed or missing dependencies still require
content-item import permission; forbidden writes are not skipped.
Downloads remain in a new run folder under the configured download folder.
Review **Activity** for the result; imports that fail partway through may already
have changed server items.

## Import conflicts and overwrites

- **No matching GUID or name:** create a new item.
- **Matching GUID:** ask whether to overwrite that item. **Yes** updates the
  matching GUID directly; **No** skips it. The prompt shows both the incoming
  name and the server's existing name.
- **Same name, different GUID:** always ask separately, even when automatic
  overwriting is enabled. **Yes** continues using the incoming GUID and may
  produce duplicate names. Existing name-only matches are never overwritten
  or remapped. **No** skips the incoming item.
- **Unchanged referenced content:** reuse it without a write or overwrite prompt.
- **Cancel** on either conflict prompt cancels the entire import before any
  server changes. Skipping required content also skips its dependent step
  definitions. Content needed only by skipped steps is not imported.

**Always overwrite existing items** in Settings is off by default and is saved
between launches. It approves only GUID-based overwrites, not name-only
collisions. Activity distinguishes **Creating**, **Updating**, **Reusing**, and
**Skipping**, with totals at completion. Existing GUIDs use direct update calls
instead of deliberately failing a create request first.

The worker checks matches again after the dialogs close. If GUID/name matches
or content-reuse eligibility changed, no writes are made and you must scan
again. The server does not provide an atomic scan-and-import transaction;
changes made during the subsequent writes can still cause failure. New-item
creation never falls back to overwriting an item that appeared in the meantime.

## Connection and client status

The header shows whether DeployR.Utility is available in ProgramData or at an
external path, along with the module manifest version and client assembly
version. The path is available in the status tooltip. Missing or unreadable
modules are reported explicitly; unavailable version information is shown as
unknown rather than guessed. Downloaded clients have a `companion-client.json` tag
in their version folder containing the source server, download time, module
path, module version, and client version. Versions are read again from the local
files on launch, including clients downloaded by earlier app versions.

The app keeps an authenticated background PowerShell session alive until it
closes. After a successful connection, subsequent imports and Connect checks
reuse that session without calling the sign-in flow again. The connection is
verified with a read-only server operation before importing; if access has
expired or been revoked, the app reports the error and asks you to select
**Connect** rather than silently starting another browser sign-in.

The indicator records the **last successful check**, with its time; it is not a
continuous server-health monitor. Changing the server URL, module path, or
passcode invalidates the session. A new launch starts disconnected.
Passcodes stay in memory while the app is open. If saving is enabled, the saved
passcode is decrypted into the password field on the next launch; this does not
save an authenticated session or automatically connect to the server.
To change the signed-in account, select **Disconnect**, then **Connect** and
choose the intended account. Disconnect discards this app's in-memory session;
it does not sign you out of your browser.

If you close the sign-in browser or an operation takes too long, select
**Cancel operation**. You can also close the app and confirm cancellation.
Cancellation stops this app's worker and discards its authentication; it does
not close your browser or other PowerShell sessions. Already-imported server
items are not rolled back. Select Connect to sign in again after cancelling.

## Storage and settings

By default, settings, the cached catalog, operation requests and logs, downloaded
clients, and downloaded companion content are under `C:\ProgramData\DeployRCompanion`.
The content download folder can be changed in **Settings**. Light, dark, and
Windows system theme options are available.

In the native WinUI edition, **Settings** changes are written only when you select
**Save settings**. Connecting, starting an operation, switching profiles, or closing
the app does not save these edits. Unsaved values can be used during the current
session but are discarded on exit. This includes adding/removing server profiles
and choosing a default. Office settings remain a separate exception: all four
Office profiles save automatically as they change. Application options and
step-definition searches/selections reset each launch, even after **Save settings**.

### Multiple DeployR servers

1. In **Settings**, select **Add server**, name the profile, and enter its DeployR
   URL. Empty URL fields start with `https://`, and the labels show examples with
   DeployR port **7281** and Dashboard port **9000**. The Dashboard URL is suggested
   using the same hostname and `/Dashboard`; you can edit its hostname or port.
   Manual Dashboard addresses are preserved when you change the DeployR URL.
2. Enter that server's passcode and optionally select **Save passcode to settings
   file** and **Automatically connect to DeployR at startup**. Select **Save settings**.
   Each profile has its own encrypted passcode and auto-connect preference.
3. Select **Make default**, then **Save settings**, for the profile to use whenever
   the app launches.
4. Use the server selector beside **Connect** to switch profiles. Switching keeps
   the previous profile's edits in memory, discards its authenticated session, and
   restores the selected profile's connection settings. Select **Connect** to sign in.
5. To delete a profile and its saved passcode, select **Remove server** and confirm.
   Select **Save settings** to persist the removal. Removing the default makes the
   first remaining profile the default.

Existing single-server settings become the initial default profile. Download
folders, the client module path, theme, Office options, and current-session application
selections are shared across servers. The local DeployR server is offered as a profile when
detected, but it does not replace your chosen default.

The optional saved passcode is stored in `settings.json` using Windows DPAPI
protection for the current Windows user on the current computer. Copying the
app or settings to a different user/computer does not transfer a usable passcode;
re-enter it there. If decryption fails, the app displays a warning and leaves
the password field empty. Uncheck **Save passcode to settings file** and save
settings using **Save settings** to remove the encrypted value; the current
in-memory passcode and connection remain available until changed/disconnected.
**Automatically connect to DeployR at startup** is a separate, unchecked-by-default
option. It is enabled only when the server URL and passcode are saved; the app
uses the DPAPI-protected passcode to reconnect when launched.
When the selected default profile targets the local DeployR server and its machine registry contains
`SOFTWARE\2Pint Software\DeployR\GeneralSettings\ClientURL` and
`ClientPasscode`, it connects automatically using those values. The detected local
profile uses `StifleRServerApiUrl` for its dashboard URL when none is already set.
The registry passcode is used in memory and is not copied into the app's settings.
Encryption protects the saved file, not against processes running as your
Windows user or an administrator. Keep the option disabled on shared accounts.

Restrict write access to this directory and the application folder to trusted
administrators and users: the app loads executable code from the client directory.

## Tests

Run the isolated worker and settings tests from the `CompanionApp` folder:

```powershell
pwsh -NoProfile -File .\Tests\CompanionWorker.Tests.ps1
pwsh -NoProfile -File .\Tests\Settings.Tests.ps1
pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1
```

For focused connection-field and server-profile checks, run
`pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1 -ServerProfilesOnly`.
STA mode enables the copy-shortcut clipboard checks.
For explicit-save, Office-profile retention, and session-reset checks, run
`pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1 -PersistenceOnly`.
For Scheduled Tasks page/navigation checks that do not create or alter tasks, run
`pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1 -ScheduledTasksOnly`.
The native test executable also covers isolated automation runs, verification
gates, overlap prevention, retention, and daily/weekly SYSTEM task definitions;
worker tests cover GUID binding and safe unattended upload behavior.

For the native settings and worker-bridge tests, use a .NET 10 SDK:

```powershell
dotnet run --project .\Tests\WinUITests\WinUITests.csproj
```

If using the user-local SDK rather than PATH:

```powershell
& "$env:LOCALAPPDATA\DeployRCompanion\BuildTools\dotnet\dotnet.exe" run --project .\Tests\WinUITests\WinUITests.csproj
```

The worker tests use mock GitHub responses and a mock DeployR module; they do not
import anything into a server. Mocked client setup tests require administrator
rights and are skipped otherwise. The settings test opens app windows on an
interactive Windows desktop and uses an isolated temporary data directory. It
also verifies connection status, module/client versions, conflict dialogs,
overwrite preference persistence, and encrypted passcode save/restore/removal
with a mock module.
The native UI test requires a published EXE and an interactive desktop. It also
uses an isolated ProgramData directory and mock server; it does not change a real
DeployR server. The native bridge tests verify DPAPI compatibility with PowerShell
in both directions, actual worker process reuse, cancellation, and recovery.

## Troubleshooting and limitations

- If client extraction fails, start the app as administrator and confirm enough
  disk space is available. The operation log is under `Runs` in the data folder.
- If connection or download fails, verify the server URL, certificate trust,
  permissions, and GitHub access. The public GitHub API may rate-limit requests.
- If an import returns **403 Forbidden** after a successful connection check,
  the server refused a write even though reading metadata worked. Check the
  signed-in account's DeployR permissions to create/update content items and
  step definitions. If needed, use Disconnect and Connect to select another
  authorized account. Windows elevation does not grant DeployR server access.
  The app retains the session and downloads and does not retry the forbidden
  write or automatically change accounts.
- If the app cannot start scripts, check your PowerShell execution policy and
  whether downloaded files are blocked by Windows.
- If the native app reports a XAML startup error, rebuild with `Build-WinUI.ps1`
  and copy the complete release folder. The build verifies the application's
  compiled XAML resource index is present; do not omit `DeployRCompanion.pri`.
- The native EXE is an unsigned development build. Organizations requiring
  signed applications need a code-signing step before distributing it.
- Only the Step Definitions catalog is implemented. Applications, Scripts, and
  Task Sequences are placeholders.
- Automatic client download currently supports x64 only and assumes the client
  WIM location used by the current DeployR bootstrap. Existing installed modules
  can be selected in Settings. PowerShell 7 must be installed separately.
- The app does not automatically update an extracted client when the server is
  upgraded. Download a new client after an upgrade when appropriate.
