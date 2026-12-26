# DeployR Companion App

Create applications, manage content, and import community step definitions into
a local or remote DeployR server from Windows. DeployR Companion is a native
WinUI 3 app that uses a PowerShell 7 worker and runs without an installer. It
always runs as administrator, keeps its settings in the registry, and stores its
data in `%ProgramData%\DeployRCompanion`; see
[Administrator rights and protected data](#administrator-rights-and-protected-data).

![DeployR Companion Home page connected to a local DeployR server, showing available product updates, server details, and automation history](./media/home-connected.png)

## The app

Companion has Fluent navigation, light/dark/system themes, a searchable
multi-select catalog, a selected-step details pane, native conflict dialogs, and
a collapsible activity drawer. Expanded navigation reserves room for the logo
and full DeployR name; navigation still collapses at smaller window widths.

Select **Help** in the top bar to open the app-wide guide on the right. It stays
open while you navigate and moves to the current page's section; scroll to read
other sections. The button stays in the same position, and the guide overlays the
page when the available width is narrow. Select **Close** or **Help** to dismiss
it. Information buttons beside selected controls offer a brief explanation, a link
to the relevant guide section, and related official documentation. The guide is
included with Companion and works offline; documentation links open in a browser.
Information buttons include passcodes, step definitions, boot-image regeneration,
and product upgrades; the upgrade help links to both Community and Enterprise
documentation.

The executable, taskbar, and title bar use the supplied DeployR Companion artwork.
The bundled Windows icon includes multiple sizes for display scaling.
The title bar and sidebar also show a transparent version of the supplied logo:
blue in light mode and white in dark mode. Theme changes update both immediately;
the executable/taskbar icon retains its original blue background.

Navigation uses fixed, non-collapsible section headings:

| Section | Available | Coming soon |
| --- | --- | --- |
| Content Creation | Step definitions, Step builder, Applications, Office, WinPE driver packs, StifleR Client application | Task sequences |
| Your DeployR Server | Custom step definitions, Content items, x64 boot images, Bulk edit content | None |
| Diagnostics | Troubleshooting: Prerequisites, Databases & certificates, Boot images & content, PlatformR Status, Event logs; Deployment analysis; OSD history | None |
| Automation | Scheduled Tasks | Scripts |
| Server Maintenance | Server backup, Server transfer and local export | None |
| 2Pint Software | Local installed/release versions, confirmed product upgrades from release feeds or ZIP files, and cleanup of old installers | None |

Planned pages are selectable without a server connection and display **Coming soon**,
with no feature actions enabled.

## Prerequisites

- Windows x64, PowerShell 7, and access to GitHub. PowerShell 7.5 or later is
  recommended: older versions turn tags and other text that looks like a date and
  time (for example `2026-12-17T08:30:00Z`) into a reformatted date.
- Administrator rights on the computer. Companion always runs as administrator
  and shows a UAC prompt when it starts.
- A DeployR server reachable over HTTPS with a certificate trusted by Windows.
- Permission to import content items and step definitions on that server.
- The DeployR.Utility module from an installed DeployR client, or the client
  downloaded and extracted from the server by the app.

Client download uses the x64 client WIM exposed by the DeployR bootstrap content
endpoint. It can be hundreds of megabytes. The app extracts it without running the
bootstrap or starting a task sequence. HTTPS certificate validation is required;
the app does not independently verify the client package signature.

## Get started

1. Run `Start-CompanionApp-WinUI.cmd` from this checkout after building, or launch
   `WinUI\artifacts\win-x64\DeployRCompanion.exe` directly. Companion starts
   disconnected.
2. Use **Settings** to configure your server and client. **Check client** reads
   the module manifest and the client engine DLL's file version without importing
   or executing the client. **Download client** requires starting the EXE as
   administrator.
3. Connect, select **Step definitions**, and refresh the catalog if necessary.
   Select rows with the checkboxes, then choose **Import selected**. Review the
   confirmation and any conflicts; see [Step definition imports](#step-definition-imports).
4. Expand **Activity & operation log** for progress and diagnostic details.
   Errors are also displayed in the page's notification bar.

The x64 publish folder is self-contained for .NET and the Windows App SDK, but
**PowerShell 7 must still be installed and available as `pwsh.exe`**. Copy or ZIP
the **entire** publish folder, including its `Worker` subfolder and
`DeployRCompanion.pri`; copying just the EXE will not work. The initial release is
approximately 215 MB uncompressed because it includes its runtimes. Windows 11
is recommended; validation was performed on Windows 11 x64.
Dependency licenses and notices are included under `ThirdPartyNotices`; retain
them when redistributing the release.

### Build the app

Requires Windows x64, a .NET 10 SDK, and NuGet access. The project restores
Windows build tools from NuGet; a full Visual Studio installation is not needed.
From the `CompanionApp` directory:

```powershell
.\Build-WinUI.ps1 -SkipRelease
```

Test builds always refresh the same `WinUI\artifacts\win-x64` folder. Keep using
`Start-CompanionApp-WinUI.cmd` or that folder's `DeployRCompanion.exe`; do not
switch to a version-named test folder. Close the app before rebuilding; the script
refuses to overwrite the executable in use. `-SkipRelease` can be run repeatedly
within the same hour and leaves existing release ZIPs untouched.

If NuGet is temporarily unreachable, `-SkipRestore` publishes using existing
restore assets for both projects:

```powershell
.\Build-WinUI.ps1 -SkipRelease -SkipRestore
```

This requires a successful restore for the current SDK, project dependencies,
and `win-x64` runtime. It does not check for updated dependencies or NuGet
vulnerability advisories. Restore normally when NuGet becomes available, especially
after SDK or dependency changes; a failed restore may also need to be rerun before
`-SkipRestore` can work.

To build a release ZIP while updating that same test folder:

```powershell
.\Build-WinUI.ps1
```

The build script prefers the SDK at
`%LOCALAPPDATA%\DeployRCompanion\BuildTools\dotnet\dotnet.exe`, if present, then
`dotnet.exe` on PATH. An explicit SDK can be selected with `-DotNetPath`.
The default publish output remains `WinUI\artifacts\win-x64`. A release build
also creates `WinUI\releases\1.0.YYMM.DDHH\DeployRCompanion-1.0.YYMM.DDHH-win-x64.zip`
and sets the application version to `1.0.YYMM.DDHH` using local build time
(for example, `1.0.2612.1210` for December 12, 2026 at 10 AM). Both output
directories are excluded from Git. The version has hourly precision: an existing
release is never overwritten, so wait until the next hour to create another
release, or use `-SkipRelease` to update only the test build.
An `-OutputDirectory` override must not overlap `WinUI\releases`.
Source Link is disabled because its current GitHub provider rejects this
repository's SHA-256 Git object IDs. This does not affect application behavior.

To publish a release without installing anything locally, run the
**Release DeployR Companion** workflow in
[.github/workflows/release.yml](../.github/workflows/release.yml) on github.com.
It builds on a GitHub-hosted Windows runner and creates the GitHub release that
running copies of Companion detect on their next launch:

1. Add a new top section to `CHANGELOG.md`; it becomes the release notes.
2. Commit and push your changes to `main`. The workflow file itself must be on
   `main` before GitHub shows it.
3. On github.com, open the repository's **Actions** tab, select
   **Release DeployR Companion**, and choose **Run workflow** with the `main`
   branch selected.
4. When the run finishes, its summary links to the new release and shows the
   ZIP's SHA-256 hash.

The workflow installs the .NET 10 SDK in its own folder, runs the C# tests, and
then runs `Build-WinUI.ps1 -Publish`. It uses the workflow's built-in
`GITHUB_TOKEN`, so no personal token or secret is needed. A failing test stops
the run before anything is published. It runs only from `main`, one run at a
time. Because the version is stamped from the build machine's clock, the runner
is switched from UTC to Central Standard Time, so its versions sort correctly
with releases built locally in that time zone. A run in the same hour as an
existing release fails before building. If creating the release fails with a
permissions error, check **Settings** > **Actions** > **General** in the
repository and make sure Actions are allowed to run.

To build and publish from your own machine instead:

```powershell
.\Build-WinUI.ps1 -Publish
```

`-Publish` requires the [GitHub CLI](https://cli.github.com/)
(`winget install --id GitHub.cli`) signed in with `gh auth login` and permission
to create releases in `gwblok/DeployRCompanion`. Before building, it checks that
the CLI is signed in, there are no uncommitted changes, the current commit is
on GitHub, and release `v1.0.YYMM.DDHH` does not exist yet. It then creates that
release on the current commit, attaches the ZIP, uses the newest `CHANGELOG.md`
section as release notes, and prints the ZIP's SHA-256 hash. If creating the
release fails, the ZIP is kept and the script prints the `gh release create`
command to finish manually. `-Publish` cannot be combined with `-SkipRelease`.

For packaging details, see Microsoft's
[self-contained Windows App SDK deployment guide](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/self-contained-deploy/deploy-self-contained-apps).

## Home

**Home** is the startup page and the destination after disconnecting from a server
inventory page. It shows the selected server, Local/Remote status, connection-aware
quick actions, local automation counts and recent run results, and items needing
attention. Step definitions remain available under Content Creation.
The server card shows its FQDN above the complete URL; its saved profile name is
available in the hostname tooltip. If a local server connection fails, Companion
reads the `DeployRService` Windows service state and includes the result with
the original error. A stopped/paused service has explicit recovery guidance;
a running service is not reported as the cause. The check never starts, stops,
or restarts services. Remote service state is not probed and is labeled unchecked.

The prominent **Product updates** card compares installed and online 2Pint
product versions automatically on startup when running on the selected local
DeployR server. Companion connects first, then checks product versions independently,
so slow release feeds do not prevent you from using the connected server. The
updates card shows when a check is running; product maintenance waits until it
finishes. Remote profiles show an explicit availability explanation, not a
misleading zero-update count. Returning Home reuses checked versions; **Refresh
overview** checks them again and reloads automation reports. When everything is
current, the card says so in green and **Open Product updates** opens the
product-update page. When updates exist, the count is highlighted and the button
becomes **Review updates**. Each product shows **Update available**, **Up to date**,
or **Newer than available** (installed version is ahead of the release feed). Checks do not download installers,
install software, create tasks, or change saved job configurations. They do copy
newer 2Pint Software product ZIPs from your Downloads folder into Companion's ZIP
folder; see [Upgrade from a ZIP file](#upgrade-from-a-zip-file). A failed check
remains visible until you retry with **Check versions** or **Refresh overview**.

### Version and Companion updates

The title bar always shows the running version, for example `v1.0.2612.1710`.
Hover over it to see the build time and commit. A build made without
`Build-WinUI.ps1`, such as a plain `dotnet build`, shows **Development build**
and does not check for updates.

On every launch, Companion asks GitHub for the latest published release of
[gwblok/DeployRCompanion](https://github.com/gwblok/DeployRCompanion/releases).
Drafts and pre-releases are ignored. When that release is newer than the running
version, **Home** shows **DeployR Companion _version_ is available**, with
**Download ZIP from GitHub** and **Release notes** links. Closing the notice hides
it until the next launch.

Companion only notifies. It never downloads, extracts, or runs an update itself,
because it runs as administrator and its builds are not code-signed. The links
only open this repository's release pages on github.com in your browser.
The PowerShell window's live console shows the equivalent
`Invoke-RestMethod` command and the result under **DeployR Companion update check**.
If GitHub cannot be reached, or the unauthenticated limit of 60 requests per hour
per IP address is reached, Home shows nothing and the console shows a warning.

To update:

1. Download the ZIP from the release page. Optionally, compare
   `Get-FileHash .\DeployRCompanion-<version>-win-x64.zip` with the SHA-256
   digest GitHub lists for the file.
2. Close Companion.
3. Extract the ZIP over the existing Companion folder, replacing files. The app
   files are at the root of the ZIP. Windows SmartScreen can warn on first start
   because the build is not code-signed.
4. Start `DeployRCompanion.exe`. Settings in the registry and data in
   `%ProgramData%\DeployRCompanion` are kept.
5. Saved scheduled tasks keep using the automation runner installed when they
   were saved. **Scheduled Tasks** and **Home** list tasks whose runner is older
   than, or missing from, the new build as **Automation runner needs updating**.
   Select each task, choose **Edit task**, save it, and then verify SYSTEM again.

## Content Creation

### Step definition imports

![Community step definitions catalog with search and a details pane](./media/step-definitions.png)

The **Step definitions** page links to the GitHub `main` branch used for the
manifest and exports. Search to filter the catalog; searches
also match descriptions. Select a row to read its catalog description.

The catalog defaults to **Newest first**, with same-time additions ordered by
name and undated entries last. Choose **Name (A-Z)** to sort alphabetically without
clearing your search or selection. **NEW** appears beside **Step definitions**
when the loaded catalog contains a definition first published less than 14 days
ago. Use **Refresh catalog** to check for new entries.

The **Scripts** page links to the Companion repository's Scripts folder but remains
coming soon; the app does not fetch or import standalone scripts from it yet.
Catalog step definitions carry their scripts inside the definition. Most content
options (for example a driver pack) are left empty; choose your own content in each
task sequence. The Start Menu Layout, lock screen, theme, and user account image
steps default to the catalog's **BRANDING - Companion Samples** content item, which
the import scan lists and imports before those steps. Select your own content item
in the step to use your own branding; importing these steps again overwrites the
sample item.
Older versions of these steps used the shared `CustomStepDefinitionsScripts`
content item. Leave it on your server until you have re-imported the steps and
refreshed your task sequences (see [Refresh task sequences](#refresh-task-sequences)).

The app downloads the selected JSON exports and scans them before any server writes.
Downloads remain in a new run folder under the imported step content folder
(see [Storage and settings](#storage-and-settings)).
Review **Activity** for the result; imports that fail partway through may already
have changed server items.

### Import conflicts and overwrites

- **No matching GUID or name:** create a new item.
- **Matching GUID:** ask whether to overwrite that item. **Yes** updates the
  matching GUID directly; **No** skips it. The prompt shows both the incoming
  name and the server's existing name.
- **Same name, different GUID:** always ask separately, even when automatic
  overwriting is enabled. **Yes** continues using the incoming GUID and may
  produce duplicate names. Existing name-only matches are never overwritten
  or remapped. **No** skips the incoming item.
- **Cancel** on either conflict prompt cancels the entire import before any
  server changes.

**Always overwrite existing items** in Settings is off by default and is saved
between launches. It approves only GUID-based overwrites, not name-only
collisions. Activity distinguishes **Creating**, **Updating**, **Reusing**, and
**Skipping**, with totals at completion. Existing GUIDs use direct update calls
instead of deliberately failing a create request first.

The worker checks matches again after the dialogs close. If GUID/name matches
changed, no writes are made and you must scan
again. The server does not provide an atomic scan-and-import transaction;
changes made during the subsequent writes can still cause failure. New-item
creation never falls back to overwriting an item that appeared in the meantime.

After the import, Companion reads every created or updated item back from the server.
The completion message lists the names it confirmed. If the server does not return an
item, or returns another name or no matching version, the message is a warning that
names the item, so you can check it in DeployR.

### Refresh task sequences

Task sequences keep a copy of each step's scripts from when the step was added.
After re-importing updated step definitions, select **Refresh task sequences...**
on the **Step definitions** page to push the new scripts into existing task
sequences.

1. The app scans every task sequence for steps that use a catalog step definition
   on the server, and lists the steps whose scripts differ from the definition.
   The scan makes no changes. Values you set on visible options are kept; only
   hidden script options are replaced, and missing options with a default are added.
2. Review the list and confirm. If the server changed since the scan, nothing is
   written and you must scan again.
3. Each task sequence is backed up before it changes, to
   `<DataRoot>\TaskSequenceBackups\<yyyyMMdd-HHmmss>`. The app saves the update,
   reads it back, and restores the original if the saved version does not match.

Read-only task sequences are skipped. Steps whose definition version no longer
exists on the server are reported as warnings and left unchanged.

### Step builder

Use **Step builder** to create a custom step definition and its PowerShell script,
and import it into DeployR.

![Step builder with a step name, description, tags, status, and options](./media/step-builder.png)

1. Enter the name, description, tags, and status. The type name follows the step
   name until you change it. Leave new steps **In development** until tested.
2. Add the options shown in the task sequence editor: text, multi-line text,
   number, yes/no, drop-down list, or content item.
3. Choose **Generate script**. The script reads every option into `$options`, checks
   required values, and marks where to add your code. When you later change the
   options, Companion replaces only its generated `#region Step options` block.
   Scripts without that block are never changed.
4. **Save files** works without a connection. **Save and import...** also checks the
   script for syntax errors without running it, shows whether the step will be
   created or updated, and asks for confirmation.

- [Add an option](./media/step-builder-option.png)
- [Generated PowerShell script](./media/step-builder-script.png)
- [Import review](./media/step-builder-import.png)

Each step is saved in `<SourceRepo>\StepBuilder\<Name>-<GUID>`, or under
`%ProgramData%\DeployRCompanion\StepBuilder` when SourceRepo is unavailable.
The folder contains `StepDefinition.json` and the `.ps1` in the layout used for
catalog contributions, and `Import\<GUID>.json`, the file DeployR imports.
**Open...** loads a saved `StepDefinition.json` or an exported definition. It refuses
built-in steps, steps with several versions, and options it cannot keep intact.
Companion asks before New, Open, or closing the app discards unsaved changes.

Importing the same step again replaces its definition on the server, including
changes made in DeployR. If the step changes on the server while you review the import,
nothing is sent and you must review it again. Existing task sequences keep their own copy of the old script
until you update the step in them.
Scripts are stored as readable text: do not put passwords in them.

### Create or update applications

![Custom applications comparing DeployR and online installer versions](./media/applications-custom.png)

The **Applications > Custom** page provides expandable cards for Firefox, Thunderbird,
Notepad++, VLC Media Player, 7-Zip, Jiffshot, Devolutions Remote Desktop Manager,
Microsoft PowerToys, WinDirStat, Obsidian, Sysinternals Suite, Git for Windows,
Google Chrome, Brave, LibreOffice, Paint.NET, OBS Studio, and VS Code.
The initial catalog follows the applications in the
[application-generation script](https://github.com/2pintsoftware/2Pint-DeployR/blob/main/Automation/Generate-AppContentItems.ps1)
in the separate 2Pint-DeployR repository; that script is not executed by the app.

1. Configure the DeployR API URL in **Settings** and select **Connect**. Application
   checks and uploads use this authenticated DeployR connection, including when
   running remotely. Dashboard credentials are not required for applications.
2. Open **Applications > Custom** or select **Refresh versions**. Each card shows the
   successfully uploaded version and last update from DeployR, the latest online
   version, and whether it is missing, current, or needs an update. Online checks
   query vendor metadata without downloading installers; they also work while
   disconnected. Unknown uploaded versions and failed lookups are shown explicitly.
   Per-application lookup errors appear on the affected cards; a warning above the
   list identifies those apps without suggesting the entire refresh failed.
   Update errors are also shown on their cards; a preflight error stops the review
   before any uploads, while errors after confirmation leave other apps running.
   Remote Desktop Manager selects the highest versioned Windows x64 MSI linked
   on the Devolutions download page. This page is not a version API and changes
   to its format may require an update to Companion.
   PowerToys uses the machine-wide x64 installer; WinDirStat uses its x64 MSI.
   Obsidian uses its multi-architecture installer in machine-wide mode. Sysinternals
   uses the complete Microsoft ZIP (including non-x64 tools); its UTC download
   modification timestamp is used as the version. Companion checks the archive's
   ETag and verifies Microsoft signatures on its executable binaries. Its
   deployment command extracts the ZIP into `C:\SysInternals`, overwriting
   matching files but leaving unrelated files in place.
   Chrome uses the x64 enterprise MSI and checks its product version against
   Google's stable release feed before packaging. Brave uses the machine-wide
   offline installer. LibreOffice uses its stable x64 MSI from the OSU Open Source
   Lab mirror and checks the SHA-256 published by The Document Foundation.
3. Expand a card to review its x64 architecture, choose a Mozilla language (when
   applicable), and separate **Content item tags** and **Version tags**. These
   fields load the content item's tags and version 1's tags from DeployR; if
   version 1 is absent, version tags come from the latest uploaded version. These
   settings, batch-selection checkboxes, and upload preferences last only for the
   current app session and reset on relaunch. Existing server tags load again from
   DeployR when connected. Changing architecture/language invalidates the displayed
   online version; refresh to check again.
   **Version tags** automatically includes `Windows`, the selected architecture
   (`x64`), and the plain language code (for example `en-US`)
   for Firefox/Thunderbird, without a `Language:` prefix.
   Each card explains that architecture/language version tags are required for
   **Automation > Scheduled Tasks** auto-updates. Changing these selections
   replaces stale managed tags while retaining custom tags. Required tags return
   when leaving the field or preparing an upload; custom tags remain editable.
   This prepares tags for uploads only: existing server versions are not repaired
   just by opening the card. Use **Bulk edit content** to correct tags on existing
   versions without reuploading.
4. Use a card's **Review and create/update**, or check multiple cards and select
   **Review selected applications**. A fresh DeployR preflight and online lookup
   precede confirmation.
   Same or older versions are skipped without downloading. The comparison uses
   uploaded versions tagged with the selected architecture (and, for localized apps,
   language), plus versions with no architecture or language tag, such as manual
   uploads. A newer build of another architecture or language does not
   cause a skip. When existing content
   has no recognizable numeric version description, a confirmed upload is allowed.
5. Review the proposed actions. By default, uploads create or overwrite **version 1**;
   check **Create a new version instead of overwriting version 1** per app to keep
   version 1 and create another version. Other versions are unchanged. Downloads
   are retained under the effective `Applications` folder (see Storage and settings).
   Windows DISM creates a WIM on the computer running Companion for upload
   through DeployR, whether the server is local or remote.
   The original installer filename is retained and quoted in the installation
   command. Installers are not executed locally. Paint.NET's archive is extracted
   for MSI installation, and HTML/DOS-only EXE downloads are rejected.
6. Review and activate successful uploads under **Your DeployR server > Content items**.
   Versions remain in development with their silent installation command.
   Application uploads set the content-item description to
   `Generated by DeployR Companion`; each uploaded version's description contains
   only its application version number, such as `1.150.0`. This applies to manual
   and scheduled updates. Existing content-item and version tags
   are loaded into their respective fields. On upload, each field replaces the
   user tags on that target, so removing a tag removes it; **Windows** and the
   selected architecture are always added automatically to both.

Downloads require an HTTPS vendor/release source and a matching published SHA-256
digest, or a valid expected-publisher signature when no digest is published.
The Sysinternals ZIP has no published SHA-256 in this workflow; its executable
binaries are signature-checked, while its help and text files are not individually signed.
Internet access and sufficient local/server space are required. Vendor naming
changes, missing architecture-specific assets, or public GitHub API rate limits
cause explicit lookup errors; retry refresh when appropriate. Application uploads
also require Windows' `New-WindowsImage` DISM command and administrator rights
on the computer running Companion. The connected DeployR
identity must have permission to create and update content items and versions;
a successful read-only connection does not imply write access. These checks do
not prove that every installer works in every task sequence: validate licensing,
supported Windows versions, and silent installation in your environment.

Batch uploads run sequentially. A failed upload is reported on its card, and
remaining apps continue; preflight failures abort before any uploads. Completed
changes are not rolled back. Build comparisons are version-only, so changing tags,
language, or architecture at the same version does not force re-upload. Use the
existing bulk content editor for tag-only changes to already-current content.

### Create a WinGet application

![WinGet application search, architecture selector, and installer review pane](./media/applications-winget.png)

The **Applications > WinGet** page is inspired by
[AppFetchR by d11n](https://github.com/d11n/DeployR/blob/main/AppFetchR/DeployR-AppFetchR.ps1).
It searches the WinGet community source and publishes through the connected
DeployR API, including remote servers. It does not install applications on the
computer running Companion.

1. Search for an application or package ID and choose a result and architecture.
2. Select **Download and review**. Review the installer type, SHA-256, command,
   version and locally retained files. The manifest hash verifies the downloaded
   file matches the manifest; it does not establish that the publisher is trusted.
3. Connect to the intended DeployR server, select **Review and publish**, and
   confirm only after checking the target and installer. New content versions
   remain in development until activated in DeployR.

WinGet and the PowerShell modules `Microsoft.WinGet.Client` and `powershell-yaml`
must already be available; Companion does not install or update them or accept
WinGet agreements. To install both modules for the current user, run this in
PowerShell 7 (`pwsh`):

```powershell
Install-Module -Name Microsoft.WinGet.Client, powershell-yaml -Scope CurrentUser -Repository PSGallery
```

Search uses the WinGet community source, and installer metadata
is read from Microsoft's `winget-pkgs` repository via `api.github.com` and
`raw.githubusercontent.com`. Installer downloads contact their publishers.
Unsupported or
ambiguous installers, packages with dependencies, and failed hash checks are
reported instead of published.

### Build an offline Office application

![Office configuration selector with uploaded and available build status](./media/applications-office.png)

The **Office** page downloads the current Microsoft Office Deployment Tool (ODT),
uses it to download Office files, captures them as a WIM locally, and uploads a
folder-type Application through the connected DeployR API. You need internet
access, enough local space for both the download and WIM, server storage, and
DeployR permission to create and upload content. Office downloads can be several
gigabytes.

1. Connect to the intended DeployR server. In **Settings**, optionally
   configure that server's **SourceRepo**. Otherwise the working folder is
   `%ProgramData%\DeployRCompanion\Office`. Files are retained
   in a unique subfolder for each attempt, including failed or cancelled attempts.
2. Open **Applications > Office**. Select **Help** for the guide, or the information
   button beside **Office configuration** for profile guidance. Choose **Default**, **Variant 1**, **Variant 2**, or
   **Variant 3** from **Office configuration**, then choose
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
   A prominent banner highlights **Office update available** when the online build
   is newer than the completed upload, shows **Office is up to date** when they
   match, and distinguishes a newer uploaded build, unknown/missing content, stale
   selections, and failed checks. Imported XML pins remain respected when building,
   even if a newer online build is advertised.
   Select **What's changed?** when an update is available to fetch Microsoft's
   release notes for the selected channel. The dialog includes only builds newer
   than the uploaded build and no newer than the displayed online build, with
   official per-build links. Missing online-build notes or an older baseline
   outside the current page's coverage are identified explicitly; use the official
   page's archives for older notes. Microsoft sometimes publishes only generic
   functionality/performance fixes, and feature rollouts/security advisories may
   be documented separately. Unsupported channels or failed note downloads are
   reported, not presented as no changes. This check never downloads Office payloads
   or changes server content; it uses `learn.microsoft.com` only when selected.
   Use **Refresh status** after changing the name, channel, or XML path, or after
   an upload. Missing build/date metadata is shown as unknown/not recorded, and
   lookup failures are explicitly displayed. This read-only check and the upload
   both use the connected DeployR API session.
3. Choose **Review and build Office application**. No Dashboard credentials are
   required. By default, uploads
   overwrite version 1 (or create it if missing), leaving other versions unchanged.
   Check **Create a new version instead of overwriting version 1** to retain
   version 1 and upload a new version. If the name already exists,
   review its ID and explicitly confirm the selected operation. Duplicate names
   and existing items that are not folder-type Applications are rejected.
4. Confirm the download and upload. The app verifies the ODT's Microsoft signature,
   extracts it silently, runs `setup.exe /download`, captures the folder as a
   WIM locally, and uploads it through DeployR.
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

The connected DeployR server receives the Office application. Office page
selections are saved as they change and restored the next time the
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

### WinPE driver packs

![WinPE driver pack preparation and publishing controls](./media/winpe-driver-packs.png)

Run Companion as administrator and connect to the selected local or remote
DeployR server. The **WinPE driver packs** page prepares x64 HP, Dell,
Panasonic, or Lenovo drivers from the respective official source. It creates folder-type
DriverPack content; it does not modify or rebuild boot images. Remote publishing
requires the connected identity to have content write permission.

**Already on the DeployR server** shows an HP, Dell, Panasonic, and Lenovo card before
you download anything. Companion checks the connected server when you open the
page, connect, choose **Refresh server status**, or publish a pack. The check is
read-only and does not need administrator rights. Each card shows:

- The pack version of the newest Active content version with uploaded files (or
  the newest uploaded version when none is Active), its content version number,
  status, and last update.
- Up to four other versions, for example `v1: 3.30 | Deprecated`.
- **Not on server** when `Driver Pack - {make} - WinPE` doesn't exist yet,
  **No content** when no version has uploaded files, or **Check failed** with
  the reason (for example, duplicate items or an item of the wrong type).

The pack version comes from the description Companion writes when it publishes,
such as `WinPE HP driver pack 3.40; source: ...`. Versions created another way
show **Version not recorded** with their description. After you prepare a pack,
the summary says whether that version is already on the server. This uses the
last check, and publishing checks the server again before it writes. The cards
don't compare the server against the vendor's newest online package; **Download
and prepare drivers** finds that.

1. Select the manufacturer and choose **Download and prepare drivers**. Companion
   discovers and extracts the current vendor package. HP packages use an
   HP-signed extraction executable; driver installation is not run. Preparation
   does not change DeployR content. HP extraction exit code 1168 is accepted
   after checking that the extracted tree contains an INF and no links; this
   check does not independently verify every file. Other extraction errors
   remain failures.
2. Review the package version, source, and prepared folder, then choose
   **Review and publish**. The item is named `Driver Pack - {make} - WinPE`,
   with manufacturer `{make}` and model `WinPE`. The item gets a description for
   that manufacturer, and the item and the uploaded version get the tags `{make}`,
   `WinPE`, and `x64`. Existing tags are kept, and so is an item description that
   Companion didn't write. Machine types are not added as tags, because DeployR's
   **Inject drivers** step can choose a driver pack by a tag that matches the
   computer, and these packs are only for Windows PE.
3. If the item exists, choose whether to append a version or overwrite the
   displayed latest version. Confirm the final summary. The uploaded version is
   set to **Active**, so it can be used immediately.

![WinPE driver packs page with Lenovo selected](./media/winpe-driver-packs-lenovo.png)

Lenovo publishes one small WinPE pack per platform instead of a general one, and no
list that Companion can read. Companion has a built-in list and combines these packs
into one `Driver Pack - Lenovo - WinPE` item:

- ThinkPad P1 Gen 9, T1g Gen 9, X1 2-in-1 Gen 11, X1 Carbon Gen 14
- ThinkPad P1 Gen 7, X1 2-in-1 Gen 9, X1 Carbon Gen 12, X12 Detachable Gen 2
- ThinkPad P1 Gen 6, X1 Carbon Gen 11, X1 Nano Gen 3, X1 Yoga Gen 8
- ThinkPad L14 Gen 7 (21X6, 21X7), L16 Gen 3 (21XC, 21XD)
- ThinkPad L14 Gen 6 (21SE, 21SF), L16 Gen 2 (21RH, 21RJ)
- ThinkPad L14 Gen 6 (21S8, 21S9), L16 Gen 2 (21SC, 21SD)
- ThinkPad P16s Gen 5 (21XG, 21XH)
- ThinkPad P16v Gen 2 (21KX, 21KY)
- ThinkPad P14s Gen 5 (21ME, 21MF), T14 Gen 5 (21MC, 21MD)
- ThinkPad P14s Gen 3 (21J5, 21J6), P16s Gen 1 (21CK, 21CL), T14 Gen 3 (21CF, 21CG), T16 Gen 1 (21CH, 21CJ)
- ThinkCentre M70 and M90 t/s/q Gen 5, Neo 50t Gen 5, Neo Ultra
- ThinkCentre M70, M80, and M90 t/s/q Gen 4, Neo 50t Gen 4
- ThinkCentre M70, M80, and M90 t/s/q Gen 3, ThinkStation P360 Tiny

Each package must match its recorded SHA-256 and be signed by Lenovo before it is run
in extraction-only mode; driver installation is not run. If one package cannot be
downloaded, verified, or extracted, preparation stops. The pack version is the date of
the list. To add a platform, extend `Get-WinPEDriverLenovoPackages` in
`CompanionWinPEDrivers.ps1`.

When running on the selected server, files are staged in `SourceRepo\Temp` and
retained under `SourceRepo\DriverPacks\X64\WinPE\<make>`. If SourceRepo is
unavailable, Companion reports its ProgramData fallback. For a remote server,
downloads, extracted drivers, and the WIM are staged locally under a unique
`%ProgramData%\DeployRCompanion\Temp\WinPE-*` folder, not the server's SourceRepo.
The folder is removed after a successful publish or when its prepared package is
discarded; cleanup failures are reported. Interrupted operations may leave scratch
files behind. Local preparation failures retain temporary files for inspection.
An interrupted upload can leave incomplete metadata or content and completed
server changes are not rolled back. Existing boot-image references to an
overwritten version will use its replacement content.

Sources: [HP](https://ftp.ext.hp.com/pub/caps-softpaq/cmit/HP_WinPE_DriverPack.html),
[Dell](https://www.dell.com/support/kbdoc/en-us/000211541/winpe-11-driver-pack),
[Panasonic](https://global-pc-support.connect.panasonic.com/dldocs/085604),
and [Lenovo](https://support.lenovo.com).

The StifleR application navigation entry uses the
[official StifleR icon](https://2pintsoftware.com/_SiteFiles/CMS/d0f260fe-6623-44e2-9e60-57c2fcd31820-stifler-icon-400.svg),
bundled locally for offline use. The navigation icon preserves its shape and
transparent background, with a white stroke in dark mode and a black stroke in
light mode to match the other navigation icons.

### StifleR Client application

![StifleR Client version comparison, client settings editor, and DeployR content options](./media/stifler-application.png)

Run Companion on the selected DeployR server to create or update **2Pint StifleR
Client** (or an existing item with another name). Preparation never installs the
client or changes DeployR content. Publishing requires an authenticated DeployR
connection, administrator rights for WIM capture, and explicit confirmation.

1. Review the banner: the client in the latest DeployR content version, the client
   available online, and the locally installed **StifleR Server** version.
   The release feed identifies a **bundle**, whose version can differ from its
   client MSI. **Refresh versions** reads release metadata and existing downloads
   without downloading a bundle. If the online client has not been inspected,
   **Download / inspect latest client** downloads the stable bundle as needed and
   reads its MSI metadata. Failed checks are reported, not shown as up to date.
2. Browse to a `.2psImport` / `.json` file and load it, or paste its JSON into the
   editor. The root must contain a nonempty `SettingsOptions` object with
   text-valued settings, matching StifleR exports. Select **Save config** to keep an
   independent copy under `%ProgramData%\DeployRCompanion\StifleR\ClientSettings`.
   Companion automatically reloads it when opening this server's StifleR page,
   including after restarting; the original uploaded file is no longer needed.
   The file-path box shows the saved copy. Each normalized DeployR HTTPS URL has
   its own hashed `.2psImport` filename, shared by profiles targeting that same URL.
   Saving replaces only that server's config, not unrelated Settings drafts, and
   never prepares or publishes content. Editor changes remain unsaved until
   **Save config** is selected again; the page indicates unsaved changes.
   Settings JSON is not written to activity logs.
3. Choose the content item name, **Overwrite latest version** or **Append a new
   version**, and **Active** or **In Development**. Defaults match the reference
   script: overwrite latest and Active. Overwrites affect existing references.
4. Select **Prepare client + settings**. Companion prefers the highest-version
   cached x64 client under the current SourceRepo / ProgramData product-upgrade
   download folders. If no
   client is available, it downloads and checksum-verifies the latest stable
   StifleR bundle. The MSI product/manufacturer/version and publisher signature
   are checked. The selected source and actual client version are displayed.
5. Review and publish. The prepared application folder contains only
   `StifleR-ClientApp-x64.msi` and generated `StifleRClient.2psImport`, retained
   directly under `SourceRepo\Applications\StifleR Client\<MSI version>` with no
   GUID subfolder. Preparation stages files under `SourceRepo\Temp` and verifies
   them before moving the complete folder into place. Re-preparing an existing
   version asks before replacement; its previous folder is retained under Temp
   for recovery, with the path shown in the app.
   Fresh, failed, and cancelled staging folders are cleaned up. If SourceRepo is
   unavailable, the existing explicit ProgramData fallback uses the same
   Applications/Temp layout. Changing the editor requires preparing again.
   Publishing also checks hashes and current server version identity;
   modified/stale packages are rejected.

The install command uses `AUTOSTART=1 REBOOT=ReallySuppress`,
`OPTIONS="%WorkingDir%\StifleRClient.2psImport"`, silent installation, and an MSI
log at `C:\Windows\Temp\StifleRClientInstall.log`. Item descriptions remain
**Generated by DeployR Companion**; version descriptions contain the MSI version.
Existing tags are preserved, with Windows/x64 added. The same client version can
be republished to apply changed settings; an older client cannot replace a known
newer uploaded client.

This first draft does **not** regenerate boot images, publish an IIS client ZIP,
or modify external version JSON. It does not import environment-specific settings
embedded in the reference script. Unsaved settings drafts stay in the current
window and survive navigation and server switching, but not app restarts.
Prepared application folders contain the current editor settings for deployment,
whether or not **Save config** was selected. Invalid or unreadable saved configs
are reported; load a valid file or paste corrected JSON and save to replace one.
Remote publishing is not supported on this page.

## Your DeployR Server

### Server inventory

The **Your DeployR server** navigation section becomes available after connecting.
It provides searchable lists of custom step definitions (excluding
read-only built-in definitions), content items, and Windows x64 boot images.

- [Custom step definitions inventory](./media/server-step-definitions.png)
- [Content items inventory](./media/server-content-items.png)
- [Windows x64 boot image details](./media/server-boot-images.png)

#### Export unpublished step definitions for GitHub

1. On **Custom step definitions**, choose **Check GitHub catalog**. Companion
   matches definitions by GUID. You can inspect published rows, but only
   unpublished rows can be checked for export. If the catalog is unavailable,
   check again before proceeding.
2. Check individual rows or choose **Select all unpublished**. **Not in catalog**
   filters the view; searching and filtering do not clear checked rows.
3. Choose **Export for GitHub**, review the steps and their dependencies, fill in
   the contributor name, tested DeployR version, and descriptions, then choose
   where to save the ZIP.

![Custom step definitions page with GitHub catalog status and export controls](./media/server-step-definitions.png)

The export includes all versions of referenced content and includes shared
dependencies only once. If published content matches, Companion reuses it without
adding it to the ZIP. Missing or conflicting dependencies stop the export.
Review all exported files for private settings and secrets, then extract the
package into a working branch, rebuild the manifest, and open a PR as described in
the [contribution guide](../CONTRIBUTING.md). The app doesn't write to the DeployR
server or publish anything to GitHub.

#### Content items and boot images

**Find unused content** scans the connected server without changing it. Companion looks for
each content-item ID in every version of every task sequence, step definition, and content
item, and in every boot image, then shows one result per item with the size of its versions:

| Result | Meaning |
| --- | --- |
| Not used | No reference was found. |
| Check first | No direct reference was found, but DeployR can still choose the item: by a tag (**Cache content** steps and deployment media), or by manufacturer and model for driver packs (**Inject drivers**). |
| Used | At least one object refers to it. Select the item to see which ones. |
| Built-in | Supplied with DeployR. |

![Content items page after a scan, with each item marked as used, not used, or to check first](./media/unused-content.png)

Use the list next to the button to show only one result. The scan stops if anything cannot be
read, because a partial scan could report used content as unused. It cannot find IDs that come
from outside the server, such as a web service, or that are stored inside content files, so
review an item before deleting it. Results are cleared when the list is refreshed.

Selecting a content item loads its available metadata and a collapsible section
for every version, including installation details, attachment information, and
tags. The view omits ReadOnly and Flags and shows repeated identifiers and version
summary fields only once. Active versions open automatically; a single version opens even if inactive.
Untagged items and versions display **None**.
Choose **Delete content item** to review the connected server, item, and versions
before requesting permanent deletion. If you ran **Find unused content**, the confirmation
shows that result; Companion does not check references again at that point, so check them first. DeployR decides whether deletion is allowed; Companion does not
delete versions individually if the item deletion fails. Refresh and review again
if the listed versions change before confirmation. Deletion requires server
permissions and cannot be undone.
Select a boot image to see its status, relative path, and certificate, drivers,
StifleR client, Windows recovery environment, and extra-files content references,
including assigned versions. Unassigned references show **Not set**; unresolved
content IDs are identified explicitly. Click an assigned boot-image content
reference to open and select that content item, including its item and version tags.
Each page loads live data when opened;
use **Refresh server** to reload changes made elsewhere without clearing the current
search. Searches reset when switching inventory pages. Disconnecting or changing
connection settings clears these views and disables their navigation entries.
Boot-image assignments remain read-only. On **x64 boot images**, select an image,
review its assignments, and choose **Regenerate boot image**. Confirm the server,
image, and assigned content to queue a full regeneration. Companion checks that
the image and assignments have not changed since review. Generation runs on the
server; use **Refresh server** to monitor its status until it completes.

The details also include a selectable PowerShell 7 command for manual regeneration.
It prompts for the passcode; omit `-Passcode` to use interactive sign-in.

#### Edit Bootstrap.json

`Bootstrap.json` holds the settings DeployR adds to each boot image it generates.
On the DeployR server itself, open **x64 boot images** and choose
**Edit Bootstrap.json...** to change
`C:\Program Files\2Pint Software\DeployR\Client\Bootstrap.json`.

![Bootstrap.json editor with documented variables and a task sequence choice](./media/bootstrap-editor.png)

- **Add a variable** searches the variables in the
  [DeployR documentation](https://documentation.2pintsoftware.com/deployr/reference/task-sequence-variables),
  with a short description of each. You can also type your own variable name.
  Variables that DeployR sets itself are hidden until you ask for them, because
  DeployR may replace their values.
- `TSID` offers the server's task sequences and versions.
- Other sections of the file are kept. If the file changed while you were editing,
  nothing is saved.
- The previous file is copied to `<DataRoot>\BootstrapBackups` before each save.
- After saving, Companion offers to regenerate all x64 boot images. Existing images
  keep the old settings until they are regenerated.

Do not store passwords in this file. Boot images can be downloaded without signing in,
so anyone who can reach the server can read it; the editor warns about such variables.
If **Automatically update Bootstrap.json file** is on in the DeployR server settings,
DeployR can also change this file.

### Activate versions and bulk-edit content metadata

![Bulk edit content with separate item-tag and version selections](./media/bulk-edit-content.png)

Content metadata updates require permission to edit the corresponding content
items/versions on the connected DeployR server. No content files are uploaded.

1. In **Content items**, select an item and choose **Activate version** beside
   the desired version. Filter by content type and search together to narrow the
   list. Review the confirmation before applying the status change.
2. For multiple changes, open **Bulk edit content**. This loads full metadata
   for each content item and can take longer on large servers.
3. Use **Item tags** for content-item tags. Expand an item to select individual
   versions, or choose **Select all versions** without selecting item tags.
   Searches match item names, statuses, and tags and show all versions of matching
   items. The content-type filter can be combined with search. No versions are
   selected automatically. Changing either filter or
   refreshing clears the selection.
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

## Automation

### Scheduled application updates

![Scheduled Tasks showing a saved application update, its schedule, and its last result](./media/scheduled-tasks.png)

The **Scheduled Tasks** page, under **Automation** below **Your DeployR Server**
in the navigation pane, manages server-local Windows Task Scheduler
tasks under `\DeployR Companion\`. Companion does not need to remain open, and no user
needs to be logged in. This does not schedule deployments; uploaded content is
activated only when the task's saved status is **Active**.

The page starts with **Your scheduled tasks**, a full-width list showing each saved
task's state, schedule, next run, and last result. Select a task to open its
**read-only details**, saved configuration, SYSTEM verification, and run history.
Use **Edit task** to change it; task actions appear only in this details view.
**Delete task** is in the additional-actions menu.

**+ New task** opens a separate **New scheduled task** form labeled **Not saved yet**.
Editing shows **Edit: task name**, with an **Unsaved changes** indicator when modified.
**Cancel** returns to the list for a new task, or to details for an existing task.
Discarding edits, navigating away, or closing Companion prompts before losing
unsaved changes. Refreshing task status does not reset a draft. Simply browsing,
opening an editor, or cancelling does not change saved tasks.

The Windows task name matches the Companion task name. Names must be unique
(case-insensitive) and contain 1-120 characters; the name field enforces this
length limit. Windows task-name characters `\ / : * ? " < > |`, control characters,
leading/trailing whitespace, and trailing periods are rejected when saving.
The 120-character app limit leaves room for the Task Scheduler folder path.
Internal job GUIDs remain stable for runner arguments, settings, and reports.
Renaming a task and saving also renames its Windows task. The old task is disabled
before its replacement is registered and removed only after registration succeeds;
running jobs cannot be renamed. The automation runner is `DeployRCompanion.Runner.exe`.

Verification runs once without retries. Task Scheduler restarts a scheduled update
job up to twice, 15 minutes apart, only when the task fails to start; a run that
finishes as Busy or Failed is not retried, and the next scheduled run applies.

Prerequisites: run Companion **as administrator on the DeployR server**, with
PowerShell 7 installed at `%ProgramFiles%\PowerShell\7\pwsh.exe`, the DeployR client
module in its standard Program Files location, registry connection settings, and
access to the applications' vendor release/download endpoints. The runner uses
Local SYSTEM and the local registry passcode, not saved user credentials or the
selected server profile. It does not change server authentication settings.

1. Create the applications manually in DeployR first. Each must be a folder-type
   Application with a completed upload and a recognized numeric application build.
   Tasks use `x64`, and the uploaded version needs the matching `x64`
   architecture tag. Firefox/Thunderbird also need a matching plain language-code
   tag such as `en-US`, without a `Language:` prefix. Use **Bulk edit content** to
   label untagged versions after verifying their architecture and language.
2. Open **Scheduled Tasks**, select **+ New task**, and give the task a name.
   Choose applications, language when applicable, daily or weekly timing in the
   server's local time zone, completed-run retention (1-365 days; default 30), and
   **Content version handling**:
   - **Append** (default): always create a new content version.
   - **Overwrite**: replace the existing version only when the item has exactly one
     version. If multiple versions exist, append instead, including when those
     other versions are incomplete or belong to another architecture/language.
     The sole version does not have to be version 1.

   Choose **Uploaded version status**: **In Development** (default) or **Active**. This applies to both Append and Overwrite.
   Active content may become available to deployments immediately.
3. Select **Create task (disabled)** and confirm. When editing an existing task,
   select **Save changes (disables task)** instead. Initial supported application names
   are resolved to existing content GUIDs. Duplicate/missing names or incompatible
   variants are rejected. Later runs use those GUIDs, even if an item is renamed;
   deleted items are never silently recreated.
4. In the saved task's details, select **Verify SYSTEM**. A temporary, on-demand SYSTEM task
   checks registry/module access, DeployR connectivity, required capture/upload
   commands, matching completed content, and vendor release lookups without
   downloading or changing applications. It is removed afterward.
   This is a read-only check, not proof of upload write authorization; the first
   real update verifies the upload and reports any authorization failure.
5. After verification succeeds, select **Enable**. Use **Run now** for a first
   monitored run. Editing and saving a task replaces it in a disabled state
   and requires verification again. Unsaved editor changes do not affect a task.

For each application, a run compares the latest stable vendor release against
completed uploads of the configured architecture/language. Same/older builds
are skipped before downloading. Newer installers are downloaded and validated
using the existing application pipeline and uploaded according to the saved
Append/Overwrite choice. After upload, the version receives the saved
**In Development** or **Active** status, which is read back and verified.
Append preserves existing versions. Overwrite
replaces the sole version's content and metadata, **even if it is active**:
existing references to that version now use the updated content, and its status
becomes the selected status. Item names and existing item/version tags are preserved.
Installers are not executed locally. Changing the desired status does not
relabel already-current applications; same/older builds are still skipped.

The version-handling and status choices are saved only when creating the task or
selecting **Save changes**. Changing either requires re-saving the task,
**Verify SYSTEM**, and **Enable**; saving installs the updated
runner and disables the task. Run logs record overwrites and multi-version append
fallbacks and the verified upload status. **Run now** uses the saved mode/status,
not the current unsaved selections. Run history retains each upload's status,
even if the job is changed later.

The page shows configured applications, scheduler state, last/next execution,
Task Scheduler result codes, the newest 100 reports for the selected task, per-app
results/errors, and the 15 most recent updates from the last seven days. It refreshes
every 15 seconds while visible. Use **Open logs** or **Open selected run log** for
details. **Disable**, **Stop**, and **Delete** are available; stopping does not roll
back completed server changes and can leave an incomplete upload. Deleting a task
removes its task/configuration but retains content and historical logs.

All ProgramData content uses the single `%ProgramData%\DeployRCompanion` root.
Automation settings and logs live in its `Automation` subfolder:

- `%ProgramData%\DeployRCompanion\Automation\Jobs`: saved job definitions, no passcodes.
- `%ProgramData%\DeployRCompanion\Automation\Runs\<job-id>\<run-id>`:
  `report.json`, `activity.log`, worker operation files, and downloaded payloads.
- `%ProgramData%\DeployRCompanion\Automation\Management`: configuration-check diagnostics.
- `%ProgramData%\DeployRCompanion\Automation\runner-errors.log`: runner startup errors.
- `%ProgramFiles%\DeployRCompanionAutomation\<content-hash>`: stable, versioned
  runner installations, independent of the extracted portable ZIP's location.

All local users can browse/read automation data and logs without elevation.
SYSTEM and Administrators retain write access; non-administrators cannot modify
SYSTEM job definitions, verification reports, or runner code. The lock files
(`execution.lock` and `product-updates.lock`) can be opened only by SYSTEM and
Administrators, so a standard user cannot hold them open to block automation or
product updates. Companion repairs the permissions of an existing lock file, or
replaces it, before using it.

Companion creates the automation folder and its permissions when the first job is
saved; no preparation step is needed. Manually granting non-administrators write access still triggers an explicit
protection error and requires administrator permission repair. Do not accept
Explorer's offer to grant permanent Full Control.

Unreadable job or report files, reports whose ID does not match their folder, and
unexpected folders are skipped and listed as warnings on the Scheduled Tasks page
(the first five are shown) instead of disabling the page.

These are administrator/SYSTEM-managed paths; writable/untrusted code locations
and links/junctions are rejected. Completed run folders and their downloads are pruned on
subsequent runs using the job's retention setting; the current SYSTEM verification
is retained so log cleanup does not invalidate an enabled job. A run whose
`report.json` cannot be removed stays listed and is pruned on a later run.
Runs that were stopped, timed out, or cut off by a reboot or power loss are marked
**Interrupted** by the job's next run once they started more than two hours ago,
and are then removed under normal retention. Deleted-job history, management diagnostics, and old runner
installations are retained for review rather than automatically removed.

Jobs cannot overlap: each task ignores duplicate starts and the runner also takes
a cross-job lock. If another job is running, a scheduled job waits up to 30 minutes
for it, checking every 15 seconds, then reports Busy instead of updating
concurrently. SYSTEM verification does not wait. Missed starts run when available;
Task Scheduler restarts a task up to twice, 15 minutes apart, only if it fails to
start. Runs time out after 110 minutes (Task Scheduler hard limit:
two hours). Unattended worker descendants are contained so terminating the runner
does not leave an upload worker running. Individual application failures do not
prevent other applications from being checked; partial failures return nonzero.
A run whose final report cannot be saved also returns nonzero. Saving a report
retries briefly if another program, such as the Scheduled Tasks page, is reading it.
Scheduler exit codes are `0` success/no changes, `1` failure/partial failure,
`2` cancellation/timeout, and `3` another job running.

If verification fails, inspect the selected report and Task Scheduler last result.
Check trusted server certificates and vendor internet access under SYSTEM, not
just your signed-in account. Resolve authorization failures through supported
DeployR configuration; Companion does not bypass authentication. Saving a job
requires the complete portable release's `Runner` folder. Installed runner versions
are not overwritten while tasks are running.

## Server Maintenance

### Server backup

![Server backup options for DeployR content, StifleR, and iPXE Anywhere](./media/server-backup.png)

On the selected local DeployR server, run Companion as administrator and connect
to DeployR. **Server backup** detects the database and registry
`ContentLocation`, falling back to `%ProgramData%\2Pint Software\DeployR` only
when no location is configured. It always backs up the database and exports
`HKEY_LOCAL_MACHINE\SOFTWARE\2Pint Software\DeployR` and its subkeys to
`DeployR-Registry.reg`. A database and registry backup is generally sufficient
before installing DeployR updates. For broader recovery, select **Include
DeployR content folder**, which is off by default. The copy excludes live SQLite database files
and content items marked read-only by DeployR. Unrecognized GUID-named content
folders stop the content backup rather than risk copying built-in content.

Detected StifleR and iPXE products are selected by default; clear their
checkboxes to exclude them:

- **StifleR:** exports the entire StifleR registry subtree, including Server,
  ActionHub, and Dashboard settings. If StifleR Server is installed, it also
  copies the ESE databases offline. Companion checks `SqlHistory` and
  `SqlHistoryDatabaseConnection` under the StifleR Server `GeneralSettings`
  registry key. When SQL History is enabled and its configured local database
  is accessible, it is selected for backup by default. Clear the SQL History
  checkbox to exclude it. A missing, inaccessible, or remote database is
  reported and is not included; only local SQL instances are supported.
- **iPXE Anywhere:** exports detected 2PXE and Web Service registry subtrees.
  If the Web Service is installed, select its SQL database. A 2PXE-only
  installation does not require the Web Service database.

StifleR Server is stopped for its ESE copy and restarted if it was running.
Stop dependent services first. SQL backups require the SqlServer module,
access to each local SQL instance and database, and permission for its service
account to write the backup. Legacy iPXE file-based configuration and
installation scripts are not included; an installed component without a
registry key causes the iPXE backup to fail.

The backup location defaults to `%ProgramData%\DeployRCompanion\Backups` and
can be changed in Settings. SQLite backups use the installed DeployR SQLite
library and an integrity check. SQL backups are copy-only, checksummed, and
verified with `RESTORE VERIFYONLY`. StifleR copies are checked for matching
file sizes. There is no automatic restore or rollback.

Confirming the operation stops DeployRService, interrupting active deployments;
Companion attempts to restart it even if the backup fails. Stop dependent
services separately. External writers can still change the database, files, or
registry while DeployR is stopped. An abrupt termination can prevent service
restart; check and restart it manually if necessary.

Under the Settings backup location, `DeployR-Full-Backup` contains the latest
DeployR database and registry backup. When selected, Robocopy updates the
content copy, skipping unchanged files based on attributes and timestamps, not
block-level changes. It does not delete files removed from the source or retain
previous versions. If content is not selected, any older `ContentRoot` remains
but is not updated and is not part of that run. Each run with additional products
creates a separate `AdditionalProducts-*` folder; old and partial folders are
retained and must be managed manually.

Check `backup-status.json` for `Complete`, `contentIncluded`, the selected
products, and the current `additionalProductsFolder`; do not use an incomplete
run as a restore point. Directory links and junctions are rejected. Registry
exports can contain secrets and must be protected. Other registry settings and
configuration outside the selected content root are not included; restoring
content also requires compatible DeployR built-in content. Copy backups off the
server and test restores.

### Server transfer

![Server transfer with task sequence selection and a choice of destination server or local export](./media/server-transfer.png)

Open **Server transfer** and choose a saved source profile on the left and a
different saved destination profile on the right, then connect to both. The source
dropdown also changes the app's current server and disconnects its previous source
session. If the new source is the selected destination, that destination is
disconnected and must be reselected. Each connection is
independent; save destination credentials in its profile or enter them when
prompted. Select source task sequences, content items, or step definitions across
the three sections, then choose **Review transfer**. Review included dependencies
and destination conflicts before confirming any imports. The confirmation hides
available built-in references by default; clear **Hide built-in references** to
show them. Unavailable built-in dependencies remain visible because they block
dependent items.

The activity log opens during transfer operations and identifies the server and
inventory type being loaded. It also reports completed inventory timings and
source exports; slow server requests or retries can take time.

Content exports include all versions, remain compressed as WIMs, and are staged
under `%ProgramData%\DeployRCompanion\Transfer`. You need read and export
permissions on the source, import permissions on the destination, and enough local
disk space for the staged content. A same-ID conflict requires an explicit
overwrite or skip; a same-name, different-ID conflict can only be skipped until
resolved on the destination. Selected items of the same type that share a name
are also flagged for review, because only one of them could be created; skip them
or cancel and rename them on the source. Built-in (read-only) step definitions and content
items are not exported or imported. When custom items reference them, Companion
checks the destination for the required IDs and pinned versions without comparing
their content; missing built-ins, items not marked read-only, or missing versions
block their dependents. The DeployR Entra enrollment-token item is an exception:
its content is never exported or transferred, and Companion does not block dependent
items based on its absence or read-only status. DeployR may still reject an import
if it requires a missing reference. The task sequence retains the reference; configure
the token separately on the destination if enrollment is needed. Server backups also
exclude the token's content folder. If a single-file source has no hash and DeployR generates
one during import, Companion verifies it against the staged file's SHA-256.
Skipping a
dependency blocks its dependents. References generated dynamically by scripts
cannot be discovered reliably and must be checked separately.

Alternatively, check **Export to a local folder instead** on the destination
side. Select a folder on the computer running Companion and confirm the export.
The output includes the selected items, custom dependencies, compressed content
versions and a `plan.json` dependency manifest. Built-in dependencies are listed
in the manifest but not exported; they must exist on the eventual destination.
Exports use a new folder for each run, retain the protected ProgramData staging
folder, and never import into a server. Failed exports may leave partial files.

Successful transfers remove their staging folder. Cancelled, skipped, or failed
transfers retain it for inspection; the path appears in the activity or
notification. Staging is restricted to the current user, administrators, and
SYSTEM, but can contain deployment content and configuration. Imports are not
transactional: a failure or cancellation can
leave items already imported on the destination. Check the activity and destination
inventory before retrying.

## Diagnostics

### Local server diagnostics

**Run Companion as administrator directly on the DeployR server.** Select its local
server profile, expand **Diagnostics > Troubleshooting**, choose a page, and
select **Run checks**. Each page runs only its own checks:

| Page | Checks |
| --- | --- |
| Prerequisites | Services, installed runtimes and tools, 2Pint product releases, endpoint reachability, Windows Firewall rules, and StifleR integration |
| Databases & certificates | DeployR and iPXE Web Service database connections, certificate validity, and live TLS bindings |
| Boot images & content | Content volume space, downloaded runtime versions, content sync, ADK paths, and, when connected, Windows x64 boot-image generation, local image files, and assigned content items and versions |
| PlatformR Status | Product license and service certificate expiry (warning within 30 days), licensed node usage (warning at 90%), the online services heartbeat (warning after 24 hours), and every infrastructure service's approval, online state, and heartbeat (warning after 15 minutes). Also confirms that the local DeployR, iPXE Anywhere, and 2PXE services are registered |
| Event logs | Warnings and errors from the DeployR, iPXE Web Service, 2PXE, and StifleR event logs, plus .NET Runtime errors, application crashes and hangs, and failures of 2Pint services from the Windows Application and System logs. Choose the last 24 hours, 3 days (default), 7 days, or 30 days |

![Troubleshooting navigation and the Prerequisites page before running checks](./media/diagnostics-prerequisites.png)

Other diagnostic pages: [Databases & certificates](./media/diagnostics-databases.png),
[Boot images & content](./media/diagnostics-boot.png),
[PlatformR Status](./media/diagnostics-platformr.png), and
[Event logs](./media/diagnostics-events.png).

Event logs groups repeated events by log and event ID, with the count, first and
last time, a likely cause for known issues (such as SQL, authentication,
heartbeat, certificate, access, file, and disk or memory problems), and the
latest message (shortened). Events within 2 minutes of a service stop, start, or
Windows restart, and known shutdown noise such as canceled tasks, are marked
**Info**. .NET errors and crashes from non-2Pint programs are listed for context.
Changing the window clears the previous Event logs results.

PlatformR is the upcoming name for the StifleR core services, including
licensing and infrastructure services. StifleR remains the bandwidth and P2P
product. The PlatformR Status page reads the StifleR/PlatformR API as the
current Windows user, so that account needs dashboard access.

Server health checks work even when the DeployR API is down. Connect in
Companion to include the boot-image checks.

Results show **Fail**, **Warning**, **Info**, **Pass**, or **Skipped**. Fail is
red, Warning is yellow, Pass is green, and Info and Skipped are gray. Check details
explain what was verified and what to review. For example, a local HTTP response
doesn't prove a client can connect, and an integrated SQL connection tests the
current Windows user, not the DeployR service account.

If the StifleR API endpoint reports HTTP 401 or 403 over HTTPS, select
**Sign in to test API** on that result to test read-only access to the license
API with a Windows account. Credentials are not saved or used for other checks.
The StifleR Client should not be installed on the DeployR server.

The iPXE Web Service check uses the SQL connection configured in the registry.
When only a SQL instance is configured, it checks the product's default
`iPXEAnywhere` database. It does not search for similarly named databases.

**Export full report**, available on every page, runs all checks and saves them
to one text file, regardless of the current page or filter. It does not include
the manual sign-in test, connection strings, credentials, or raw logs. Event log
messages are included in shortened form. Review machine names, endpoints,
and content names before sharing it. Checks do not modify server configuration,
start services, or regenerate boot images.

### Deployment analysis

1. On the DeployR server, open **Diagnostics → Deployment analysis**. Companion
   lists the computer log ZIPs in the content library's `Logs` folder (for
   example `D:\DeployRContentLib\Logs`), newest first. DeployR names them
   `yyyyMMdd_HHmmss_COMPUTERNAME.zip`; other files such as `Sync.log` are
   ignored. Type in **Filter by computer name** to narrow the list, and select
   **Refresh** to pick up newly uploaded logs.
2. Select a log. It opens as its own page under **Deployment analysis**, named
   after the log file (for example `20261218_084537_CLIENT`). The 8 most
   recently opened logs stay in the menu so you can switch between them.
3. To analyze a copied log, choose **Open another file** and select a log ZIP,
   `DeployR.log`, `DeployR-StepResults.json`, or `DeployR-DownloadStats.json`.
   When you open a single file, Companion also reads the others if they are in
   the same folder.
4. Each log page has four sections:
   - **Overview** (open by default): total time, restarts, failed steps, and
     download savings; a time breakdown (starting DeployR, waiting at the web
     prompt, running steps, downloading, restarting); device, network,
     deployment, and version details; logged warnings and errors, each linked
     to its step; and findings with suggested next steps.
   - **Task sequence steps**: a timeline and every step in run order, indented
     by group, with its result and duration. Expand a step for its path, times,
     return code, restart, content, downloads, and its own log lines; download
     progress lines are collapsed. Use **Problems only**, **Show steps that did
     not run**, and **Longest first** to narrow the list, and **Copy log lines**
     to copy a step's lines.
   - **Download info**: totals from `DeployR.log`, where each download came
     from (DeployR server, peers, or local cache), speeds, and retries.
   - **Log files**: the files in the ZIP. **Open** extracts a file to your temp
     folder and opens it; **Extract all and open folder** extracts the ZIP.
   Potential improvements and time savings are estimates.

![Deployment analysis overview with hardware, task sequence, timing, and findings](./media/deployment-analysis-overview.png)

![Deployment analysis task sequence steps with outcomes and durations](./media/deployment-analysis-steps.png)

![Deployment analysis download information with sources, speed, and retries](./media/deployment-analysis-downloads.png)

![Deployment analysis log files available to open or extract](./media/deployment-analysis-log-files.png)

`DeployR.log` is the main source. Without it, steps come from
`DeployR-StepResults.json`, and the overview, step log lines, and restart
details are not shown. Device details use only the documented
[task sequence variables](https://documentation.2pintsoftware.com/deployr/reference/task-sequence-variables),
so they appear for any task sequence. Times are shown in the device's time zone
(from the `TIMEZONE` variable), or this PC's time if the log does not record it.
When Windows PE starts with a clock that is ahead and is set back during the deployment,
Companion moves the earlier log and download times by the same amount so durations stay correct.

Companion also flags:

- **Restarts DeployR did not request**, such as a BIOS update installed by a
  vendor tool. The interrupted step is shown with an unexpected restart and its
  running time without the restart.
- **A boot media version mismatch**, when the DeployR client in the boot image
  differs from the DeployR server version.
- Steps that logged an error but did not fail, and logs that end before the task
  sequence finished.

The content library location comes from the DeployR `ContentLocation` registry
setting (default `%ProgramData%\2Pint Software\DeployR`). On a computer without
DeployR, or if the folder cannot be read, the page explains why and
**Open another file** still works. The timestamp in the list is the one in the
file name. If only some log files are available, Companion shows the sections it
can build from them. Analysis runs locally without a DeployR connection and does
not change the files; it extracts files to your temp folder only when you open
them from **Log files**.

### OSD history

DeployR's `Logs` folder can be cleaned at any time. **Diagnostics → OSD history**
keeps what you need to follow your deployments over time.

![OSD history with totals and the list of saved deployments, using sample data](./media/osd-history.png)

1. On the DeployR server, select **Collect now**. For each computer log ZIP that is
   not saved yet, Companion copies `DeployR.log`, `DeployR-StepResults.json`, and
   `DeployR-DownloadStats.json` to `%ProgramData%\DeployRCompanion\OSDHistory` and
   saves a JSON summary next to it. DeployR's own logs are never changed.
2. Choose a period, or search by computer, task sequence, result, user, or model. The
   totals show the deployments, how many succeeded, failed, or have no final result,
   the average run time of the successful ones, and the amount downloaded.
3. Use **Columns** to choose what the list shows. Cache downloads, model, restarts, and
   failed step are available but hidden at first. The choice is saved immediately.
4. Select a deployment to open its [Deployment analysis](#deployment-analysis), even
   after DeployR's own copy is gone.

This example downloaded most of its content from peers. The peer figures are simulated.

![Analysis of a saved deployment with 78% of its content from peers or cache](./media/osd-history-analysis-overview.png)

![Share of each download that came from peers, the DeployR server, and the local cache](./media/osd-history-analysis-sources.png)

![All downloads with their size, source, time, and speed](./media/osd-history-analysis-downloads.png)

**Started by** shows the `DEPLOYRUSER` variable from the log. It is the signed-in user
when the task sequence uses user authentication, and otherwise the method, such as
`Passcode`. A log that cannot be read is reported and tried again next time.

**Settings → OSD history** controls collection and cleanup:

![OSD history settings with collection at startup and a limit by time](./media/osd-history-settings.png)

- **Collect deployment logs when Companion starts** is off by default. Companion does
  not collect while it is closed.
- **Limit the history by** time (12 months by default), size in MB, or not at all. The
  limit is applied each time logs are collected; **Collect now** uses the limit shown in
  Settings, even if you have not saved it. With a size limit, the oldest
  deployments are removed first and the newest one is always kept.

## 2Pint Software

### 2Pint Software updates

![Product updates comparing installed and available versions of StifleR Server and DeployR](./media/product-updates.png)

**2Pint Software > Product updates** is operational only when running directly on
the **selected local DeployR server**, identified by its machine registry URL and
local installation. Remote profiles show an explanation with update actions disabled.
When Companion starts on the local server, and whenever you select **Check versions**
or refresh Home, it checks the official
[DeployR release feed](https://releases.2pintsoftware.com/deployr/release.json) and
[StifleR release feed](https://releases.2pintsoftware.com/stifler/release.json),
scans Companion's ZIP folder for product ZIPs, and copies newer ZIPs from your
Downloads folder into it. A check installs nothing and changes no server, but it
does copy files; see [Upgrade from a ZIP file](#upgrade-from-a-zip-file).

1. Review installed versions, the available release/bundle versions and channels,
   and locally installed StifleR component versions. Failed checks are explicit.
   Stable releases are selected by default; **Include preview releases** is an
   explicit, session-only opt-in. Each product's details show where its upgrade
   would come from: an **Online release** or a **Local ZIP**.
2. Run Companion **as administrator**, stop deployments/other maintenance, and
   take verified database backups. Select products with available upgrades and
   choose **Review and upgrade selected**. Review the maintenance warning and
   staging location before confirming.
3. An online release downloads into `2Pint Software Updates\<product>\<version>\<run>`
   under the effective storage root described below, then extracts there. The worker
   verifies the official ZIP SHA-256, MSI metadata and 2Pint publisher signatures.
   A local ZIP extracts into the same layout without a download and gets the same
   MSI metadata and publisher checks, but no ZIP checksum comparison (Companion has no
   published checksum for a file you supply). Missing/ambiguous installers and changed
   versions stop the operation.
4. StifleR is processed before DeployR. Only installed StifleR Server, Dashboards,
   WmiAgent, ActionHub and Beacon components are considered. Missing components
   are not installed; components with equal/newer MSI versions are skipped.
   Bundle availability is compared with the StifleR **Server** version, not each
   independently versioned auxiliary component. Standalone auxiliary components
   are listed but do not enable a StifleR Server upgrade.
5. After a successful installer, Companion sets its product service to Automatic
   and starts it if needed, then checks upgraded services again after all installs.
   This applies to StifleR Server, WmiAgent, ActionHub, Beacon and DeployR; Dashboards
   has no corresponding service. An absent service or startup failure stops the
   sequence and is reported for manual attention. Installation cannot be cancelled or closed through
   Companion after confirmation. No automatic reboot is requested; exit codes
   3010/1641 stop remaining installers and report a manual reboot requirement;
   the service for that installer is not started before the reboot.
   Failures stop the sequence; completed upgrades are not rolled back.
   If an installer fails, for example because a program uses its files, Companion names
   the programs that Windows Installer reported and offers **Retry installer**. Close
   them, then retry. Companion checks the installed versions again and continues with
   only what is still missing, including the other components of a partly upgraded
   product, and rechecks every upgraded service. If the available release changed in the
   meantime, it stops so you can review the upgrade again.

   ![Dialog naming the program that blocked an installer, with a button to retry](./media/product-upgrade-retry.png)
6. After every selected upgrade succeeds without a reboot requirement, Companion
   removes installer files older than the two newest versions of the upgraded
   products, without another prompt. The upgrade confirmation says so. See
   [Clean up old installers](#clean-up-old-installers).
7. Review **Open update logs** for activity, requests/results and MSI logs under
   `%ProgramData%\DeployRCompanion\Runs`. Reconnect after maintenance to reload the
   DeployR client/module. Reboot manually if required, then refresh and review any
   remaining upgrades.

No automatic database backup, rollback, missing-product installation or EXE-only
bundle installation is provided. Existing Companion scheduled jobs must be idle;
an existing automation execution lock prevents overlaps with this upgrade operation.

#### Upgrade from a ZIP file

Use this when the server cannot reach the release feed, when you already downloaded
a build, or when you want a build that is newer than the published release.

1. Download the product ZIP from 2Pint Software and keep its name, for example
   `DeployR-1.4.2651.3279.zip`. Companion recognizes `DeployR-<version>.zip`,
   `StifleR-<version>.zip` and `StifleRServer-<version>.zip`, with an optional
   browser suffix such as ` (1)`. The version in the file name is how Companion
   finds the right ZIP before opening it; other names are ignored.
2. Do one of the following:
   - Leave the ZIP in your **Downloads** folder. Each version check copies the newest
     matching ZIP that is newer than the installed product into the ZIP folder.
     Companion reads Downloads but never changes or deletes anything there. A file
     that is still downloading, changed while it was copied, or is not a readable
     ZIP is not copied. Retry the import by selecting **Check versions** after the
     download is complete and the file is stable and readable.
   - Save the ZIP directly in the ZIP folder,
     `%ProgramData%\DeployRCompanion\ProductZips`. **Open ZIP folder** on the Product
     updates page opens it. Companion creates the folder when it checks versions.
3. Select **Check versions**, or restart Companion on the server. A product with a
   usable ZIP shows **Update available from local ZIP**, its source, the ZIP path, and
   the latest online release for comparison. If a copy from Downloads was skipped or
   failed, the product's details say why.
4. Select the product, choose **Review and upgrade selected**, and confirm. The
   dialog lists the ZIP name and size. The upgrade then follows the same steps as
   an online release.

How Companion chooses between a ZIP and the online release:

- A ZIP is only an upgrade for an installed DeployR or StifleR Server, and only when
  its version is newer than the installed one. It is never a downgrade or reinstall.
- The higher version wins. When the ZIP and the online release have the same version,
  the ZIP is used because nothing has to be downloaded.
- If the online check fails, a usable ZIP is still offered and the status says the
  online check failed.
- If the same version is already in the ZIP folder with a different size than the
  Downloads copy, Companion keeps the ZIP folder copy and says so. Delete it if you
  want the Downloads copy imported.

What Companion verifies before it installs from a ZIP:

- The ZIP is the same file you reviewed. Its name, size and last-modified time
  are checked again when the upgrade starts, and a changed or replaced ZIP stops it.
- The ZIP's SHA-256 is written to the activity log. Companion does not compare it with
  a published value for a ZIP you supply, so compare it yourself with the checksum 2Pint
  published for that build if you need that assurance.
- Every installer must have a valid Authenticode signature from 2Pint Software and
  the 2Pint Software manufacturer. The version of the product being upgraded must
  match the version Companion offered. These checks run again immediately before each
  installer starts.

**Trust note.** The ZIP folder, like the rest of
`%ProgramData%\DeployRCompanion`, can only be changed by administrators and SYSTEM; see
[Administrator rights and protected data](#administrator-rights-and-protected-data).
To save a ZIP there directly, use an elevated Explorer window or PowerShell, or leave
it in Downloads and let Companion copy it. The signature and version checks still
reject modified or unsigned installers and anything that is not newer than what is
installed, but install only ZIPs you downloaded from 2Pint Software.

#### Clean up old installers

Downloaded and extracted installers accumulate. Companion keeps the **two newest
versions** of each product, DeployR and StifleR Server, plus the **installed version**
(so a repair or reinstall stays possible), and removes older ones.

- **Manual.** On a local server, run Companion as administrator and select **Clean up
  old installers...**. Companion shows what it would remove, with versions, sizes and
  paths, and what it keeps. Nothing is removed until you confirm. If there is nothing to
  remove, it says so.
- **Automatic.** After a fully successful upgrade, with no reboot required, Companion
  removes old installers of the products that were just upgraded, without another
  prompt. A cleanup problem is reported but does not fail the upgrade.
- **What counts.** A version counts only when it is a readable ZIP in the ZIP folder or
  a finished extraction under `2Pint Software Updates\<product>\<version>` in the
  effective storage root. An empty, truncated or failed download cannot push a real
  installer out of the two newest. Everything below the second-newest version is
  removed, in either location, except the installed version. An upgrade that fails
  before anything from its staging run was installed removes that staging run. A
  version check skips an unreadable ZIP and offers the next readable one.
- **What it never touches.** Your Downloads folder, installed software, update logs
  under `Runs`, and files in other locations.
- The StifleR Client application page also reads the extracted packages in the
  same storage folder as a cache, so cleanup trims that cache. The newest cached
  versions stay.
- Cleanup shares the upgrade's lock, so it cannot run while an upgrade is staging or
  installing. It rebuilds its list when you confirm and removes only items that are
  still eligible and were shown to you.

Limitations for ZIP upgrades and cleanup:

- Companion runs the same MSI upgrade as for an online release. Some manual upgrade
  scripts, such as `Update-2PintStifleRFromZip.ps1` in 2PintLabs, also close Event Viewer, the
  Config Editor and the Log Viewer, start services afterward, update 2PXE from its own
  archive, and regenerate the boot image after a DeployR upgrade. Companion does none of
  these, so do them yourself where your environment needs them.
- Only DeployR and StifleR Server bundles are supported. A ZIP cannot install a
  product that is not already installed.
- The version checks and cleanup run only on the local DeployR server, and the upgrade
  and cleanup require administrator rights.

## Support

![Support page with project links, community help, and application upload authentication guidance](./media/support.png)

The **Support** page sits immediately above **Settings** in the
navigation pane. It links to the Companion and DeployR GitHub repositories and
lists the public HTTPS hosts used for catalog access, WinPE driver packs,
application release checks/downloads, and Office package creation. Companion also
contacts `api.github.com` on every launch to check for a newer Companion release;
see [Version and Companion updates](#version-and-companion-updates). All support
is provided by the community. Log issues on [GitHub](https://github.com/gwblok/DeployRCompanion/issues);
ask for help in [r/DeployR](https://www.reddit.com/r/DeployR) or the
[2Pint community on WinAdmins Discord](https://discord.gg/winadmins). DeployR and StifleR Dashboard hosts are environment-specific and are shown by
the URLs configured in **Settings**. Application and Office uploads use the authenticated
DeployR API locally and remotely. Remote administration must allow the client's
server-observed address, and the connection must have permission to create and
update content.
Office setup and downloaded installers can contact additional CDN endpoints; use the
linked Microsoft 365 endpoint list and your
organization's network logs for the complete allowlist. URLs embedded in
imported step definitions are outside the Companion app's own network requests.
For official guidance, see the
[DeployR product documentation](https://documentation.2pintsoftware.com/deployr).

## Settings

### Connection and client status

The header shows whether DeployR.Utility is available in ProgramData or at an
external path, along with the module manifest version and client assembly
version. The path is available in the status tooltip. Missing or unreadable
modules are reported explicitly; unavailable version information is shown as
unknown rather than guessed. Downloaded clients have a `companion-client.json` tag
in their version folder containing the source server, download time, module
path, module version, and client version. Versions are read again from the local
files on launch.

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

### Storage and settings

![Settings for server profiles, server URLs, download storage, and backup location](./media/settings.png)

By default, the cached catalog, operation requests and logs, downloaded clients,
and downloaded companion content are under `C:\ProgramData\DeployRCompanion`.
Settings are in the registry, in
`HKLM\SOFTWARE\2Pint Community\DeployRCompanion`.
Light, dark, and Windows system theme options are available.

Use **SourceRepo** to choose where downloaded content is stored. Configure an existing absolute local or UNC path
for each server profile, for example `D:\SourceRepo`, then **Save settings**.
Home shows the current SourceRepo preference, including unsaved edits; viewing
Home does not save them. ProgramData remains the location for app settings and
logs regardless of SourceRepo, and is also the download fallback. Home distinguishes
these uses rather than labeling all content as stored in ProgramData.
Only when the selected profile matches this machine's DeployR server does Companion
try that SourceRepo. It must exist and permit folder creation and file writes.
Remote use, an empty setting, or an inaccessible folder uses fixed ProgramData
folders instead; an inaccessible SourceRepo produces an explicit activity warning.
The confirmation dialogs show the effective download location.

| Content | Writable local SourceRepo | Fallback |
| --- | --- | --- |
| Application installers | `<SourceRepo>\Applications` | `%ProgramData%\DeployRCompanion\Applications` |
| Office | `<SourceRepo>\Office` | `%ProgramData%\DeployRCompanion\Office` |
| Imported step content | `<SourceRepo>\Content` | `%ProgramData%\DeployRCompanion\Downloads` |
| Product upgrades | `<SourceRepo>\2Pint Software Updates` | `%ProgramData%\DeployRCompanion\2Pint Software Updates` |
| Product ZIP drop folder | `%ProgramData%\DeployRCompanion\ProductZips` (always, SourceRepo does not move it) | `%ProgramData%\DeployRCompanion\ProductZips` |
| OSD history | `%ProgramData%\DeployRCompanion\OSDHistory` (always, SourceRepo does not move it) | `%ProgramData%\DeployRCompanion\OSDHistory` |
| Step builder | `<SourceRepo>\StepBuilder` | `%ProgramData%\DeployRCompanion\StepBuilder` |
| WinPE driver packs | `<SourceRepo>\DriverPacks\X64\WinPE` | `%ProgramData%\DeployRCompanion\DriverPacks\X64\WinPE` |

The catalog, client downloads and operation logs stay in ProgramData, and settings
and saved passcodes stay in the registry. The product ZIP drop folder and the
`product-updates.lock` file that serializes product upgrades and cleanup also stay in
ProgramData.
Scheduled application jobs capture the local server's SourceRepo when saved.
After changing SourceRepo, re-save and verify each job to update it.
SYSTEM must have access to that path; otherwise those jobs log the fallback and
retain downloads in their protected ProgramData run directory. Downloads staged
outside a scheduled run directory are not deleted by run-history retention.

**Settings** changes are written only when you select
**Save settings**. Connecting, starting an operation, switching profiles, or closing
the app does not save these edits. Unsaved values can be used during the current
session but are discarded on exit. This includes adding/removing server profiles
and choosing a default. Office settings remain a separate exception: all four
Office profiles save automatically as they change, as does the choice of OSD history columns. Application options and
step-definition searches/selections reset each launch, even after **Save settings**.

#### Multiple DeployR servers

1. In **Settings**, select **Add server**, name the profile, and enter its DeployR
   URL. Empty URL fields start with `https://`, and the labels show examples with
   DeployR port **7281** and Dashboard port **9000**. The Dashboard URL is suggested
   using the same hostname and `/Dashboard`; you can edit its hostname or port.
   Manual Dashboard addresses are preserved when you change the DeployR URL.
2. Enter that server's passcode and optionally select **Save passcode (encrypted for
   this Windows user)** and **Automatically connect to DeployR at startup**. Select **Save settings**.
   Each profile has its own encrypted passcode, auto-connect preference, and SourceRepo.
3. Select **Make default**, then **Save settings**, for the profile to use whenever
   the app launches.
4. Use the server selector beside **Connect** to switch profiles. Switching keeps
   the previous profile's edits in memory, discards its authenticated session, and
   restores the selected profile's connection settings. Select **Connect** to sign in.
5. To delete a profile and its saved passcode, select **Remove server** and confirm.
   Select **Save settings** to persist the removal. Removing the default makes the
   first remaining profile the default.

The client module path, theme, Office options, and current-session application
selections are shared across servers. The local DeployR server is offered as a profile when
detected, but it does not replace your chosen default.

The optional saved passcode is stored in the app's registry settings using Windows DPAPI
protection for the current Windows user on the current computer. Copying the
app or settings to a different user/computer does not transfer a usable passcode;
re-enter it there. Other administrators on the same computer share the settings
but cannot decrypt your passcode, so they see the same warning. If decryption
fails, the app displays a warning and leaves
the password field empty. Uncheck **Save passcode (encrypted for this Windows user)** and save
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
Encryption protects the saved value, not against processes running as your
Windows user or an administrator. Keep the option disabled on shared accounts.

#### Administrator rights and protected data

The app always runs as administrator. Windows shows a UAC prompt when it
starts, and the app refuses to start without elevation, including when a
compatibility setting suppresses the prompt. It installs software, runs PowerShell
and changes DeployR and StifleR, and it runs and publishes files kept in
`%ProgramData%\DeployRCompanion`. If standard users could change those files or the
settings, they could plant code or redirect paths that the elevated app then uses.

- **Settings** are stored as JSON in the `Settings` value of
  `HKLM\SOFTWARE\2Pint Community\DeployRCompanion`. This is a community key, not a
  2Pint Software product key. Only SYSTEM and Administrators can read or change it.
  The app refuses to start if the key is owned by, or can be changed by, an account
  that is not an administrator.
- **Data folder.** Companion creates `%ProgramData%\DeployRCompanion` so that only
  SYSTEM and Administrators can change it; other users can still read it. If the
  folder already exists, it is checked once and then locked in place, including its
  contents. Folders that already have their own
  protected permissions that do not let ordinary users change them, such as
  `Automation` and backup or transfer staging, are left as they are and not searched.
  Later starts only confirm the lock.
- **Your own folders.** SourceRepo, the backup folder and the folder that contains
  `DeployRCompanion.exe` are not locked by the app. Keep them writable only by
  administrators: the elevated app runs and uploads installers from SourceRepo and
  loads code from its own folder.

The one-time check refuses to lock the data folder, changes nothing, and lists up to
ten items when any item:

- is a symbolic link, junction or hard link;
- is owned by an account that is not an administrator;
- has its own permission that lets ordinary users (for example Users, Everyone or
  Authenticated Users) change it; or
- cannot be listed or checked.

To fix it:

1. Review each listed item and delete anything you do not recognize.
2. For an item you trust, run these commands in an elevated terminal, replacing
   `<path>` with the item's path:

   ```powershell
   takeown /F "<path>" /A /R /D Y
   icacls "<path>" /reset /T
   ```

3. Remove links and hard links.
4. Start DeployR Companion again. It locks the folder and starts normally.

To check the result, run `icacls "%ProgramData%\DeployRCompanion"` in an elevated
terminal. It should list only `NT AUTHORITY\SYSTEM` and `BUILTIN\Administrators`
with full control `(F)` and `BUILTIN\Users` with read and execute `(RX)`.

## Shared tools

### PowerShell window: examples and live console

Choose **PowerShell** in the top bar to open a separate window, **DeployR Companion -
PowerShell**, with two tabs. It stays open next to the app, follows the section you are
on and the app's light or dark theme, and closes with Companion. Messages about the
window, such as "No commands yet" when copying an empty Live tab, appear in the window
itself.

#### Examples tab

Changing sections loads standalone examples for that area; actions also append
relevant PowerShell equivalents as they run. Choose **Copy** to copy the displayed
examples and recent action history. The tab is a read-only guide, not a terminal:
copying or viewing commands does not execute them. Review placeholders, permissions,
target servers, and destructive-operation warnings before running anything.

Passcodes, tokens, and Dashboard credentials are never included. Some workflows
combine PowerShell with local C# packaging or Dashboard-authenticated APIs; the tab
labels these limits rather than claiming its example is the exact code Companion ran.
Sections that are not implemented show that status instead of inventing an operation.

#### Live tab

The Live tab shows the real PowerShell commands Companion's worker runs, as it runs them.
Unlike the Examples tab, these are the commands the worker actually executed, so you can
watch the GUI and learn the DeployR cmdlets at the same time. The window opens on Examples
until commands have run, then opens on Live; it also switches to Live when commands start
arriving, until you pick a tab yourself.

Each operation gets a header, then the commands (`PS>` prefix), a short comment on why
each step happens, and a final `Completed`, `Failed` or `Cancelled` line. Use
**Commands only** to hide operation headings, explanations, and results in the feed
and exported script. **Follow** keeps the latest result in view; turn it off to read
earlier commands. **Clear** empties the Live tab.

**Copy as script** and **Save as .ps1** turn what the Live tab showed into a script with
a help header and one sign-in. Review it before running: it repeats the commands but
not Companion's checks between them, and it may rely on variables set by earlier lines.

Passcodes, tokens and passwords are never shown. The passcode appears as
`-Passcode (Read-Host 'DeployR passcode' -MaskInput)`, so the script prompts for it.

Limits: the Live tab covers the DeployR cmdlet steps: step-definition downloads and imports,
server inventory and content-edit reads, application, Office and StifleR client uploads,
transfer, WinPE driver packs and backup. Reads that repeat per item are shown once with a
note that they repeat. It does not yet
show steps that are C# only or not DeployR cmdlets: Office Deployment Tool download, Dashboard API
uploads, MSI and signature checks, and product upgrades; the Examples tab covers those with
illustrative snippets. The SQLite backup appears as a
note because it has no cmdlet. A transfer uses one worker per server, so the Live tab
shows both servers' commands, each after its own `Connect-DeployR` line. It keeps
up to the latest 3,000 lines, dropping the oldest 500 at a time, and clears when
Companion closes. Lines that arrive while the Examples tab is open appear when you
return to Live.

## Troubleshooting and limitations

- If DeployR Companion stops because its data folder may have been changed by someone
  who is not an administrator, follow the listed `takeown`/`icacls` steps; see
  [Administrator rights and protected data](#administrator-rights-and-protected-data).
  If it says it must run as administrator, start it from an elevated account and
  remove any compatibility setting or `__COMPAT_LAYER=RunAsInvoker` that suppresses
  the UAC prompt.
- If client extraction fails, start the app as administrator and confirm enough
  disk space is available. The operation log is under `Runs` in the data folder.
- If a ZIP is not offered on **Product updates**, check that its name is
  `DeployR-<version>.zip`, `StifleR-<version>.zip` or `StifleRServer-<version>.zip`,
  that the product is already installed, that the ZIP's version is newer than the
  installed one, and that the download finished and the file opens as a ZIP. Then
  select **Check versions**. The product's details explain a skipped Downloads copy.
- If a ZIP upgrade stops before installing, the ZIP changed after you reviewed it, an
  installer's version does not match the ZIP name, or an installer is unsigned or not
  from 2Pint Software. Download the ZIP again from 2Pint Software, select **Check
  versions**, and review the upgrade again. Details are in the update logs.
- If **Clean up old installers...** reports nothing to remove, each product already
  has no more than two versions in the ZIP folder and the package folder.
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
- If Companion reports a XAML startup error, rebuild with `Build-WinUI.ps1`
  and copy the complete release folder. The build verifies the application's
  compiled XAML resource index is present; do not omit `DeployRCompanion.pri`.
- The EXE is an unsigned development build. Organizations requiring
  signed applications need a code-signing step before distributing it.
- Task sequences and Scripts are placeholders.
- Automatic client download currently supports x64 only and assumes the client
  WIM location used by the current DeployR bootstrap. Existing installed modules
  can be selected in Settings. PowerShell 7 must be installed separately.
- The app does not automatically update an extracted client when the server is
  upgraded. Download a new client after an upgrade when appropriate.

## Tests

Run the isolated worker, product-update, and UI tests from the `CompanionApp` folder:

```powershell
pwsh -NoProfile -File .\Tests\CompanionWorker.Tests.ps1
pwsh -NoProfile -File .\Tests\ProductUpdates.Tests.ps1
pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1
```

For focused connection-field and server-profile checks, run
`pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1 -ServerProfilesOnly`.
STA mode enables the copy-shortcut clipboard checks.
For explicit-save, Office-profile retention, and session-reset checks, run
`pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1 -PersistenceOnly`.
For Scheduled Tasks page/navigation checks that do not create or alter tasks, run
`pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1 -ScheduledTasksOnly`.
For category headings, placeholder pages, and startup/disconnect navigation checks, run
`pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1 -NavigationOnly`.
For the shared guide, contextual links, and narrow-window navigation, run
`pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1 -HelpOnly`.
For connection and navigation during a delayed product check, run
`pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1 -BackgroundProductCheckOnly`.
This test requires local DeployR registry settings and uses a copied worker and mock server.
The C# test project also covers isolated automation runs, verification
gates, overlap prevention, retention, and daily/weekly SYSTEM task definitions;
worker tests cover GUID binding and safe unattended upload behavior.
Product update tests use fixture ZIPs and mocked release feeds, signatures,
installed inventories and installer execution. They do not upgrade this computer.
They cover local ZIP selection (including offline use and ZIP-versus-online
precedence), the copy from Downloads, the checks that stop a changed or mismatched
ZIP, mixed online and ZIP upgrades, the keep-two-newest cleanup, and the worker
dispatch of those operations. The UI test also checks that the Product updates
page explains the ZIP folder and Downloads scan and keeps its actions disabled for
remote servers.

For the settings and worker-bridge tests, use a .NET 10 SDK:

```powershell
dotnet run --project .\Tests\WinUITests\WinUITests.csproj
```

If using the user-local SDK rather than PATH:

```powershell
& "$env:LOCALAPPDATA\DeployRCompanion\BuildTools\dotnet\dotnet.exe" run --project .\Tests\WinUITests\WinUITests.csproj
```

The worker tests use mock GitHub responses and a mock DeployR module; they do not
import anything into a server. Mocked client setup tests require administrator
rights and are skipped otherwise.
The UI test requires a published EXE, an interactive desktop and an elevated
PowerShell session, because the app requires administrator rights. It also
uses an isolated ProgramData directory and mock server; it does not change a real
DeployR server. It keeps its settings in a temporary
`HKCU\Software\2Pint Community\DeployRCompanionTests\<guid>` key, selected with the
`DEPLOYRCOMPANION_TEST_SETTINGS_KEY` environment variable, and removes it afterwards.
The bridge tests verify DPAPI compatibility with PowerShell
in both directions, actual worker process reuse, cancellation, and recovery. The
data-folder lockdown and machine-key protection tests run only in an elevated
session and are skipped otherwise.
