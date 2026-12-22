# DeployR Step Definitions

See the [step definitions changelog](./CHANGELOG.md) for updates.

This folder contains the community catalog of DeployR custom step definitions.
Every step is self-contained: its scripts are embedded in the step definition, so no
content items are needed to import or run it. Options that take content (for example a
wallpaper or a driver pack) are left empty for you to choose your own content item.

| Path | Purpose |
| --- | --- |
| `StepDefSources/<Name>-<GUID>/` | The source you edit: `StepDefinition.json` plus one `.ps1` file per script. Each hidden Script option names its `.ps1` file. |
| `StepDefJSONs/` | Generated. The importable step definitions, with each script embedded. |
| `DefinitionMetadata/<GUID>.json` | Catalog description, contributor, and the DeployR version the step was tested with. |
| `StepDefinitions.json` | Generated manifest that Companion and the importer read. |
| `StepDefRefContent/CustomStepDefinitionsScripts/` | Retired. The shared scripts content item that earlier step definitions referenced. It stays unchanged so existing task sequences keep working; new imports don't use it. |

Never edit `StepDefJSONs` or `StepDefinitions.json` by hand. Change the source folder,
then regenerate:

```powershell
pwsh -File .github/scripts/Build-StepDefinitionCatalog.ps1 -Mode Generate
```

Companion reads the published `main` branch, so local catalog edits are not visible there
until they are published and the catalog is refreshed. Existing DeployR definitions are not
changed by a catalog refresh; updating them requires an explicit, reviewed import.

## Add or update step definitions

To contribute a definition, follow the [contribution guide](../CONTRIBUTING.md).
Maintainers can convert exported step-definition JSON files directly:

```powershell
pwsh -File .github/scripts/ConvertTo-StepDefinitionSource.ps1 -Path 'C:\Export\*.json' `
    -Contributor 'Jane Doe' -TestedWithDeployR '1.4.2651.3300'
pwsh -File .github/scripts/Build-StepDefinitionCatalog.ps1 -Mode Generate
```

The converter moves each script into a `.ps1` file, removes hidden content options, and
clears the default on visible ones. If a Script option only names a file that came from
a content item, pass `-ScriptSourcePath` with the folder holding those scripts. Existing
source folders for the same GUID are updated in place.

A pull request must include the generated files; checks validate GUIDs, scripts, metadata,
and the manifest without running contributed code.

## Update task sequences after re-importing

DeployR task sequences keep their own copy of each step's script. After you import a newer
version of a catalog step, existing task sequences still run the old script until they are
refreshed. In DeployR Companion, open **Step definitions** and choose
**Refresh task sequences...**. Companion lists every step that would change, backs up each
task sequence before changing it, and only replaces hidden scripts and adds missing defaults;
values you set are kept.

### Retired shared scripts content item

Earlier versions of these steps ran their scripts from one shared content item,
`CustomStepDefinitionsScripts` (`d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab`). It stays in
`StepDefRefContent` and on your server so task sequences that still use the older steps keep
working. New imports don't use it, it isn't listed in the manifest, and the catalog checks
reject any change to it or any new file beside it. After you re-import your steps and refresh
your task sequences, no task sequence needs it and you can delete it from your server.

Each definition's `addedAt` is its first publication time in UTC, not the catalog
export time. Dates for existing definitions were backfilled from the earliest
commit on `main` containing their GUID. After a new definition is published, the
date-maintenance workflow creates a date-only branch. The repository owner reviews
the proposed timestamp in a separate PR before it is added to the catalog.
Renaming or editing a definition does not change its date.

The recommended way to import these steps is to use
`Import-StepDefinitionsFromCompanion.ps1`. The script reads the companion manifest, displays an
Out-GridView selection window, downloads only the selected exports, and imports them.

## Prerequisites

- PowerShell 7 or later on Windows, with `Out-GridView` available
- An elevated PowerShell session
- A local DeployR installation with `DeployRService` available
- The DeployR.Utility module at
  `C:\Program Files\2Pint Software\DeployR\Client\PSModules\DeployR.Utility`
- The DeployR client passcode available in
  `HKLM:\SOFTWARE\2Pint Software\DeployR\GeneralSettings` under `ClientPasscode`,
  or in `D:\DeployRPasscode.txt`
- Internet access to GitHub

## Import the steps

Download [Import-StepDefinitionsFromCompanion.ps1](./Import-StepDefinitionsFromCompanion.ps1),
open PowerShell 7 as Administrator on the DeployR server, and run it from its download folder:

```powershell
.\Import-StepDefinitionsFromCompanion.ps1
```

In the selection window, use Ctrl+click to select multiple step definitions, then select
**OK**. The script downloads and imports the selected definitions.

By default, downloads are retained under `D:\DeployRGitHubImports` in a timestamped run
folder. To use another parent directory, pass `-DownloadPath`:

```powershell
.\Import-StepDefinitionsFromCompanion.ps1 -DownloadPath 'E:\DeployRImports'
```

The script starts `DeployRService` if it is stopped, connects to the local DeployR instance,
and uses `-Force` for step-definition imports. This creates missing
items or updates existing items that have the same IDs.

## Import a single step manually

Download the step-definition JSON from [StepDefJSONs](./StepDefJSONs). It already contains
its scripts, so nothing else is needed. Connect to DeployR in an elevated PowerShell 7
session, then import it. For example, with the file downloaded to `C:\Downloads`:

```powershell
Import-DeployRStepDefinition -SourceFile 'C:\Downloads\Apps - Install WMI Explorer-f773b057-22c4-4a8e-bbcc-a98919189b9e.json' -Force
```

After the import, fill in any content options the step uses (for example an image or a
driver pack) in each task sequence that uses it.
See the [DeployR server PowerShell documentation](https://documentation.2pintsoftware.com/deployr/powershell-modules/scripting-for-deployr-server)
for connecting to DeployR.