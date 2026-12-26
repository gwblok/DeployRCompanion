using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private sealed record HelpSection(string Key, string Title, string Text, string? LinkText = null, string? LinkUrl = null,
        string? AdditionalLinkText = null, string? AdditionalLinkUrl = null);

    private static readonly HelpSection[] HelpSections =
    [
        new("home", "Home",
            "Review the selected server, connection, available product updates, and recent automation. Use the quick actions to open a page. Remote product checks are not supported; connect locally for product maintenance."),
        new("steps", "Step definitions",
            "Search the community catalog, select definitions, and review their details. Connect to DeployR before importing. Review conflicts and dependencies before confirming; importing can change the connected server.",
            "Official guide: creating a step definition", "https://documentation.2pintsoftware.com/deployr/customization/creating-a-step-definition"),
        new("step-builder", "Step builder",
            "Create a custom step definition without leaving Companion. Describe the step, add the options shown in the task sequence editor, and choose Generate script. The script starts with a generated block that reads each option into $options; Companion updates only that block when you change the options, so keep your own code outside it.\n\nSave files writes StepDefinition.json, the .ps1 script, and an importable file to the StepBuilder folder of SourceRepo, or to ProgramData. Save and import also checks the script's syntax without running it, then asks before creating or updating the step on the connected server. Importing the same step again replaces it.",
            "Official guide: creating a step definition", "https://documentation.2pintsoftware.com/deployr/customization/creating-a-step-definition"),
        new("applications", "Applications - Custom",
            "Expand a card to select architecture, language, and item or version tags. Refresh to compare versions, then review one or more applications before uploading. Uploads use the connected DeployR API and remain In Development until activated. By default version 1 is overwritten; choose a new version to retain it.",
            "Official guide: applications", "https://documentation.2pintsoftware.com/deployr/content-management/applications"),
        new("winget", "Applications - WinGet",
            "Search the community WinGet source, select a package and architecture, and download it for review. Check the installer, command, publisher, and target server before publishing. The manifest hash checks the download against the manifest; it does not establish publisher trust. WinGet, Microsoft.WinGet.Client, and powershell-yaml must already be installed."),
        new("office", "Applications - Office",
            "Build an offline Office application for the connected DeployR server. Configure the products, architecture, channel, languages, and exclusions, or import an Office configuration XML. Imported XML takes precedence; review it for sensitive settings. Use Refresh status to compare the uploaded and online builds. A failed check does not mean Office is current.\n\nReview before publishing. By default version 1 is overwritten; choose a new version to retain it. Same or older builds are skipped, and uploaded versions remain In Development until activated. Downloads can be several gigabytes. The authenticated DeployR API is used for local and remote servers; Dashboard credentials are not required.",
            "Microsoft Office Customization Tool", "https://config.office.com/deploymentsettings"),
        new("office-profiles", "Office configurations: Default and variants",
            "Default is your primary Office configuration. Variants 1-3 are separate, independently saved configurations for different deployments, such as a different language or product selection. They create separate content items, not versions of the same item.\n\nEach variant has a name suffix. Give variants distinct suffixes; changing a suffix targets a different item and does not rename an existing item. Selections, tags, and upload choices are saved per profile on this computer.",
            "Official guide: applications", "https://documentation.2pintsoftware.com/deployr/content-management/applications"),
        new("tasks", "Task sequences",
            "This Companion page is planned and currently has no actions. Use DeployR to create and manage task sequences.",
            "Official guide: creating a task sequence", "https://documentation.2pintsoftware.com/deployr/task-sequences/creating-a-task-sequence"),
        new("driver-packs", "WinPE driver packs",
            "Connect to the intended server, select HP, Dell, Panasonic, or Lenovo, and download and prepare the current x64 WinPE package. Preparation does not change server content. Review the source and prepared files before publishing.",
            "Official guide: generating Windows PE boot images", "https://documentation.2pintsoftware.com/deployr/deployment-methods/generate-windows-pe-boot-images"),
        new("winpe-publish", "Publishing WinPE drivers",
            "Publishing creates or updates an Active driver-pack content version. If an item exists, choose append or overwrite during review. Overwriting can affect existing references. Publishing drivers does not rebuild or change boot images; review and regenerate the intended boot image separately.",
            "Official guide: generating Windows PE boot images", "https://documentation.2pintsoftware.com/deployr/deployment-methods/generate-windows-pe-boot-images"),
        new("stifler-application", "StifleR application",
            "On the selected local DeployR server, review client versions, supply client settings, and prepare the client package. Choose the content name, version handling, and status before reviewing and publishing. Preparation does not install the client or change DeployR content. Remote publishing is not supported on this page.",
            "Official guide: StifleR Client installation", "https://documentation.2pintsoftware.com/stifler/setup/installation/stifler-client-installation"),
        new("stifler-settings", "StifleR client settings",
            "Load an exported .2psImport or JSON file, or paste its JSON. It must contain a nonempty SettingsOptions object with text values. Save config stores a separate copy for the current DeployR server; later edits are not saved until you select Save config again. The prepared client package uses the current editor contents. Companion does not change the StifleR server settings.",
            "Official guide: StifleR application content", "https://documentation.2pintsoftware.com/deployr/monitoring-and-reporting/monitoring-task-sequences-in-the-dashboard#application-content-item"),
        new("server-steps", "Your custom step definitions",
            "Connect to DeployR to search and inspect custom step definitions on the selected server. Refresh reloads the server inventory.",
            "Official guide: step definitions", "https://documentation.2pintsoftware.com/deployr/reference/step-definitions"),
        new("server-content", "Content items",
            "Connect to browse content, select an item, and expand its versions for details. Review the confirmation before activating a version or deleting an item. These actions change the connected server.\n\nFind unused content is read-only. It looks for each content-item ID in every task sequence, step definition, boot image, and content item, including inactive versions. Not used means no reference was found. Check first means DeployR can still choose the item by tag, or by manufacturer and model for driver packs. IDs supplied from outside the server or stored inside content files cannot be found, so review an item before deleting it.",
            "Official guide: creating a content item", "https://documentation.2pintsoftware.com/deployr/content-management/creating-a-content-item"),
        new("server-boot", "x64 boot images",
            "Connect to inspect boot images and their content references. Select a referenced item to open its content details. Regeneration is a separate, confirmed operation on the selected server.\n\nOn the DeployR server itself, Edit Bootstrap.json changes the settings added to every boot image. The editor lists the variables from the DeployR documentation and accepts your own. Companion backs up the previous file, then offers to regenerate the boot images. Do not store passwords in this file: boot images can be downloaded without signing in.",
            "Official guide: generating Windows PE boot images", "https://documentation.2pintsoftware.com/deployr/deployment-methods/generate-windows-pe-boot-images"),
        new("server-edit", "Bulk edit content",
            "Load content metadata from the connected server. Select item tags or version rows, choose a status or tag operation, and review the exact targets before confirming. No files are uploaded. Changes are not transactional; review the reported results if a write fails.",
            "Official guide: content item metadata", "https://documentation.2pintsoftware.com/deployr/automation-and-powershell/scripting-for-deployr-server/content-items-metadata"),
        new("bulk-selection", "Selecting items and versions",
            "Item tags and version rows are separate selections. Expand a content item to select individual versions, or select all its versions without selecting item tags. Status changes apply only to selected versions; tag changes apply to selected rows. Changing the search or refreshing clears the selection.",
            "Official guide: content item metadata", "https://documentation.2pintsoftware.com/deployr/automation-and-powershell/scripting-for-deployr-server/content-items-metadata"),
        new("scheduled", "Scheduled Tasks",
            "Create application update tasks on the selected local DeployR server. New tasks are created disabled; verify SYSTEM access before enabling them. Tasks run as Local SYSTEM when Companion is closed. Review the version handling, status, schedule, and run history; verification does not test upload write permission."),
        new("scripts", "Scripts",
            "This Companion page is planned and does not fetch or import scripts yet. Browse the project's Scripts folder from the page.",
            "Official guide: DeployR scripting", "https://documentation.2pintsoftware.com/deployr/automation-and-powershell/scripting"),
        new("full-backup", "Server backup",
            "Run locally and connect to the selected DeployR server. The database and registry backup is generally sufficient before installing updates; include the content folder for broader recovery. Optionally include StifleR and iPXE. DeployRService and, if selected, StifleR Server stop during their backups and are restarted afterwards. Registry exports may contain secrets. Protect backups, copy them off-server and test a restore."),
        new("transfer", "Server transfer",
            "Choose a source and a different destination, connect to both, select items, and review dependencies and conflicts before importing. Alternatively export to a local folder. Transfers require suitable permissions and local staging space; completed changes are not rolled back if a later operation fails."),
        new("troubleshooting-prerequisites", "Troubleshooting - Prerequisites",
            "Run Companion as administrator directly on the selected DeployR server. Checks services, installed runtimes and tools, 2Pint product releases, endpoints, Windows Firewall, and StifleR integration. The StifleR Client should not be installed on this server. If the HTTPS StifleR API asks for credentials, select Sign in to test API on its result. Credentials are used only for that read-only test. Export full report runs the automatic checks and saves one text file.",
            "Official guide: DeployR logs", "https://documentation.2pintsoftware.com/deployr/monitoring-and-reporting/log-files-and-custom-logging"),
        new("troubleshooting-databases", "Troubleshooting - Databases & certificates",
            "Run Companion as administrator directly on the selected DeployR server. Opens the configured DeployR and iPXE Web Service databases as the current Windows user. A database name that is missing from the registry means the product default. Also checks certificate validity and the live TLS bindings. Checks are read-only.",
            "Official guide: DeployR logs", "https://documentation.2pintsoftware.com/deployr/monitoring-and-reporting/log-files-and-custom-logging"),
        new("troubleshooting-boot", "Troubleshooting - Boot images & content",
            "Run Companion as administrator directly on the selected DeployR server. Checks content volume space, downloaded runtimes, content sync, and ADK tools. Connect to the local server to include x64 boot images and their assigned content. Checks are read-only and do not regenerate images.",
            "Official guide: generating Windows PE boot images", "https://documentation.2pintsoftware.com/deployr/deployment-methods/generate-windows-pe-boot-images"),
        new("troubleshooting-platformr", "Troubleshooting - PlatformR Status",
            "Run Companion as administrator directly on the selected DeployR server. Reads the StifleR/PlatformR API as the current Windows user. Warns when a license or service certificate expires within 30 days, when node usage reaches 90% of the license, or when the online services heartbeat is older than 24 hours. Checks every infrastructure service for approval, online state, and a heartbeat within 15 minutes, and confirms that local DeployR, iPXE Anywhere, and 2PXE services are registered. PlatformR is the upcoming name for the StifleR core services. Checks are read-only.",
            "Official guide: DeployR logs", "https://documentation.2pintsoftware.com/deployr/monitoring-and-reporting/log-files-and-custom-logging"),
        new("troubleshooting-events", "Troubleshooting - Event logs",
            "Run Companion as administrator directly on the selected DeployR server. Reads warnings and errors from the DeployR, iPXE Web Service, 2PXE, and StifleR event logs for the selected window (3 days by default), plus .NET Runtime errors, application crashes and hangs, and 2Pint service failures from the Windows Application and System logs. Repeated events are grouped by event ID with a count, first and last time, likely cause, and the latest message. Events within 2 minutes of a service stop, start, or Windows restart, and known shutdown noise, are marked Info. Reading event logs does not change them.",
            "Official guide: DeployR logs", "https://documentation.2pintsoftware.com/deployr/monitoring-and-reporting/log-files-and-custom-logging"),
        new("deployment-logs", "Deployment analysis",
            "Run Companion on the DeployR server to list the computer log ZIPs that clients uploaded to the content library's Logs folder (named yyyyMMdd_HHmmss_COMPUTERNAME.zip), newest first. Select one to open it as its own page under Deployment analysis; the most recent 8 opened logs stay in the menu. Use Open another file for a copied ZIP, DeployR.log, DeployR-StepResults.json, or DeployR-DownloadStats.json; a single file is read together with the others if they are in the same folder. Each page has four sections. Overview shows total time, restarts (including ones DeployR did not request), a time breakdown, device, network, deployment, and version details from documented task sequence variables, logged warnings and errors, and findings such as a boot media version mismatch. Task sequence steps lists every step in run order with its duration and result; expand a step for its details and its own log lines, with download progress collapsed. Download info shows sources, speeds, and retries. Log files lists the files in the ZIP and opens them. DeployR.log is the main source; without it, the step results JSON is used. Times are shown in the device's time zone when the log records it. Timing and potential savings are estimates. Companion reads the files locally; no server connection is needed.",
            "Official guide: DeployR logs", "https://documentation.2pintsoftware.com/deployr/monitoring-and-reporting/log-files-and-custom-logging"),
        new("osd-history", "OSD history",
            "Run Companion on the DeployR server and select Collect now to copy each computer's deployment log and save a summary of it. The report shows how many deployments succeeded or failed in the chosen period, with the computer, date, task sequence, run time, downloads from peers and from the server, and who started it when the log records a signed-in user. Use Columns to choose what is listed, and select a deployment to open its analysis. In Settings, choose whether to collect when Companion starts, and limit the history by months or by size in MB. The limit removes only Companion's copies.",
            "Official guide: DeployR logs", "https://documentation.2pintsoftware.com/deployr/monitoring-and-reporting/log-files-and-custom-logging"),
        new("product-updates", "Product updates",
            "Product updates operate on the selected local server. Check installed and available versions, review the update and any service interruption, then confirm. A version check is not an installation. Read errors and the activity log if a check or upgrade fails.",
            "Official guide: updating DeployR Community", "https://documentation.2pintsoftware.com/deployr/whats-new-and-upgrades/updating-deployr-community",
            "Official guide: updating DeployR Enterprise", "https://documentation.2pintsoftware.com/deployr/whats-new-and-upgrades/updating-deployr-enterprise"),
        new("support", "Support",
            "Use the project links for community support and issues. The page also lists external hosts used by Companion; your DeployR and StifleR server addresses depend on your environment."),
        new("settings", "Settings",
            "Manage server profiles, connection details, local storage, appearance, and passcode preferences. Select Save settings to persist changes. Saved passcodes are encrypted for this Windows user and computer. Office profiles save separately.",
            "Official guide: DeployR passcode authentication", "https://documentation.2pintsoftware.com/deployr/deployr-enterprise/securing/passcode-authentication"),
        new("settings-passcode", "DeployR passcode",
            "Enter a passcode when required by the selected DeployR server, or leave it blank for normal DeployR sign-in. Saving a passcode is optional and encrypts it for this Windows user and computer. Select Save settings to keep profile changes. A detected local server uses its registry passcode without saving it.",
            "Official guide: DeployR passcode authentication", "https://documentation.2pintsoftware.com/deployr/deployr-enterprise/securing/passcode-authentication"),
        new("unavailable", "Help for this page",
            "A specific help section is not available for this page yet. Scroll through the guide or use Support for more information.")
    ];

    private readonly Dictionary<string, TextBlock> helpHeadings = new(StringComparer.Ordinal);
    private string currentHelpPage = "home";
    private string helpTarget = "home";
    private bool helpOpen;

    private void InitializeHelp()
    {
        foreach (var section in HelpSections)
        {
            var heading = new TextBlock { Text = section.Title, FontSize = 17, FontWeight = FontWeights.SemiBold,
                TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 12, 0, 0) };
            AutomationProperties.SetAutomationId(heading, $"HelpSection_{section.Key}");
            helpHeadings.Add(section.Key, heading);
            HelpContent.Children.Add(heading);
            var text = new TextBlock { Text = section.Text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
            AutomationProperties.SetAutomationId(text, $"HelpText_{section.Key}");
            HelpContent.Children.Add(text);
            if (section.LinkUrl is not null)
                HelpContent.Children.Add(CreateHelpLink(section.LinkText, section.LinkUrl));
            if (section.AdditionalLinkUrl is not null)
                HelpContent.Children.Add(CreateHelpLink(section.AdditionalLinkText, section.AdditionalLinkUrl));
        }
    }

    private void SelectHelpPage(string? tag)
    {
        currentHelpPage = tag is not null && helpHeadings.ContainsKey(tag) ? tag : "unavailable";
        helpTarget = currentHelpPage;
        if (helpOpen) QueueHelpScroll();
    }

    private void HelpToggle_Click(object sender, RoutedEventArgs args)
    {
        if (helpOpen)
        {
            helpOpen = false;
            HelpPane.Visibility = Visibility.Collapsed;
            UpdateHelpLayout();
        }
        else
        {
            OpenHelp(currentHelpPage);
        }
    }

    private void HelpLayout_SizeChanged(object sender, SizeChangedEventArgs args) => UpdateHelpLayout();

    private void UpdateHelpLayout()
    {
        var overlay = HelpLayout.ActualWidth < 760;
        HelpPaneColumn.Width = new GridLength(helpOpen && !overlay ? 360 : 0);
        Grid.SetColumn(HelpPane, overlay ? 0 : 1);
        Grid.SetColumnSpan(HelpPane, overlay ? 2 : 1);
    }

    private void OpenHelp(string key)
    {
        helpTarget = key;
        helpOpen = true;
        HelpPane.Visibility = Visibility.Visible;
        UpdateHelpLayout();
        HelpLayout.UpdateLayout();
        QueueHelpScroll();
    }

    private void PageHeader_SizeChanged(object sender, SizeChangedEventArgs args)
    {
        var compact = args.NewSize.Width < 950;
        Grid.SetColumnSpan(PageHeading, compact ? 2 : 1);
        Grid.SetRow(PageHeaderActions, compact ? 1 : 0);
        Grid.SetColumn(PageHeaderActions, compact ? 0 : 1);
        Grid.SetColumnSpan(PageHeaderActions, compact ? 2 : 1);
    }

    private void QueueHelpScroll() => DispatcherQueue.TryEnqueue(() =>
    {
        if (!helpOpen) return;
        HelpContent.UpdateLayout();
        var target = helpHeadings[helpTarget];
        var position = target.TransformToVisual(HelpContent).TransformPoint(new Point(0, 0));
        HelpScroll.ChangeView(null, Math.Max(0, position.Y), null, true);
    });

    private static HyperlinkButton CreateHelpLink(string? linkText, string? linkUrl)
    {
        var title = linkText ?? throw new InvalidOperationException("The help link has no title.");
        var url = linkUrl ?? throw new InvalidOperationException("The help link has no URL.");
        var link = new HyperlinkButton
        {
            Content = new TextBlock { Text = title, TextWrapping = TextWrapping.Wrap },
            NavigateUri = new Uri(url),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
            Padding = new Thickness(0)
        };
        AutomationProperties.SetName(link, title);
        return link;
    }

    private void ContextHelp_Click(object sender, RoutedEventArgs args)
    {
        var button = (Button)sender;
        var key = (string)button.Tag;
        var section = HelpSections.Single(item => item.Key == key);
        var content = new StackPanel { Spacing = 10, MaxWidth = 340 };
        content.Children.Add(new TextBlock { Text = section.Title, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
        var summary = key switch
        {
            "office-profiles" => "Default and variants are separately saved configurations that create separate content items, not versions.",
            "stifler-settings" => "Load or paste exported client settings. Save config stores a separate copy for this server.",
            "winpe-publish" => "Publishing updates driver content; it does not rebuild boot images.",
            "bulk-selection" => "Select item tags separately from individual versions, or select all versions of an item.",
            "steps" => "Step definitions provide reusable deployment steps. Review selections and conflicts before importing them.",
            "server-boot" => "Regeneration queues a full rebuild on the selected server after you review the boot image and its assigned content.",
            "settings-passcode" => "Supply a passcode if your server requires one. Saving it is optional and encrypts it for this Windows user.",
            "product-updates" => "Review versions, prerequisites, and potential service interruption before confirming an upgrade.",
            _ => throw new InvalidOperationException($"No contextual help summary exists for '{key}'.")
        };
        content.Children.Add(new TextBlock { Text = summary, TextWrapping = TextWrapping.Wrap });
        var open = new Button { Content = "Read in Help" };
        AutomationProperties.SetAutomationId(open, "ContextHelpOpen");
        var flyout = new Flyout { Content = content };
        open.Click += (_, _) =>
        {
            flyout.Hide();
            OpenHelp(key);
        };
        content.Children.Add(open);
        if (section.LinkUrl is not null)
        {
            var link = CreateHelpLink(section.LinkText, section.LinkUrl);
            AutomationProperties.SetAutomationId(link, "ContextHelpDocs");
            content.Children.Add(link);
        }
        if (section.AdditionalLinkUrl is not null)
        {
            var link = CreateHelpLink(section.AdditionalLinkText, section.AdditionalLinkUrl);
            AutomationProperties.SetAutomationId(link, "ContextHelpDocsAdditional");
            content.Children.Add(link);
        }
        flyout.ShowAt(button);
    }
}
