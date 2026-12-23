## Step-definition contribution

If this pull request changes the community catalog, please complete the checklist:

- [ ] I tested this definition with the DeployR version recorded in its contribution metadata.
- [ ] The definition does not contain passwords, tokens, private URLs, or organization-specific identifiers.
- [ ] I have permission to publish every script in this pull request.
- [ ] I reviewed every changed `.ps1` file under `StepDefSources`; no step relies on a content item for its scripts.
- [ ] Any file added to `StepDefRefContent` is a data file I have permission to publish.
- [ ] I ran `Build-StepDefinitionCatalog.ps1 -Mode Generate` and included the generated `StepDefJSONs` and `StepDefinitions.json`.

Automated checks validate catalog structure and references. They do not execute or certify contributed code.
