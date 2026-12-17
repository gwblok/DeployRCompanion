# DeployR Companion Changelog

Brief project updates; each category's changelog has more detail.

## 2026-12-17

- The native **WinPE driver packs** page now shows which HP, Dell, and Panasonic WinPE driver
  packs are already on the connected DeployR server, before you download or prepare anything. Each
  card shows the uploaded pack version, content version, status, last update, and older versions.
  The check is read-only, runs when you open the page, connect, refresh, or publish, and appears in
  the PowerShell window. After preparation, the summary says whether that version is already
  uploaded. See [WinPE driver packs](./CompanionApp/Readme.md#winpe-driver-packs).

## 2026-12-16

- Added a live PowerShell console to the native app. The top-bar **PowerShell** button now opens one
  pop-out window, **DeployR Companion - PowerShell**, with an **Examples** tab (the per-section
  examples that used to be a side panel) and a **Live** tab that shows the real PowerShell commands
  the worker runs for step-definition downloads and imports, server inventory and content-edit
  reads, application, Office and StifleR uploads, transfer, WinPE driver packs and backup, so
  people can learn the DeployR cmdlets while using the GUI. The window follows the app theme, shows
  its own notifications, and opens on **Live** once commands have run. Passcodes
  are never shown (a `Read-Host` prompt is used instead), and **Copy as script** / **Save as .ps1**
  turn the session into a runnable script. See
  [PowerShell window](./CompanionApp/Readme.md#powershell-window-examples-and-live-console).
- Added ZIP-based upgrades of DeployR and StifleR Server to the native **Product updates** page.
  Companion scans `%ProgramData%\DeployRCompanion\ProductZips` and copies newer ZIPs from your
  Downloads folder into it. A ZIP that is newer than the installed product and at least as new as
  the online release is offered and installed with the same signature and version checks as an
  online release. See [2Pint Software updates](./CompanionApp/Readme.md#2pint-software-updates).
- Added cleanup of old installers that keeps the two newest versions of each product: a previewed
  **Clean up old installers...** action, plus an automatic cleanup after a fully successful upgrade.
- Fixed a bug sweep across the app: installs are now verified when Windows registers a three-part
  version for a four-part MSI; a request timeout fails only that item instead of cancelling a whole
  scheduled run or screen refresh; a failed download extraction can no longer make cleanup delete a
  good older version; a failed post-upgrade re-check no longer hides the upgrade result; Cancel no
  longer discards a session after the operation finished; copied PowerShell examples escape
  typographic quotes; list rows now read their names (not internal type names) to screen readers;
  and several unguarded version parses, ZIP and temp-folder edge cases were
  hardened.
- Archived the PowerShell/WPF edition in [CompanionApp/Archive/PowerShell-WPF](./CompanionApp/Archive/PowerShell-WPF/README.md).
  It is feature complete; new development goes into the native WinUI app.

## 2026-12-13

- Rebranded the app, source folder, launchers, executable, and GitHub sources as DeployR Companion.
- Added a data migration script that preserves settings, passcodes, profiles, and downloaded content.

## 2026-12-10

- Added custom step definitions and import guidance: [StepDefinitions changelog](./StepDefinitions/CHANGELOG.md).
- Created placeholders for [task sequences](./TaskSequences/CHANGELOG.md),
  [applications](./Applications/CHANGELOG.md), and [scripts](./Scripts/CHANGELOG.md).
