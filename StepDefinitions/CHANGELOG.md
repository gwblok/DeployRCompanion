# Step Definitions Changelog

Changes to the companion's custom DeployR step definitions and their import tools.

## 2026-12-23

- Added the **BRANDING - Companion Samples** content item under `StepDefRefContent/Branding`,
  with the Start Menu Layout files (`Start2.bin`, `settings.dat`) and sample lock screen,
  wallpaper, and user account images. The Start Menu Layout, Lockscreen Image from Content
  Item, Theme Settings, and User Account Image from Content Item steps default to it, and
  Companion imports it with them. Select your own content item to use your own branding.
- The Start Menu Layout step reads its files only from its layout content option; the
  fallback to the retired shared content item is gone.
- Removed the retired `CustomStepDefinitionsScripts` content item from the catalog. Copies
  already on DeployR servers are not changed.
- Catalog checks now accept a Content option default only when it points at a content item
  in `StepDefRefContent`, and accept only data files in those content items.
- A pull request that changes the catalog validator is now checked with its updated copy, and
  the check shows a warning so the validator change gets reviewed. Other pull requests still use
  the validator from `main`.

## 2026-12-22

- Every catalog step now carries its scripts inside the step definition, so no content items
  are needed to import a step. The shared `CustomStepDefinitionsScripts` content item is
  retired: it stays unchanged in `StepDefRefContent` so existing task sequences keep working,
  but it is no longer in the manifest and new imports don't use it.
- Steps are now edited as source folders under `StepDefSources` (one `StepDefinition.json`
  plus one `.ps1` file per script). `Build-StepDefinitionCatalog.ps1 -Mode Generate` builds
  `StepDefJSONs` and `StepDefinitions.json` from them.
- Content options are left empty so you choose your own content. The Start Menu Layout
  step's layout content option is now required.
- Added 14 steps contributed by Dr Alphaeus, tested with DeployR 1.4.2651.3300: Configure
  autologon (Sysinternals), Configure power plan, Copy files (Robocopy), Import registry files,
  Install DesktopInfo, Install PowerShell Modules, Partition secondary disks, Pause Windows
  Update, Remove apps, Remove Shortcuts, Remove Startup Entries, Set browser home page and
  first run, Set file association, and Set OEM information.
- Re-import the steps you use, then use **Refresh task sequences** in DeployR Companion so
  existing task sequences run the new scripts.

## 2026-12-10

- Added custom step-definition exports, referenced content, and a manifest linking them.
- Added an importer that downloads selected definitions and their referenced content, then
  imports the content before the definitions.
- Grouped referenced content metadata and files in friendly-name folders; the importer
  also supports the previous layout.
- Documented prerequisites and automated and manual import procedures.
