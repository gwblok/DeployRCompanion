# Contributing step definitions

Contribute through a fork and pull request. You do not need write access to this repository.
The catalog check reads the submission, validates the manifest and dependencies, and reports
what changed. It never runs contributed scripts or content.

## Export and prepare a contribution

If you have DeployR Companion, you can create the ZIP from **Your DeployR Server →
Custom step definitions**. Check the GitHub catalog, select unpublished steps,
choose **Export for GitHub**, then continue with step 2 below.

1. Fork this repository and clone your fork with its full history. On a DeployR server,
   download and run the
   [`PopulateCustomStepDefs.ps1` exporter](https://github.com/gwblok/2PintLabs/blob/main/DeployR/Companion/PopulateCustomStepDefs.ps1)
   with `-ExportForSharing -DeployRCompanionPath <path-to-your-fork>`. Select the step
   definitions to contribute. The ZIP holds one source folder per step under
   `StepDefinitions/StepDefSources` (its `StepDefinition.json` plus each script as a `.ps1`
   file) and a description record under `StepDefinitions/DefinitionMetadata`. Content items
   are never included: hidden content options are removed and visible ones are left empty
   for users to fill in. The package does not modify your Companion checkout.
2. Extract the package into the root of your fork. Review every file, especially the `.ps1`
   scripts. Remove organization-specific settings and any credentials,
   tokens, private URLs, or other information you do not have permission to publish.
   Every script a step runs must be in its source folder; a step cannot rely on scripts
   delivered by a content item. If a step needs sample data files (for example an image),
   see [Sample branding content item](StepDefinitions/README.md#sample-branding-content-item).
3. Generate the catalog from the repository root:

   ```powershell
   pwsh -File .github/scripts/Build-StepDefinitionCatalog.ps1 -Mode Generate
   ```

4. Commit the new or updated files under `StepDefinitions` (`StepDefSources`,
   `DefinitionMetadata`, and the generated `StepDefJSONs` and `StepDefinitions.json`), and
   open a pull request against `main`.

## Validation and review

The required catalog workflow checks definition GUIDs, source folders, that every hidden
Script option names a `.ps1` file in its folder, that a Content option default only points
at a content item hosted in `StepDefRefContent`, that those content items hold only data
files and are used by at least one step,
descriptions, generated manifest consistency, symbolic links, and size limits (5 MiB per
file, 100 MiB total). It uses the validator from the trusted base branch, so a pull request
cannot loosen its own checks, and it does not execute contributed scripts. The one exception
is a pull request that changes `.github/scripts/Build-StepDefinitionCatalog.ps1` itself: it is
validated with its updated copy so new catalog rules can be checked before they merge. The
check then shows a warning and the PR summary says so; review the validator changes
before approving. The PR summary lists catalog changes and potentially
executable files.

Automated validation cannot establish that a script is safe, correct, or licensed for
redistribution. A reviewer must read every changed `.ps1` file and confirm the
contribution checklist before approving and merging.

New definitions are imported while their `addedAt` date is pending. After publication,
the date-maintenance workflow creates a review branch with the first commit time for each
new GUID. The repository owner opens the linked date-only pull request; the same catalog
check verifies the date against main's history. Re-exports and edits must not reset an
existing publication date. Run the workflow manually to recover undated entries if needed.

## Repository owner setup

In repository **Settings → Rules → Rulesets** (or branch protection for `main`):

- Require pull requests and at least one approval.
- Require approval from Code Owners.
- Require the **Validate step-definition catalog / validate** check.
- Dismiss stale approvals when new commits are pushed.
- Do not allow the date-maintenance workflow to bypass review or push directly to `main`.
- Keep Actions approval required for first-time contributors.

The repository owner should also review changes to `.github/`, `CODEOWNERS`, and the
catalog validator. Passing checks establish structural consistency, not code safety.
