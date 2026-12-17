# DeployR Companion PowerShell/WPF edition (archived)

This folder holds the original PowerShell/WPF edition of DeployR Companion. It is
feature complete and archived: no further development is planned, and all new work
goes into the native WinUI app described in the [Companion app README](../../Readme.md).
It stays runnable for anyone who still prefers it.

## What it does

- Connects to a local or remote DeployR server.
- Browses the community step-definition catalog and imports selected items with
  their referenced content, after reviewing conflicts.
- Downloads and extracts the DeployR client when its PowerShell module is not installed.

The Applications, Scripts, and Task Sequences tabs are "Coming soon" placeholders.
Everything else in Companion, including application downloads, Office profiles,
content tools, backups, server transfers, WinPE driver packs, scheduled tasks, and
2Pint Software product updates (including upgrades from ZIP files), exists only in the
WinUI app.

## Contents

| File | Purpose |
| --- | --- |
| `CompanionApp.ps1` | The WPF window. |
| `Start-CompanionApp.cmd` | Launcher that checks for PowerShell 7 and starts the window. |
| `Tests\Settings.Tests.ps1` | UI Automation test for settings, connection, and import behavior. |

## Prerequisites

- Windows and PowerShell 7 (`pwsh.exe`).
- The rest of the `CompanionApp` folder. This edition loads `CompanionClient.ps1` and
  `CompanionWorker.ps1` from two levels above this folder, so do not copy or move it
  on its own. If they are missing, the app stops with a message naming the missing script.
- Administrator rights only when you use **Download client**.

## Run it

1. Double-click `Start-CompanionApp.cmd` in this folder, or run this from the
   `CompanionApp` folder:

   ```powershell
   pwsh -NoProfile -STA -File .\Archive\PowerShell-WPF\CompanionApp.ps1
   ```

2. Follow
   [Get started with the archived PowerShell/WPF edition](../../Readme.md#get-started-with-the-archived-powershellwpf-edition)
   to connect and import.

## Validate it

From the `CompanionApp` folder, on an interactive Windows desktop:

```powershell
pwsh -NoProfile -File .\Archive\PowerShell-WPF\Tests\Settings.Tests.ps1
```

The test launches the app with an isolated ProgramData folder, so it does not touch
your real settings. A passing run prints seven `PASS:` lines and exits with code 0.

## Limitations

- **Separate settings.** This edition uses `%ProgramData%\DeployRCompanion\settings.json`.
  Since 2026-12-17 the WinUI app keeps its settings in
  `HKLM\SOFTWARE\2Pint Community\DeployRCompanion` and imports `settings.json` only once,
  so changes in one edition are not seen by the other. This edition saves when its window
  closes and writes back only the settings it knows about. After the WinUI app has locked
  `%ProgramData%\DeployRCompanion` to administrators, run this edition as administrator so
  it can save its settings.
- **No new features.** Changes to the shared worker scripts are made for the WinUI
  app. This edition's window does not expose them.
- **Windows only.** WPF requires Windows.

## Troubleshooting

| Symptom | What to do |
| --- | --- |
| `PowerShell 7 is required` | Install PowerShell 7 and make sure `pwsh.exe` is on PATH. |
| `The shared script '...' was not found` | Restore this folder to `CompanionApp\Archive\PowerShell-WPF` inside a complete copy of `CompanionApp`. |
| The test reports `Dark theme option was not found.` | Run it again. The test waits a fixed 500 ms for the theme list to open, so a busy machine can cause a one-off failure. One early run failed this way and later runs passed; the cause was not confirmed. |
