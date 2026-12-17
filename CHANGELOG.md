# DeployR Companion Changelog

Brief project updates; each category's changelog has more detail.

## 2026-12-16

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
  typographic quotes; and several unguarded version parses, ZIP and temp-folder edge cases were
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
