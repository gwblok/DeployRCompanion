# DeployR Step Definitions

See the [step definitions changelog](./CHANGELOG.md) for updates.

This folder contains the community catalog of DeployR custom step definitions.
Every step is self-contained: its scripts are embedded in the step definition, so no
content items are needed for its scripts. Options that take content (for example a driver
pack) are usually left empty for you to choose your own content item. The branding steps
default to a sample content item hosted in this catalog, which is imported with them (see
[Sample branding content item](#sample-branding-content-item)).

| Path | Purpose |
| --- | --- |
| `StepDefSources/<Name>-<GUID>/` | The source you edit: `StepDefinition.json` plus one `.ps1` file per script. Each hidden Script option names its `.ps1` file. |
| `StepDefJSONs/` | Generated. The importable step definitions, with each script embedded. |
| `DefinitionMetadata/<GUID>.json` | Catalog description, contributor, and the DeployR version the step was tested with. |
| `StepDefinitions.json` | Generated manifest that Companion and the importer read. |
| `StepDefRefContent/<Group>/` | Content items that steps use as Content option defaults: `<Name>-<GUID>.json` metadata plus the files in `<GUID>/<versionNo>/`. Data files only (images, `.bin`, `.dat`, `.xml`, `.json`, `.txt`). |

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
source folders for the same GUID are updated in place, so restore any Content default that
points at a catalog content item (for example `553796b6-d721-4c6f-b96b-abd3dd55e576:1`)
before you regenerate.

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
`CustomStepDefinitionsScripts` (`d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab`). It has been removed
from the catalog, and new imports don't use it. A copy already on your server is not
changed. Keep it until you have re-imported your steps and refreshed your task sequences;
after that, no task sequence needs it and you can delete it from your server.

## Sample branding content item

`StepDefRefContent/Branding` hosts one content item, **BRANDING - Companion Samples**
(`553796b6-d721-4c6f-b96b-abd3dd55e576`). These steps use it as their content default, and
Companion imports it before them:

| Step | File used |
| --- | --- |
| Customize - Configure Default Start Menu Layout | `Start2.bin` and `settings.dat` |
| Customize - Configure Lockscreen Image from Content Item | `lockscreen.png` |
| Customize - Configure Theme Settings | `Background.png` |
| Customize - Configure User Account Image from Content Item | `DefaultUserImage.png` |

To use your own branding, create your own content item with files of the same names (or
change each step's file-name option) and select it in the step. Don't edit the sample item
on your server: importing any of these steps again overwrites it.

To add files for another step, put them in this item's `1` folder and set that step's
Content option default to `553796b6-d721-4c6f-b96b-abd3dd55e576:1`. The catalog checks reject
a Content default that doesn't point at an item in `StepDefRefContent`, scripts or other
non-data files in a content item, and content items that no step uses.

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
its scripts. For the branding steps, also import the
[sample branding content item](#sample-branding-content-item) first, or select your own
content item after the import. Connect to DeployR in an elevated PowerShell 7
session, then import it. For example, with the file downloaded to `C:\Downloads`:

```powershell
Import-DeployRStepDefinition -SourceFile 'C:\Downloads\Apps - Install WMI Explorer-f773b057-22c4-4a8e-bbcc-a98919189b9e.json' -Force
```

After the import, fill in any content options the step uses (for example an image or a
driver pack) in each task sequence that uses it.
See the [DeployR server PowerShell documentation](https://documentation.2pintsoftware.com/deployr/powershell-modules/scripting-for-deployr-server)
for connecting to DeployR.