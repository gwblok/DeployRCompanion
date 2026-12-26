using System.Diagnostics;
using System.IO.Compression;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text.Json;
using Microsoft.Win32;
using DeployRCompanion;

if (args.Contains("--check-app-releases"))
{
    foreach (var app in ApplicationPackage.Catalog)
    {
        var release = await ApplicationPackage.GetReleaseAsync(app, new ApplicationSettings(), CancellationToken.None);
        Console.WriteLine($"{app.Name}: {release.Version} | {release.Url}");
    }
    return;
}
if (args.Contains("--check-app-download"))
{
    var downloadRoot = Path.Combine(Path.GetTempPath(), $"DeployRCompanionDownloadTest-{Guid.NewGuid():N}");
    try
    {
        var app = ApplicationPackage.Catalog.Single(app => app.Id == "jiffshot");
        var release = await ApplicationPackage.GetReleaseAsync(app, new ApplicationSettings(), CancellationToken.None);
        var prepared = await ApplicationPackage.PrepareAsync(app, release, downloadRoot,
            new Progress<string>(Console.WriteLine), CancellationToken.None);
        if (!File.Exists(Path.Combine(prepared.Folder, prepared.InstallerFile)) ||
            !prepared.InstallerFile.StartsWith("Devolutions.Jiffshot-", StringComparison.OrdinalIgnoreCase) ||
            prepared.InstallationCommand != $"msiexec.exe /i \"{prepared.InstallerFile}\" /qn /norestart")
            throw new InvalidDataException("Downloaded installer was not prepared for silent MSI installation.");
        Console.WriteLine($"PASS: official Jiffshot {release.Version} installer downloaded and validated without running it");
    }
    finally { if (Directory.Exists(downloadRoot)) Directory.Delete(downloadRoot, true); }
    return;
}

DeploymentLogTests.Run();
if (args.Contains("--deployment-logs")) return;
BootstrapAndStepTests.Run();
ContentUsageTests.Run();
OsdHistoryTests.Run(DeploymentLogTests.Steps, DeploymentLogTests.Downloads);
if (args.Contains("--bootstrap-and-steps")) return;

var root = Path.Combine(Path.GetTempPath(), $"DeployRCompanionNativeTests-{Guid.NewGuid():N}");
Directory.CreateDirectory(root);
var settingsKeyRoot = $"{SettingsStore.TestKeyPrefix}{Guid.NewGuid():N}";
var oldLog = Environment.GetEnvironmentVariable("COMPANION_NATIVE_TEST_LOG");
var log = Path.Combine(root, "connect.log");
Environment.SetEnvironmentVariable("COMPANION_NATIVE_TEST_LOG", log);
try
{
    var catalogNow = new DateTimeOffset(2026, 12, 20, 6, 0, 0, TimeSpan.Zero);
    var catalog = JsonSerializer.Deserialize<CompanionCatalog>("""
        {"stepDefinitions":[{"name":"A undated"},{"name":"Zulu","addedAt":"2026-12-20T05:00:00Z"},
        {"name":"Bravo","addedAt":"2026-12-19T23:00:00-06:00"},{"name":"Old","addedAt":"2026-12-06T06:00:00Z"}]}
        """, CompanionJson.Options)!;
    Check(CompanionCatalog.Sort(catalog.StepDefinitions, byName: false).Select(item => item.Name)
        .SequenceEqual(["Bravo", "Zulu", "Old", "A undated"]), "Newest catalog sort lost timestamp ties or undated entries.");
    Check(CompanionCatalog.Sort(catalog.StepDefinitions, byName: true).Select(item => item.Name)
        .SequenceEqual(["A undated", "Bravo", "Old", "Zulu"]), "Alphabetical catalog sort still used date order.");
    Check(CompanionCatalog.LatestAddition(catalog.StepDefinitions, catalogNow) == catalogNow.AddHours(-1),
        "The badge did not use the latest eligible addition.");
    Check(CompanionCatalog.LatestAddition(catalog.StepDefinitions.Where(item => item.Name is "A undated" or "Old")
            .Append(new CompanionDefinition { AddedAt = catalogNow.AddTicks(1) }), catalogNow) is null,
        "The badge accepted an undated, expired, or future entry.");
    var oldest = catalog.StepDefinitions.Single(item => item.Name == "Old");
    Check(CompanionCatalog.LatestAddition([oldest], catalogNow.AddTicks(-1)) == oldest.AddedAt,
        "The badge excluded an entry still inside its 14-day window.");

    using (var metadataJson = JsonDocument.Parse("""
        {"createdDate":1720555744,"contentSize":23639665,"flags":0,"tags":["Windows","x64"],
         "installationCommandLine":"install /quiet","futureField":{"inner":[1,2]},"missing":null}
        """))
    {
        var metadata = metadataJson.RootElement.EnumerateObject().ToDictionary(property => property.Name, property => property.Value);
        var details = ContentMetadataFormatter.Format(metadata, true);
        Check(details.Contains("1720555744") && details.Contains("23639665 B") && !details.Contains("Flags:") &&
            details.Contains("Windows, x64") && details.Contains("install /quiet") &&
            details.Contains("\"inner\"") && details.Contains("Missing: N/A"),
            "Content details lost a date, size, tags, command, unknown nested field, or null.");
        using var compactJson = JsonDocument.Parse("""
            {"id":"item-id","name":"Item name","readOnly":false,"flags":1,"description":"Item description"}
            """);
        var compactDetails = ContentMetadataFormatter.Format(compactJson.RootElement.EnumerateObject()
            .ToDictionary(property => property.Name, property => property.Value), true);
        Check(compactDetails == "ID: item-id\nDescription: Item description",
            "Item details repeated the heading or included hidden fields or excess spacing.");
        using var versionJson = JsonDocument.Parse("""
            {"id":"version-id","contentItemId":"item-id","versionNo":1,"status":"Active",
             "tags":["production"],"readOnly":false,"flags":1,"description":"Version description"}
            """);
        var versionDetails = ContentMetadataFormatter.Format(versionJson.RootElement.EnumerateObject()
            .ToDictionary(property => property.Name, property => property.Value), false);
        Check(versionDetails == "ID: version-id\nDescription: Version description",
            "Version details repeated the item ID or version header, or included hidden fields.");
        Check(new ContentEditTarget { Status = "Active", VersionNo = 1 }.IsActive &&
            !new ContentEditTarget { Status = "0", VersionNo = 1 }.CanActivate &&
            !new ContentEditTarget { Status = "In_Development", VersionNo = 1 }.IsActive,
            "Active content version status was not recognized.");
        using var edgeCases = JsonDocument.Parse("""{"tags":null,"createdDate":9223372036854775807,"lastModifiedDate":"not-a-date"}""");
        var edgeDetails = ContentMetadataFormatter.Format(edgeCases.RootElement.EnumerateObject()
            .ToDictionary(property => property.Name, property => property.Value), true);
        Check(edgeDetails.Contains("Content item tags: None") && edgeDetails.Contains("9223372036854775807") &&
            edgeDetails.Contains("not-a-date"), "Null tags or invalid dates were not displayed accurately.");
    }
    var editGroup = new ContentEditGroup(new ContentEditTarget { ContentId = "item" },
        [new ContentEditTarget { ContentId = "item", VersionNo = 1 }, new ContentEditTarget { ContentId = "item", VersionNo = 2 }]);
    var selectionChanges = 0;
    editGroup.SelectionChanged += (_, _) => selectionChanges++;
    editGroup.SelectAllVersions(true);
    Check(editGroup.AllVersionsSelected == true && !editGroup.Item.Selected && editGroup.Versions.All(version => version.Selected),
        "Selecting all versions also selected item tags or missed a version.");
    editGroup.Versions[0].Selected = false;
    Check(!editGroup.AllVersionsSelected && editGroup.AllVersionsLabel.Contains("1 of 2 selected") && selectionChanges == 3,
        "A partial version selection was not reported.");
    editGroup.Item.Selected = true;
    editGroup.SelectAllVersions(false);
    Check(editGroup.Item.Selected && editGroup.AllVersionsSelected == false && editGroup.Versions.All(version => !version.Selected),
        "Clearing all versions changed item selection or left a version selected.");
    var emptyEditGroup = new ContentEditGroup(new ContentEditTarget { ContentId = "empty" }, []);
    Check(!emptyEditGroup.HasVersions && emptyEditGroup.AllVersionsSelected == false,
        "An item without versions permitted selecting versions.");
    Check(ServerConnectionDiagnostics.Hostname("https://DEPLOYR.example.test:7281", "Profile") == "deployr.example.test",
        "Home did not separate the server hostname from its URL.");
    Check(ServerConnectionDiagnostics.Hostname("", "DeployR") == "DeployR", "An unconfigured server lost its profile fallback.");
    Check(ServerConnectionDiagnostics.DescribeLocalService("Stopped").Contains("stopped and cannot accept connections"),
        "Stopped-service diagnostics did not explain the failed connection.");
    Check(ServerConnectionDiagnostics.DescribeLocalService("Running").Contains("A stopped service is not the cause"),
        "A running service was blamed for the connection failure.");
    Check(ServerConnectionDiagnostics.DescribeLocalService("Paused").Contains("Resume it"), "Paused-service recovery was missing.");
    foreach (var status in new[] { "StartPending", "ContinuePending", "StopPending", "PausePending" })
        Check(ServerConnectionDiagnostics.DescribeLocalService(status).Contains(status), "A pending service state was not reported.");
    var invalidService = false;
    try { ServerConnectionDiagnostics.DescribeLocalService("Unknown"); }
    catch (InvalidDataException) { invalidService = true; }
    Check(invalidService, "An invalid service status was accepted.");
    Console.WriteLine("PASS: Home hostname labeling and accurate stopped/running/paused/pending service diagnostics");
    foreach (var (filter, purposes) in new (string, string[])[]
    {
        ("Application", ["Application", "1"]), ("OperatingSystem", ["OperatingSystem", "0"]),
        ("DriverPack", ["DriverPack", "Drivers", "2"]), ("Other", ["Other", "3"])
    })
    {
        foreach (var purpose in purposes)
            Check(ContentPurpose.Matches(purpose, filter), $"Content purpose {purpose} did not match {filter}.");
        Check(!ContentPurpose.Matches("BootImage", filter), $"Boot-image content was included in {filter}.");
    }
    Check(ContentPurpose.Matches("BootImage", "All") && !ContentPurpose.Matches("Application", "Other"),
        "Content purpose filtering included the wrong items.");
    await AutomationTests.RunAsync(root);
    foreach (var app in ApplicationPackage.Catalog)
    {
        if (app.Id == "sysinternals") continue;
        foreach (var architecture in app.Architectures)
        {
            var options = new ApplicationSettings { Architecture = architecture };
            var asset = app.Id switch
            {
                "notepad-plus-plus" => $"npp.1.2.3.Installer{(architecture == "x64" ? ".x64" : "")}.exe",
                "7zip" => $"7z123{(architecture == "x64" ? "-x64" : "")}.msi",
                "jiffshot" => $"Devolutions.Jiffshot-windows-{architecture}-1.2.3.msi",
                "powertoys" => $"PowerToysSetup-1.2.3.0-{architecture}.exe",
                "windirstat" => $"WinDirStat-{architecture}.msi",
                "obsidian" => "Obsidian-1.2.3.exe",
                "git" => "Git-1.2.3-64-bit.exe",
                "brave" => "BraveBrowserStandaloneSetup.exe",
                "paintdotnet" => $"paint.net.1.2.3.winmsi.{architecture}.zip",
                "obs" => $"OBS-Studio-1.2.3-Windows-{architecture}-Installer.exe",
                _ => ""
            };
            var metadata = app.Id is "firefox" or "thunderbird"
                ? """{"LATEST_FIREFOX_VERSION":"1.2.3","LATEST_THUNDERBIRD_VERSION":"1.2.3"}"""
                : app.Id == "vscode" ? $$"""{"productVersion":"1.2.3","url":"https://vscode.download.prss.microsoft.com/installer.exe","sha256hash":"{{new string('a', 64)}}"}"""
                : app.Id == "vlc" ? "<a>vlc-1.2.3.tar.xz</a>"
                : app.Id == "rdm" ? """<a href="https://cdn.devolutions.net/download/Setup.RemoteDesktopManager.win-x64.1.2.3.0.msi">MSI</a>"""
                : app.Id == "chrome" ? """[{"version":"1.2.3"}]"""
                : app.Id == "libreoffice" ? """<a href="1.2.3/">1.2.3/</a>"""
                : app.Id == "git" ? $$"""{"tag_name":"v1.2.3.windows.1","assets":[{"name":"{{asset}}","browser_download_url":"https://github.com/git-for-windows/git/releases/download/v1.2.3.windows.1/{{asset}}","digest":"sha256:{{new string('a', 64)}}"}]}"""
                : app.Id == "windirstat" ? $$"""{"tag_name":"release/v1.2.3","assets":[{"name":"{{asset}}","browser_download_url":"https://github.com/windirstat/windirstat/releases/download/release/v1.2.3/{{asset}}","digest":"sha256:{{new string('a', 64)}}"}]}"""
                : $$"""{"tag_name":"v1.2.3","assets":[{"name":"{{asset}}","browser_download_url":"https://github.com/vendor/app/releases/download/v1.2.3/{{asset}}","digest":"sha256:{{new string('a', 64)}}"}]}""";
            var release = ApplicationPackage.ReadRelease(app, options, metadata);
            Check(release.Version == (app.Id is "rdm" or "powertoys" ? "1.2.3.0" : "1.2.3") && release.Url.Scheme == "https", $"{app.Name} {architecture} metadata was not resolved.");
            if (app.Id == "vlc") Check(release.Url.AbsolutePath.Contains(architecture == "x64" ? "/win64/" : "/win32/"), "VLC installer architecture was not matched.");
            if (app.Repository is not null)
            {
                var failed = false;
                try { ApplicationPackage.ReadRelease(app, options, metadata.Replace(asset, "wrong-architecture.exe")); }
                catch (InvalidDataException) { failed = true; }
                Check(failed, "Missing architecture-specific assets were accepted.");
            }
        }
    }
    var rdm = ApplicationPackage.Catalog.Single(app => app.Id == "rdm");
    var rdmSettings = new ApplicationSettings();
    var rdmRelease = ApplicationPackage.ReadRelease(rdm, rdmSettings, """
        <a href="https://cdn.devolutions.net/download/Setup.RemoteDesktopManager.win-x64.2026.9.9.0.msi">Maintenance</a>
        <a href='https://cdn.devolutions.net/download/Setup.RemoteDesktopManager.win-x64.2026.10.1.0.msi'>Current</a>
        <a href="https://example.test/download/Setup.RemoteDesktopManager.win-x64.9999.1.1.0.msi">Untrusted</a>
        <a href="https://cdn.devolutions.net/download/Setup.RemoteDesktopManager.win-arm64.9999.1.1.0.msi">Other architecture</a>
        """);
    Check(rdmRelease.Version == "2026.10.1.0" &&
        rdmRelease.Url.AbsoluteUri == "https://cdn.devolutions.net/download/Setup.RemoteDesktopManager.win-x64.2026.10.1.0.msi",
        "Remote Desktop Manager did not select the newest official x64 MSI numerically.");
    foreach (var invalid in new[] {
        "<html>No installers</html>",
        """<a href="https://cdn.devolutions.net.example.test/download/Setup.RemoteDesktopManager.win-x64.2026.1.1.0.msi">Bad host</a>""",
        """<a href="http://cdn.devolutions.net/download/Setup.RemoteDesktopManager.win-x64.2026.1.1.0.msi">Insecure</a>"""
    })
    {
        var rejectedRdmLink = false;
        try { ApplicationPackage.ReadRelease(rdm, rdmSettings, invalid); }
        catch (InvalidDataException) { rejectedRdmLink = true; }
        Check(rejectedRdmLink, "Remote Desktop Manager accepted an absent or untrusted MSI link.");
    }
    var unsupportedRdmArchitecture = false;
    try { await ApplicationPackage.GetReleaseAsync(rdm, new ApplicationSettings { Architecture = "arm64" }, CancellationToken.None); }
    catch (InvalidDataException) { unsupportedRdmArchitecture = true; }
    Check(unsupportedRdmArchitecture, "Remote Desktop Manager accepted an unsupported architecture.");
    var powerToys = ApplicationPackage.Catalog.Single(app => app.Id == "powertoys");
    const string powerToysMetadata = """
        {"tag_name":"v0.102.3290","assets":[
        {"name":"PowerToysUserSetup-0.102.3290.0-x64.exe","browser_download_url":"https://github.com/microsoft/PowerToys/user.exe"},
        {"name":"PowerToysSetup-0.102.3290.0-x64.exe","browser_download_url":"https://github.com/microsoft/PowerToys/machine-x64.exe"},
        {"name":"PowerToysSetup-0.102.3290.0-arm64.exe","browser_download_url":"https://github.com/microsoft/PowerToys/machine-arm64.exe"},
        {"name":"PowerToysSetup-0.102.3291.0-x64.exe","browser_download_url":"https://github.com/microsoft/PowerToys/wrong-version.exe"}]}
        """;
    foreach (var architecture in powerToys.Architectures)
    {
        var release = ApplicationPackage.ReadRelease(powerToys, new ApplicationSettings { Architecture = architecture }, powerToysMetadata);
        Check(release.Version == "0.102.3290.0" && release.Url.AbsolutePath.EndsWith($"machine-{architecture}.exe"),
            $"PowerToys did not choose the version-matched machine-wide {architecture} installer.");
    }
    var onlyUserInstaller = false;
    try { ApplicationPackage.ReadRelease(powerToys, new ApplicationSettings(), """
        {"tag_name":"v0.102.3290","assets":[
        {"name":"PowerToysUserSetup-0.102.3290.0-x64.exe","browser_download_url":"https://github.com/microsoft/PowerToys/user.exe"}]}
        """); }
    catch (InvalidDataException) { onlyUserInstaller = true; }
    Check(onlyUserInstaller, "PowerToys accepted a per-user installer instead of a machine-wide installer.");
    Check(ApplicationPackage.InstallCommand(powerToys, "PowerToysSetup-0.102.3290.0-x64.exe") ==
        "\"PowerToysSetup-0.102.3290.0-x64.exe\" /quiet /norestart", "PowerToys silent install command is incorrect.");
    var windirstat = ApplicationPackage.Catalog.Single(app => app.Id == "windirstat");
    var windirstatRelease = ApplicationPackage.ReadRelease(windirstat, new ApplicationSettings(), """
        {"tag_name":"release/v2.9.3","assets":[
        {"name":"WinDirStat-x86.msi","browser_download_url":"https://github.com/windirstat/windirstat/releases/download/release/v2.9.3/WinDirStat-x86.msi"},
        {"name":"WinDirStat-x64.msi","browser_download_url":"https://github.com/windirstat/windirstat/releases/download/release/v2.9.3/WinDirStat-x64.msi"},
        {"name":"WinDirStat.zip","browser_download_url":"https://github.com/windirstat/windirstat/releases/download/release/v2.9.3/WinDirStat.zip"}]}
        """);
    Check(windirstatRelease.Version == "2.9.3" && windirstatRelease.Url.AbsolutePath.EndsWith("/WinDirStat-x64.msi"),
        "WinDirStat did not select the x64 MSI or parse the release tag.");
    var obsidian = ApplicationPackage.Catalog.Single(app => app.Id == "obsidian");
    Check(ApplicationPackage.InstallCommand(obsidian, "Obsidian-1.15.1.exe") == "\"Obsidian-1.15.1.exe\" /S /allusers",
        "Obsidian's machine-wide silent installation command is incorrect.");
    var git = ApplicationPackage.Catalog.Single(app => app.Id == "git");
    var gitRevision = ApplicationPackage.ReadRelease(git, new ApplicationSettings(), """
        {"tag_name":"v2.56.1.windows.2","assets":[
        {"name":"Git-2.56.1.2-64-bit.exe","browser_download_url":"https://github.com/git-for-windows/git/releases/download/v2.56.1.windows.2/Git-2.56.1.2-64-bit.exe"},
        {"name":"Git-2.56.1.2-arm64.exe","browser_download_url":"https://github.com/git-for-windows/git/releases/download/v2.56.1.windows.2/Git-2.56.1.2-arm64.exe"}]}
        """);
    Check(gitRevision.Version == "2.56.1.2" && gitRevision.Url.AbsolutePath.EndsWith("Git-2.56.1.2-64-bit.exe"),
        "Git for Windows did not resolve the x64 installer and Windows revision.");
    var brave = ApplicationPackage.Catalog.Single(app => app.Id == "brave");
    Check(ApplicationPackage.InstallCommand(brave, "BraveBrowserStandaloneSetup.exe") ==
        "\"BraveBrowserStandaloneSetup.exe\" /silent /install", "Brave's machine-wide silent command is incorrect.");
    var libreoffice = ApplicationPackage.Catalog.Single(app => app.Id == "libreoffice");
    var libreofficeRelease = ApplicationPackage.ReadRelease(libreoffice, new ApplicationSettings(),
        """<a href="26.2.10/">older</a><a href="26.8.3/">latest</a><a href="26.8.2/">previous</a>""");
    Check(libreofficeRelease.Version == "26.8.3" && libreofficeRelease.Url.Host == "ftp.osuosl.org",
        "LibreOffice did not select the newest stable x64 MSI.");
    var expectedLibreHash = new string('a', 64);
    Check(ApplicationPackage.ReadLibreOfficeChecksum("26.8.3", $"{expectedLibreHash}  LibreOffice_26.8.3_Win_x86-64.msi\n") == expectedLibreHash,
        "LibreOffice did not accept the matching vendor checksum.");
    var rejectedLibreHash = false;
    try { ApplicationPackage.ReadLibreOfficeChecksum("26.8.3", $"{expectedLibreHash}  wrong.msi"); }
    catch (InvalidDataException) { rejectedLibreHash = true; }
    Check(rejectedLibreHash, "LibreOffice accepted a checksum for the wrong installer.");
    var sysinternals = ApplicationPackage.Catalog.Single(app => app.Id == "sysinternals");
    var suiteTime = new DateTimeOffset(2026, 12, 15, 16, 12, 40, TimeSpan.Zero);
    var suite = ApplicationPackage.SysinternalsRelease(suiteTime, "\"suite-etag\"");
    Check(suite.Version == "2026.12.15.161240" && suite.ETag == "\"suite-etag\"" &&
        suite.Url.AbsoluteUri == "https://download.sysinternals.com/files/SysinternalsSuite.zip",
        "Sysinternals did not derive its version from the archive's UTC modification time.");
    foreach (var metadata in new (DateTimeOffset? Time, string? Tag)[] { (null, "\"tag\""), (suiteTime, null), (suiteTime, "W/\"tag\"") })
    {
        var rejectedSuiteMetadata = false;
        try { ApplicationPackage.SysinternalsRelease(metadata.Time, metadata.Tag); }
        catch (InvalidDataException) { rejectedSuiteMetadata = true; }
        Check(rejectedSuiteMetadata, "Sysinternals accepted missing or weak update metadata.");
    }
    Check(ApplicationPackage.InstallCommand(sysinternals, "SysinternalsSuite.zip") ==
        "powershell.exe -NoProfile -NonInteractive -Command \"Expand-Archive -LiteralPath 'SysinternalsSuite.zip' -DestinationPath 'C:\\SysInternals' -Force -ErrorAction Stop\"",
        "Sysinternals extraction command is incorrect.");
    Check(ApplicationPackage.ParseVersion("1.2") == ApplicationPackage.ParseVersion("1.2.0.0"), "Application versions were not normalized for comparison.");
    var installerFixture = Path.Combine(root, "bad.exe");
    File.WriteAllText(installerFixture, "<html>download failed</html>");
    var rejectedInstaller = false;
    try { ApplicationPackage.ValidateInstaller(installerFixture); }
    catch (InvalidDataException) { rejectedInstaller = true; }
    Check(rejectedInstaller, "HTML was accepted as an installer.");
    var dos = new byte[128];
    dos[0] = (byte)'M'; dos[1] = (byte)'Z'; dos[60] = 64;
    File.WriteAllBytes(installerFixture, dos);
    rejectedInstaller = false;
    try { ApplicationPackage.ValidateInstaller(installerFixture); }
    catch (InvalidDataException) { rejectedInstaller = true; }
    Check(rejectedInstaller, "A DOS-only/16-bit EXE was accepted.");
    dos[64] = (byte)'P'; dos[65] = (byte)'E';
    File.WriteAllBytes(installerFixture, dos);
    ApplicationPackage.ValidateInstaller(installerFixture);
    Check(ApplicationPackage.InstallCommand(ApplicationPackage.Catalog.Single(app => app.Id == "paintdotnet"), "installer.msi")
        == "msiexec.exe /i \"installer.msi\" /qn /norestart", "Paint.NET MSI received EXE installation arguments.");
    var msiBytes = new byte[] { 0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1 };
    var msiHash = Convert.ToHexString(SHA256.HashData(msiBytes));
    var progressFixture = new Progress<string>(_ => { });
    using (var http = new HttpClient(new FixtureDownloadHandler(msiBytes, lastModified: suiteTime.AddSeconds(1), etag: suite.ETag)))
    {
        var rejectedChangedSuite = false;
        try { await ApplicationPackage.PrepareAsync(sysinternals, suite, root, progressFixture, CancellationToken.None, "pwsh.exe", http); }
        catch (InvalidDataException) { rejectedChangedSuite = true; }
        Check(rejectedChangedSuite, "Sysinternals accepted a download whose metadata changed after lookup.");
    }
    using (var maliciousSuiteStream = new MemoryStream())
    {
        using (var archive = new ZipArchive(maliciousSuiteStream, ZipArchiveMode.Create, true))
        {
            using (var entry = archive.CreateEntry("tool.exe").Open()) entry.Write(msiBytes);
            using (var entry = archive.CreateEntry("script.ps1").Open()) entry.Write(msiBytes);
        }
        using var http = new HttpClient(new FixtureDownloadHandler(maliciousSuiteStream.ToArray(), lastModified: suiteTime, etag: suite.ETag));
        var rejectedSuiteContent = false;
        try { await ApplicationPackage.PrepareAsync(sysinternals, suite, root, progressFixture, CancellationToken.None, "pwsh.exe", http); }
        catch (InvalidDataException) { rejectedSuiteContent = true; }
        Check(rejectedSuiteContent, "Sysinternals accepted an unexpected script inside the archive.");
    }
    using (var unsignedSuiteStream = new MemoryStream())
    {
        using (var archive = new ZipArchive(unsignedSuiteStream, ZipArchiveMode.Create, true))
        using (var entry = archive.CreateEntry("unsigned.exe").Open()) entry.Write(msiBytes);
        using var http = new HttpClient(new FixtureDownloadHandler(unsignedSuiteStream.ToArray(), lastModified: suiteTime, etag: suite.ETag));
        var rejectedUnsignedSuite = false;
        try { await ApplicationPackage.PrepareAsync(sysinternals, suite, root, progressFixture, CancellationToken.None, "pwsh.exe", http); }
        catch (InvalidDataException) { rejectedUnsignedSuite = true; }
        Check(rejectedUnsignedSuite, "Sysinternals accepted an unsigned executable.");
    }
    using (var http = new HttpClient(new FixtureDownloadHandler(msiBytes,
        "attachment; filename=\"SysinternalsSuite'payload.zip\"", suiteTime, suite.ETag)))
    {
        var rejectedSuiteFilename = false;
        try { await ApplicationPackage.PrepareAsync(sysinternals, suite, root, progressFixture, CancellationToken.None, "pwsh.exe", http); }
        catch (InvalidDataException) { rejectedSuiteFilename = true; }
        Check(rejectedSuiteFilename, "Sysinternals accepted an unexpected filename in its extraction command.");
    }
    var firefox = ApplicationPackage.Catalog.Single(app => app.Id == "firefox");
    using (var http = new HttpClient(new FixtureDownloadHandler(msiBytes)))
    {
        var release = new ApplicationRelease("1.2.3",
            new Uri("https://archive.mozilla.org/pub/firefox/Firefox%20Setup%201.2.3.msi"), msiHash);
        var prepared = await ApplicationPackage.PrepareAsync(firefox, release, root, progressFixture, CancellationToken.None, "pwsh.exe", http);
        Check(prepared.InstallerFile == "Firefox Setup 1.2.3.msi" &&
            prepared.InstallationCommand == "msiexec.exe /i \"Firefox Setup 1.2.3.msi\" /qn /norestart" &&
            File.ReadAllBytes(Path.Combine(prepared.Folder, prepared.InstallerFile)).SequenceEqual(msiBytes),
            "Firefox filename or installation command did not preserve the downloaded MSI.");
    }
    using (var http = new HttpClient(new FixtureDownloadHandler(msiBytes)))
    {
        var prepared = await ApplicationPackage.PrepareAsync(rdm, rdmRelease with { Sha256 = msiHash }, root, progressFixture, CancellationToken.None, "pwsh.exe", http);
        Check(prepared.InstallerFile == "Setup.RemoteDesktopManager.win-x64.2026.10.1.0.msi" &&
            prepared.InstallationCommand == $"msiexec.exe /i \"{prepared.InstallerFile}\" /qn /norestart",
            "Remote Desktop Manager did not preserve its MSI filename or silent installation command.");
    }
    using (var http = new HttpClient(new FixtureDownloadHandler(msiBytes)))
    {
        var prepared = await ApplicationPackage.PrepareAsync(windirstat, windirstatRelease with { Sha256 = msiHash }, root, progressFixture, CancellationToken.None, "pwsh.exe", http);
        Check(prepared.InstallerFile == "WinDirStat-x64.msi" &&
            prepared.InstallationCommand == "msiexec.exe /i \"WinDirStat-x64.msi\" /qn /norestart",
            "WinDirStat did not preserve its MSI filename or silent installation command.");
    }
    using (var http = new HttpClient(new FixtureDownloadHandler(dos, "attachment; filename=\"VSCode Setup 1.2.3.exe\"")))
    {
        var app = ApplicationPackage.Catalog.Single(item => item.Id == "vscode");
        var release = new ApplicationRelease("1.2.3",
            new Uri("https://update.code.visualstudio.com/1.2.3/win32-x64/stable"), Convert.ToHexString(SHA256.HashData(dos)));
        var prepared = await ApplicationPackage.PrepareAsync(app, release, root, progressFixture, CancellationToken.None, "pwsh.exe", http);
        Check(prepared.InstallerFile == "VSCode Setup 1.2.3.exe" &&
            prepared.InstallationCommand == "\"VSCode Setup 1.2.3.exe\" /VERYSILENT /NORESTART /MERGETASKS=!runcode",
            "The response filename or EXE installation command was not preserved.");
    }
    using (var http = new HttpClient(new FixtureDownloadHandler(dos)))
    {
        var release = new ApplicationRelease("0.102.3290.0",
            new Uri("https://github.com/microsoft/PowerToys/releases/download/v0.102.3290/PowerToysSetup-0.102.3290.0-x64.exe"),
            Convert.ToHexString(SHA256.HashData(dos)));
        var prepared = await ApplicationPackage.PrepareAsync(powerToys, release, root, progressFixture, CancellationToken.None, "pwsh.exe", http);
        Check(prepared.InstallerFile == "PowerToysSetup-0.102.3290.0-x64.exe" &&
            prepared.InstallationCommand == $"\"{prepared.InstallerFile}\" /quiet /norestart",
            "PowerToys did not preserve the EXE filename or silent installation command.");
    }
    using var archiveStream = new MemoryStream();
    using (var archive = new ZipArchive(archiveStream, ZipArchiveMode.Create, true))
    using (var entry = archive.CreateEntry("paint.net.1.2.3.msi").Open())
        entry.Write(msiBytes);
    var archiveBytes = archiveStream.ToArray();
    using (var http = new HttpClient(new FixtureDownloadHandler(archiveBytes)))
    {
        var app = ApplicationPackage.Catalog.Single(item => item.Id == "paintdotnet");
        var release = new ApplicationRelease("1.2.3",
            new Uri("https://github.com/vendor/app/releases/download/v1/paint.net.1.2.3.winmsi.x64.zip"),
            Convert.ToHexString(SHA256.HashData(archiveBytes)));
        var prepared = await ApplicationPackage.PrepareAsync(app, release, root, progressFixture, CancellationToken.None, "pwsh.exe", http);
        Check(prepared.InstallerFile == "paint.net.1.2.3.msi" &&
            prepared.InstallationCommand == "msiexec.exe /i \"paint.net.1.2.3.msi\" /qn /norestart" &&
            File.Exists(Path.Combine(prepared.Folder, prepared.InstallerFile)) &&
            Directory.GetFiles(prepared.Folder).Length == 1,
            "Paint.NET did not retain the extracted MSI's filename.");
    }
    foreach (var header in new[] { "attachment; filename=\"..\\evil.msi\"", "attachment; filename=\"CON.msi\"", "attachment; filename=\"bad.exe\"" })
    {
        using var http = new HttpClient(new FixtureDownloadHandler(msiBytes, header));
        var release = new ApplicationRelease("1.2.3", new Uri("https://archive.mozilla.org/Firefox.msi"), msiHash);
        var rejectedName = false;
        try { await ApplicationPackage.PrepareAsync(firefox, release, root, progressFixture, CancellationToken.None, "pwsh.exe", http); }
        catch (InvalidDataException) { rejectedName = true; }
        Check(rejectedName, "Unsafe or mismatched download filename was accepted.");
    }
    Console.WriteLine("PASS: original MSI, EXE, and extracted archive filenames, install commands, and unsafe filename rejection");
    Console.WriteLine("PASS: application release metadata, supported architectures, numeric comparisons, and installer validation");
    var store = new SettingsStore(Path.Combine(root, "data"), RegistryHive.CurrentUser, settingsKeyRoot + @"\main");
    var passcode = "fixture-native-passcode";
    var defaults = store.Load();
    Check(defaults.OfficePath == Path.Combine(store.DataRoot, "Office"), "Office staging folder must default under the data root.");
    var sourceRepo = Path.Combine(root, "source-repo");
    Directory.CreateDirectory(sourceRepo);
    var storageLog = new List<string>();
    var fallback = Path.Combine(root, "fallback-apps");
    Check(ContentStorage.Resolve(sourceRepo, true, "Applications", fallback, storageLog.Add) == Path.Combine(sourceRepo, "Applications"),
        "Local writable SourceRepo was not used for applications.");
    Check(Directory.GetFiles(Path.Combine(sourceRepo, "Applications")).Length == 0, "Storage access probe left a temporary file.");
    Check(ContentStorage.Resolve(sourceRepo, false, "Applications", fallback, storageLog.Add) == fallback,
        "A remote profile used its server's SourceRepo on the current machine.");
    File.WriteAllText(Path.Combine(sourceRepo, "Office"), "existing file");
    Check(ContentStorage.Resolve(sourceRepo, true, "Office", fallback, storageLog.Add) == fallback &&
        storageLog.Any(message => message.StartsWith("WARNING:", StringComparison.Ordinal)) &&
        File.ReadAllText(Path.Combine(sourceRepo, "Office")) == "existing file",
        "An unavailable SourceRepo failed to report the fallback or changed existing content.");
    Check(ContentStorage.Resolve(Path.Combine(root, "missing-repo"), true, "Applications", fallback, storageLog.Add) == fallback &&
        ContentStorage.Resolve("", true, "Applications", fallback, storageLog.Add) == fallback,
        "An absent or unconfigured SourceRepo did not use ProgramData fallback.");
    var scratchParent = Path.Combine(root, "data", "Temp");
    var scratch = Path.Combine(scratchParent, $"WinPE-{Guid.NewGuid():N}");
    var otherScratch = Path.Combine(scratchParent, $"WinPE-{Guid.NewGuid():N}");
    Directory.CreateDirectory(Path.Combine(scratch, "DriverPacks"));
    Directory.CreateDirectory(otherScratch);
    File.WriteAllText(Path.Combine(scratch, "DriverPacks", "driver.inf"), "fixture");
    ContentStorage.DeleteWinPEScratch(Path.Combine(root, "data"), scratch);
    Check(!Directory.Exists(scratch) && Directory.Exists(otherScratch), "Scratch cleanup deleted the wrong operation or failed to clean its own.");
    var refusedScratch = false;
    try { ContentStorage.DeleteWinPEScratch(Path.Combine(root, "data"), scratchParent); }
    catch (InvalidDataException) { refusedScratch = true; }
    Check(refusedScratch && Directory.Exists(otherScratch), "Scratch cleanup accepted a broad or unowned directory.");
    Console.WriteLine("PASS: server-local writable SourceRepo routing, probe cleanup, remote isolation, and explicit unavailable-folder fallback");
    var stifleRSource = Path.Combine(root, "cached-stifler.msi");
    File.WriteAllText(stifleRSource, "fixture StifleR client");
    var stifleRHash = Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(stifleRSource)));
    var applications = Path.Combine(sourceRepo, "Applications");
    var temp = Path.Combine(sourceRepo, "Temp");
    const string stifleRSettings = """{"SettingsOptions":{"LogEventLevel":"Information"}}""";
    var stifleR = await ContentStorage.PrepareStifleRAsync(stifleRSource, "3.1.2650.1333", stifleRHash, stifleRSettings,
        applications, temp, false, CancellationToken.None);
    Check(stifleR.Folder == Path.Combine(applications, "StifleR Client", "3.1.2650.1333") &&
        Directory.GetFiles(stifleR.Folder).Length == 2 && Directory.GetDirectories(stifleR.Folder).Length == 0 &&
        File.ReadAllText(Path.Combine(stifleR.Folder, "StifleRClient.2psImport")) == stifleRSettings &&
        !Directory.EnumerateFileSystemEntries(temp).Any(), "StifleR content was not promoted directly into its version folder with staging cleaned.");
    var unconfirmed = false;
    try { await ContentStorage.PrepareStifleRAsync(stifleRSource, "3.1.2650.1333", stifleRHash, "{}",
        applications, temp, false, CancellationToken.None); }
    catch (IOException) { unconfirmed = true; }
    Check(unconfirmed && File.ReadAllText(Path.Combine(stifleR.Folder, "StifleRClient.2psImport")) == stifleRSettings &&
        !Directory.EnumerateFileSystemEntries(temp).Any(), "Unconfirmed replacement modified prepared content or left staging files.");
    var legacy = Path.Combine(stifleR.Folder, Guid.NewGuid().ToString("N"));
    Directory.CreateDirectory(legacy);
    File.WriteAllText(Path.Combine(legacy, "older-settings.2psImport"), "preserve legacy files");
    const string updatedStifleRSettings = """{"SettingsOptions":{"LogEventLevel":"Verbose"}}""";
    stifleR = await ContentStorage.PrepareStifleRAsync(stifleRSource, "3.1.2650.1333", stifleRHash, updatedStifleRSettings,
        applications, temp, true, CancellationToken.None);
    Check(stifleR.PreviousFolder is not null && stifleR.PreviousFolder.StartsWith(temp + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) &&
        File.ReadAllText(Path.Combine(stifleR.PreviousFolder, "StifleRClient.2psImport")) == stifleRSettings &&
        File.ReadAllText(Path.Combine(stifleR.PreviousFolder, Path.GetFileName(legacy), "older-settings.2psImport")) == "preserve legacy files" &&
        File.ReadAllText(Path.Combine(stifleR.Folder, "StifleRClient.2psImport")) == updatedStifleRSettings &&
        Directory.GetFiles(stifleR.Folder).Length == 2 && !Directory.EnumerateDirectories(stifleR.Folder).Any(),
        "Replacement did not preserve previous/legacy files in Temp or left GUID folders in published content.");
    var retained = Directory.GetDirectories(temp).Length;
    foreach (var cancelled in new[] { false, true })
    {
        var preparationRejected = false;
        try { await ContentStorage.PrepareStifleRAsync(stifleRSource, "3.1.2650.1333", new string('0', 64), "{}",
            applications, temp, true, cancelled ? new CancellationToken(true) : CancellationToken.None); }
        catch (Exception exception) when (exception is InvalidDataException or OperationCanceledException) { preparationRejected = true; }
        Check(preparationRejected && Directory.GetDirectories(temp).Length == retained &&
            File.ReadAllText(Path.Combine(stifleR.Folder, "StifleRClient.2psImport")) == updatedStifleRSettings,
            "A cancelled or invalid preparation changed existing content or left temporary staging.");
    }
    Console.WriteLine("PASS: StifleR SourceRepo Temp staging, clean version folders, explicit replacement, preserved legacy files, and failure/cancellation cleanup");
    Check(defaults.Office.Name == "Microsoft Office 365", "Default Office application name was not updated.");
    const string releaseMetadata = """[{"channelId":"Current","alternateNames":["Monthly"],"latestVersion":"16.0.20625.20206"},{"channelId":"MonthlyEnterprise","alternateNames":[],"latestVersion":"16.0.20625.20204"}]""";
    Check(OfficePackage.ReadAvailableBuild(releaseMetadata, "Monthly") == new Version("16.0.20625.20206") &&
        OfficePackage.ReadAvailableBuild(releaseMetadata, "MonthlyEnterprise") == new Version("16.0.20625.20204"),
        "Available Office build did not follow the selected channel.");
    foreach (var metadata in new[] { releaseMetadata.Replace("16.0.20625.20206", "bad"), "[]" })
    {
        var failed = false;
        try { OfficePackage.ReadAvailableBuild(metadata, "Current"); }
        catch (InvalidDataException) { failed = true; }
        Check(failed, "Missing or invalid release metadata was accepted.");
    }
    const string officeNotes = """
        ## Version 2612: December 20
        *Version 2612 (Build 20630.20299)*
        - Future release outside the requested range.
        ## Version 2611: December 15
        *Version 2611 (Build 20625.20232)*
        ### Resolved issues
        ### Excel
        - Test fix for saving a workbook.
        ## Version 2611: December 10
        *Version 2611 (Build 20625.20220)*
        - Test performance improvement.
        ## Version 2611: December 08
        *Version 2611 (Build 20625.20206)*
        - Baseline release, not a new change.
        ## Archives
        Not part of a release.
        """;
    var uploadedOffice = new Version("16.0.20625.20206");
    var onlineOffice = new Version("16.0.20625.20232");
    var officeChanges = OfficePackage.ReadChangelog(officeNotes, "Monthly", uploadedOffice, onlineOffice);
    Check(officeChanges.Releases.Select(release => release.Build).SequenceEqual(
        new[] { onlineOffice, new Version("16.0.20625.20220") }) &&
        officeChanges.IncludesOnlineBuild && officeChanges.CoversUploadedBuild,
        "Office changelog did not include exactly builds newer than uploaded and at most the online build.");
    Check(officeChanges.Releases[0].Notes.Contains("Excel") && officeChanges.Releases[0].Notes.Contains("Test fix") &&
        !officeChanges.Releases[0].Notes.Contains("###") &&
        officeChanges.Releases[0].Source.AbsoluteUri == "https://learn.microsoft.com/en-us/officeupdates/current-channel#version-2611-december-15",
        "Office changelog lost published details or the official per-build source.");
    var partialOfficeChanges = OfficePackage.ReadChangelog(officeNotes, "Current",
        new Version("16.0.1.1"), new Version("16.0.20625.20233"));
    Check(!partialOfficeChanges.IncludesOnlineBuild && !partialOfficeChanges.CoversUploadedBuild &&
        partialOfficeChanges.Releases.All(release => !release.Notes.Contains("Not part of a release")),
        "Office changelog implied complete coverage or included non-release sections.");
    foreach (var invalidOfficeNotes in new[] { "Unexpected HTML or Markdown", "## Version 2611: December 15\nMissing build metadata." })
    {
        var notesRejected = false;
        try { OfficePackage.ReadChangelog(invalidOfficeNotes, "Current", uploadedOffice, onlineOffice); }
        catch (InvalidDataException) { notesRejected = true; }
        Check(notesRejected, "Unrecognized Office release notes were silently presented as no changes.");
    }
    Console.WriteLine("PASS: Office changelog exact build range, official source links, archive boundaries, and explicit incomplete/invalid-note handling");
    var config = OfficePackage.CreateConfiguration("O365ProPlusEEANoTeamsRetail",
        ["VisioPro2024Volume", "ProjectProRetail", "AccessRuntimeRetail"], "64", "MonthlyEnterprise",
        "en-US", "fr-FR, EN-us, de-DE", ["Access", "Publisher", "OneDrive", "Groove"],
        "Example & Co", true, false, true);
    var add = config.Root!.Element("Add")!;
    var products = add.Elements("Product").ToArray();
    Check((string?)add.Attribute("Channel") == "MonthlyEnterprise" &&
        products.Select(item => (string?)item.Attribute("ID")).SequenceEqual(
            ["O365ProPlusEEANoTeamsRetail", "VisioPro2024Volume", "ProjectProRetail", "AccessRuntimeRetail"]) &&
        products.All(item => item.Elements("Language").Select(language => (string?)language.Attribute("ID"))
            .SequenceEqual(["en-US", "fr-FR", "de-DE"])) &&
        products[0].Elements("ExcludeApp").Select(app => (string?)app.Attribute("ID"))
            .SequenceEqual(["Access", "Publisher", "OneDrive", "Groove"]) &&
        products.Skip(1).All(item => item.Elements("ExcludeApp").Select(app => (string?)app.Attribute("ID"))
            .SequenceEqual(["OneDrive", "Groove"])) &&
        (string?)config.Root.Element("Display")!.Attribute("Level") == "None" &&
        (string?)config.Root.Element("Display")!.Attribute("AcceptEULA") == "TRUE" &&
        (string?)config.Root.Element("AppSettings")!.Element("Setup")!.Attribute("Value") == "Example & Co" &&
        config.Root.Element("RemoveMSI") is not null, "Office configuration lost selected options.");
    foreach (var invalidLanguage in new[] { "MatchInstalled", "en-GB", "bad id" })
    {
        var failed = false;
        try { OfficePackage.CreateConfiguration("O365ProPlusRetail", ["VisioProRetail"], "64", "Current",
            "en-US", invalidLanguage, [], "", false, true, true); }
        catch (InvalidDataException) { failed = true; }
        Check(failed, $"Unsupported language '{invalidLanguage}' was accepted.");
    }
    var imported = OfficePackage.ReadConfiguration("""
        <Configuration><Add SourcePath="\\old\share" DownloadPath="\\old\source" Version="16.0.1">
        <Product ID="O365ProPlusRetail"><Language ID="en-us" /></Product></Add>
        <Property Name="SharedComputerLicensing" Value="1" /></Configuration>
        """);
    Check(imported.Root!.Element("Add")!.Attribute("SourcePath") is null &&
        imported.Root.Element("Add")!.Attribute("DownloadPath") is null &&
        (string?)imported.Root.Element("Add")!.Attribute("Version") == "16.0.1" &&
        imported.Root.Element("Property") is not null, "Imported Office settings were not preserved safely.");
    foreach (var invalid in new[] {
        "<!DOCTYPE Configuration [<!ENTITY x SYSTEM 'file:///C:/test'>]><Configuration>&x;</Configuration>",
        "<Configuration><Add><Product ID='O365ProPlusRetail' /></Add></Configuration>"
    })
    {
        var failed = false;
        try { OfficePackage.ReadConfiguration(invalid); }
        catch (Exception exception) when (exception is InvalidDataException or System.Xml.XmlException) { failed = true; }
        Check(failed, "Invalid or unsafe Office XML was accepted.");
    }
    Console.WriteLine("PASS: Office defaults, generated settings, XML import, and unsafe XML rejection");
    Check(!defaults.SavePasscode && !defaults.AlwaysOverwrite && !defaults.AutoConnect,
        "Sensitive and destructive preferences must default off.");
    Check(defaults.BackupPath == Path.Combine(store.DataRoot, "Backups"), "Database backups must default to the Companion data folder.");
    Check(DeployRRegistryConnectionReader.Read(null) is null, "A missing server registry key should not be treated as a connection.");
    var registryTestPath = $@"Software\DeployRCompanionTests\{Guid.NewGuid():N}";
    try
    {
        using var registrySettings = Registry.CurrentUser.CreateSubKey(registryTestPath)
            ?? throw new IOException("Could not create the temporary registry test key.");
        registrySettings.SetValue("ClientURL", " https://example.test:7281 ");
        registrySettings.SetValue("ClientPasscode", "fixture-registry-passcode");
        registrySettings.SetValue("StifleRServerApiUrl", "https://dashboard.example.test:9000");
        var registryConnection = DeployRRegistryConnectionReader.Read(registrySettings);
        Check(registryConnection is
            { Server: "https://example.test:7281", Passcode: "fixture-registry-passcode", DashboardUrl: "https://dashboard.example.test:9000" },
            "The server URL, passcode, and StifleR dashboard URL were not read from registry settings.");
        registrySettings.DeleteValue("ClientPasscode");
        var rejectedRegistry = false;
        try { DeployRRegistryConnectionReader.Read(registrySettings); }
        catch (InvalidDataException) { rejectedRegistry = true; }
        Check(rejectedRegistry, "Incomplete server registry settings were accepted.");
        registrySettings.SetValue("ClientPasscode", "fixture-registry-passcode");
        registrySettings.SetValue("ClientURL", "file:///invalid");
        rejectedRegistry = false;
        try { DeployRRegistryConnectionReader.Read(registrySettings); }
        catch (InvalidDataException) { rejectedRegistry = true; }
        Check(rejectedRegistry, "A non-HTTP server registry URL was accepted.");
    }
    finally { Registry.CurrentUser.DeleteSubKeyTree(registryTestPath, throwOnMissingSubKey: false); }
    Console.WriteLine("PASS: DeployR machine registry URL/passcode loading and invalid configuration rejection");
    defaults.Server = "https://example.test:7281";
    defaults.ModulePath = Path.Combine(root, "PSModules", "DeployR.Utility", "DeployR.Utility.psd1");
    store.Save(defaults, passcode);
    Check(!store.ReadSettingsJson()!.Contains(passcode) && store.Load().ProtectedPasscode == "", "A non-opted-in passcode was persisted.");
    defaults.SavePasscode = true;
    defaults.AlwaysOverwrite = true;
    defaults.AutoConnect = true;
    store.Save(defaults, passcode);
    Check(store.RestorePasscode(store.Load()) == passcode && store.Load().AlwaysOverwrite && store.Load().AutoConnect,
        "Native settings round trip failed.");
    Check(!store.ReadSettingsJson()!.Contains(passcode), "A saved passcode must not be plaintext.");
    var beforeStifleRSave = store.ReadSettingsJson();
    var stifleRConfig = """{"SettingsOptions":{"StiflerServers":"https://stifler.example.test:1414","LogEventLevel":"Information"}}""";
    Check(store.LoadStifleRConfig(defaults.Server) is null, "A new server inherited a saved StifleR config.");
    var stifleRConfigPath = store.SaveStifleRConfig(defaults.Server, stifleRConfig);
    Check(new SettingsStore(store.DataRoot, RegistryHive.CurrentUser, settingsKeyRoot + @"\main").LoadStifleRConfig("https://EXAMPLE.test:7281/") == stifleRConfig,
        "Saved StifleR settings did not survive a fresh store or equivalent server URL.");
    Check(store.ReadSettingsJson() == beforeStifleRSave,
        "Saving StifleR settings persisted unrelated Settings drafts.");
    var otherStifleRServer = "https://other.example.test:7281";
    Check(store.LoadStifleRConfig(otherStifleRServer) is null && store.LoadStifleRConfig("https://example.test:7282") is null,
        "StifleR config storage did not isolate servers and ports.");
    var otherStifleRConfig = """{"SettingsOptions":{"LogEventLevel":"Verbose"}}""";
    store.SaveStifleRConfig(otherStifleRServer, otherStifleRConfig);
    Check(store.LoadStifleRConfig(defaults.Server) == stifleRConfig &&
        store.LoadStifleRConfig(otherStifleRServer) == otherStifleRConfig,
        "Saving another server's StifleR config changed the original.");
    foreach (var invalidStifleRConfig in new[] { "{}", """{"SettingsOptions":{}}""", """{"SettingsOptions":{"LogEventLevel":3}}""" })
    {
        var configRejected = false;
        try { store.SaveStifleRConfig(defaults.Server, invalidStifleRConfig); }
        catch (InvalidDataException) { configRejected = true; }
        Check(configRejected && store.LoadStifleRConfig(defaults.Server) == stifleRConfig,
            "An invalid StifleR config replaced the last saved copy.");
    }
    using (var configLease = File.Open(stifleRConfigPath, FileMode.Open, FileAccess.Read, FileShare.Read))
    {
        var configWriteRejected = false;
        try { store.SaveStifleRConfig(defaults.Server, otherStifleRConfig); }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException) { configWriteRejected = true; }
        Check(configWriteRejected, "A locked saved StifleR config did not report a write failure.");
    }
    Check(store.LoadStifleRConfig(defaults.Server) == stifleRConfig &&
        Directory.GetFiles(Path.GetDirectoryName(stifleRConfigPath)!, "*.tmp").Length == 0,
        "A failed StifleR save damaged the original config or left temporary settings behind.");
    File.WriteAllText(stifleRConfigPath, "{}");
    var corruptConfigRejected = false;
    try { store.LoadStifleRConfig(defaults.Server); }
    catch (InvalidDataException) { corruptConfigRejected = true; }
    Check(corruptConfigRejected, "A corrupt saved StifleR config was silently accepted or discarded.");
    store.SaveStifleRConfig(defaults.Server, stifleRConfig);
    Console.WriteLine("PASS: explicit server-scoped StifleR config persistence, isolation, validation, and failed-write preservation");
    var office = new OfficeSettings
    {
        Name = "Office fixture", XmlPath = @"C:\Office\config.xml", Product = "O365BusinessRetail",
        Visio = "VisioProRetail", Project = "ProjectProRetail", AccessRuntime = true, Architecture = "32",
        Channel = "MonthlyEnterprise", Language = "fr-FR", AdditionalLanguages = "de-DE, en-US",
        ExcludedApps = ["Access", "OneDrive", "Lync"], Company = "Example",
        RemoveMsi = true, ShowUi = false, AcceptEula = false
    };
    var protectedBeforeOfficeSave = store.Load().ProtectedPasscode;
    store.SaveOffice(office);
    var restoredOfficeSettings = store.Load();
    Check(JsonSerializer.Serialize(restoredOfficeSettings.Office) == JsonSerializer.Serialize(office) &&
        restoredOfficeSettings.Server == defaults.Server && restoredOfficeSettings.ProtectedPasscode == protectedBeforeOfficeSave,
        "Saving Office options lost settings or altered the saved passcode.");
    defaults.Office = office;
    Console.WriteLine("PASS: Office settings round trip preserves other settings and encrypted passcodes");
    var variants = new[]
    {
        new OfficeSettings { NameSuffix = "Finance", Architecture = "32", Language = "fr-FR" },
        new OfficeSettings { NameSuffix = "", XmlPath = @"C:\Office\variant2.xml", CreateNewVersion = true },
        new OfficeSettings { NameSuffix = "Engineering", Channel = "MonthlyEnterprise", ExcludedApps = ["Access"] }
    };
    for (var index = 0; index < variants.Length; index++) store.SaveOffice(variants[index], index + 1);
    var profiles = store.Load();
    Check(profiles.SelectedOfficeProfile == 3 &&
        JsonSerializer.Serialize(profiles.Office) == JsonSerializer.Serialize(office) &&
        JsonSerializer.Serialize(profiles.OfficeVariants) == JsonSerializer.Serialize(variants) &&
        profiles.ProtectedPasscode == protectedBeforeOfficeSave &&
        variants[0].ApplicationName(1) == "Microsoft Office 365 Finance" &&
        variants[1].ApplicationName(2) == "Microsoft Office 365 variant 2",
        "Office variants did not save independently or resolve custom/empty suffixes.");
    store.SaveOffice(office);
    Check(store.Load().OfficeVariants[2].Channel == "MonthlyEnterprise" && store.Load().SelectedOfficeProfile == 0,
        "Saving Default lost variants or the selected profile.");
    var profileFile = store.ReadSettingsJson()!;
    foreach (var invalidIndex in new[] { -1, 4 })
    {
        var failed = false;
        try { store.SaveOffice(office, invalidIndex); }
        catch (ArgumentOutOfRangeException) { failed = true; }
        Check(failed && store.ReadSettingsJson() == profileFile, "Invalid profile overwrote saved settings.");
    }
    var legacySettings = System.Text.Json.Nodes.JsonNode.Parse(profileFile)!.AsObject();
    legacySettings.Remove("officeVariants");
    legacySettings.Remove("selectedOfficeProfile");
    store.WriteSettingsJson(legacySettings.ToJsonString());
    Check(store.Load().Office.Architecture == "32" && store.Load().OfficeVariants.Count == 3 &&
        store.Load().SelectedOfficeProfile == 0, "Legacy Office selections did not become Default.");
    store.WriteSettingsJson(profileFile);
    Console.WriteLine("PASS: independent Office profiles, suffix defaults, selection persistence, and legacy compatibility");
    var legacyApplicationSettings = System.Text.Json.Nodes.JsonNode.Parse(store.ReadSettingsJson()!)!.AsObject();
    legacyApplicationSettings["applications"] = JsonSerializer.SerializeToNode(new
    {
        jiffshot = new ApplicationSettings { Selected = true, CreateNewVersion = true, ItemTags = "Old selection" }
    }, CompanionJson.Options);
    store.WriteSettingsJson(legacyApplicationSettings.ToJsonString());
    var taggedOffice = store.Load().Office;
    taggedOffice.ItemTags = "Office item";
    taggedOffice.VersionTags = "Office version";
    store.SaveOffice(taggedOffice);
    Check(!store.ReadSettingsJson()!.Contains("\"applications\"") &&
        store.Load().Office.VersionTags == "Office version" &&
        store.Load().ProtectedPasscode == protectedBeforeOfficeSave &&
        JsonSerializer.Serialize(store.Load().OfficeVariants) == JsonSerializer.Serialize(profiles.OfficeVariants),
        "Legacy application state was retained or saving Office settings lost other saved preferences.");
    Console.WriteLine("PASS: legacy application selections are discarded while Office profiles and saved credentials are preserved");

    // PowerShell's SecureString format is used to verify passcode interoperability with the worker.
    var exportedSettings = Path.Combine(root, "exported-settings.json");
    File.WriteAllText(exportedSettings, store.ReadSettingsJson());
    var legacyDecoded = await PowerShellAsync(
        "$s = Get-Content -LiteralPath $env:COMPANION_TEST_SETTINGS -Raw | ConvertFrom-Json; " +
        "$secure = ConvertTo-SecureString $s.protectedPasscode; [Net.NetworkCredential]::new('', $secure).Password",
        exportedSettings);
    Check(legacyDecoded.Trim() == passcode, "PowerShell could not decrypt the native saved passcode.");
    var legacyCipher = await PowerShellAsync(
        "$value = [Console]::In.ReadLine(); ConvertTo-SecureString -String $value -AsPlainText -Force | ConvertFrom-SecureString",
        exportedSettings, passcode);
    defaults.ProtectedPasscode = legacyCipher.Trim();
    store.WriteSettingsJson(JsonSerializer.Serialize(defaults, CompanionJson.Options));
    Check(store.RestorePasscode(store.Load()) == passcode, "Native code could not decrypt the PowerShell saved passcode.");
    defaults.SavePasscode = false;
    store.Save(defaults, passcode);
    Check(store.Load().ProtectedPasscode == "", "Opt-out did not remove the encrypted passcode.");
    var saved = store.ReadSettingsJson();
    defaults.DownloadPath = "relative-path";
    var rejected = false;
    try { store.Save(defaults, passcode); }
    catch (InvalidDataException) { rejected = true; }
    Check(rejected && store.ReadSettingsJson() == saved, "Invalid input overwrote valid settings.");
    defaults.DownloadPath = Path.Combine(root, "downloads");
    defaults.BackupPath = Path.Combine(root, "custom-backups");
    store.Save(defaults, passcode);
    Check(store.Load().BackupPath == defaults.BackupPath, "The selected backup folder did not persist.");
    saved = store.ReadSettingsJson();
    defaults.BackupPath = "relative-backups";
    rejected = false;
    try { store.Save(defaults, passcode); }
    catch (InvalidDataException) { rejected = true; }
    Check(rejected && store.ReadSettingsJson() == saved, "A relative backup folder overwrote saved settings.");
    defaults.BackupPath = Path.Combine(root, "custom-backups");
    defaults.SavePasscode = true;
    defaults.ProtectedPasscode = "invalid-cipher";
    rejected = false;
    try { store.RestorePasscode(defaults); }
    catch (Exception exception) when (exception is FormatException or CryptographicException) { rejected = true; }
    Check(rejected, "Invalid ciphertext was silently accepted.");
    Console.WriteLine("PASS: default-off settings, DPAPI compatibility in both directions, opt-out removal, and invalid settings protection");

    var profileData = Path.Combine(root, "profile-data");
    var profileStore = new SettingsStore(profileData, RegistryHive.CurrentUser, settingsKeyRoot + @"\profiles");
    var settingsFile = Path.Combine(profileData, "settings.json");
    File.WriteAllText(settingsFile, "{ not json");
    var multiServer = profileStore.Load();
    Check(profileStore.ReadSettingsJson() is null && multiServer.Server.Length == 0 && File.Exists(settingsFile),
        "Settings outside the registry were read or modified.");
    File.Delete(settingsFile);
    multiServer.Server = "https://first.example.test:7281";
    multiServer.DashboardUrl = "https://first.example.test:9000";
    multiServer.DownloadPath = Path.Combine(root, "profile-downloads");
    multiServer.OfficePath = Path.Combine(root, "profile-office");
    multiServer.ModulePath = Path.Combine(root, "profile-modules");
    multiServer.SavePasscode = true;
    multiServer.AutoConnect = true;
    profileStore.Save(multiServer, passcode);
    multiServer = profileStore.Load();
    Console.WriteLine("PASS: settings load only from the registry; unrecognized files in the data folder are ignored");
    var firstProfileId = multiServer.DefaultServerProfileId;
    multiServer.ServerProfiles[0].SourceRepo = Path.Combine(root, "server-one-repo");
    Check(multiServer.ServerProfiles.Count == 1 && multiServer.ServerProfiles[0].ProtectedPasscode.Length > 0,
        "The first server profile did not save its protected passcode.");
    SettingsStore.SelectServerProfile(multiServer, firstProfileId);
    Check(profileStore.RestorePasscode(multiServer) == passcode && multiServer.AutoConnect,
        "The default profile lost its credentials or auto-connect preference.");
    var secondProfile = new ServerProfile
    {
        Name = "Lab", Server = "https://second.example.test:7281", DashboardUrl = "https://second.example.test:9000",
        SourceRepo = Path.Combine(root, "server-two-repo")
    };
    multiServer.ServerProfiles.Add(secondProfile);
    SettingsStore.SelectServerProfile(multiServer, secondProfile.Id);
    Check(profileStore.RestorePasscode(multiServer) == "" && !multiServer.AutoConnect && !multiServer.SavePasscode,
        "A newly selected server inherited another server's credentials or auto-connect preference.");
    multiServer.SavePasscode = true;
    profileStore.Save(multiServer, "second-fixture-passcode");
    multiServer.DefaultServerProfileId = secondProfile.Id;
    SettingsStore.SelectServerProfile(multiServer, firstProfileId);
    Check(profileStore.RestorePasscode(multiServer) == passcode && multiServer.Server == "https://first.example.test:7281" &&
        multiServer.DashboardUrl == "https://first.example.test:9000" && multiServer.AutoConnect,
        "Switching back did not restore the first server's independent connection settings.");
    Check(profileStore.RestorePasscode(secondProfile) == "second-fixture-passcode" &&
        profileStore.RestorePasscode(multiServer) == passcode && multiServer.SelectedServerProfileId == firstProfileId,
        "Reading the destination profile's saved passcode changed or inherited the active source profile.");
    profileStore.Save(multiServer, passcode);
    profileStore.SaveOffice(new OfficeSettings { Company = "Shared office settings" });
    multiServer = profileStore.Load();
    Check(multiServer.ServerProfiles.Single(profile => profile.Id == firstProfileId).SourceRepo == Path.Combine(root, "server-one-repo") &&
        multiServer.ServerProfiles.Single(profile => profile.Id == secondProfile.Id).SourceRepo == secondProfile.SourceRepo,
        "Independent SourceRepo paths did not survive saving and switching profiles.");
    SettingsStore.SelectServerProfile(multiServer, multiServer.DefaultServerProfileId);
    Check(multiServer.SelectedServerProfileId == secondProfile.Id &&
        profileStore.RestorePasscode(multiServer) == "second-fixture-passcode" && !multiServer.AutoConnect &&
        multiServer.DashboardUrl == secondProfile.DashboardUrl &&
        multiServer.Office.Company == "Shared office settings",
        "The default server, independent credentials, or shared Office preferences did not survive reloading.");
    multiServer.SavePasscode = false;
    profileStore.Save(multiServer, "second-fixture-passcode");
    Check(multiServer.ServerProfiles.Single(profile => profile.Id == secondProfile.Id).ProtectedPasscode == "" &&
        multiServer.ServerProfiles.Single(profile => profile.Id == firstProfileId).ProtectedPasscode.Length > 0,
        "Opting out of saving one server's passcode altered the other server's passcode.");
    var profileJson = profileStore.ReadSettingsJson()!;
    Check(!profileJson.Contains("second-fixture-passcode") && !profileJson.Contains(passcode),
        "Server profiles leaked a plaintext passcode.");
    var activeProfile = multiServer.ServerProfiles.Single(profile => profile.Id == multiServer.SelectedServerProfileId);
    var validSourceRepo = activeProfile.SourceRepo;
    activeProfile.SourceRepo = "relative-source-repo";
    rejected = false;
    try { profileStore.Save(multiServer, ""); }
    catch (InvalidDataException) { rejected = true; }
    Check(rejected && profileStore.ReadSettingsJson() == profileJson,
        "A relative SourceRepo overwrote saved settings.");
    activeProfile.SourceRepo = validSourceRepo;
    rejected = false;
    try { SettingsStore.SelectServerProfile(multiServer, "missing-profile"); }
    catch (InvalidDataException) { rejected = true; }
    Check(rejected && multiServer.SelectedServerProfileId == secondProfile.Id,
        "An invalid server selection changed the active profile.");
    Console.WriteLine("PASS: independent encrypted passcodes, default selection, opt-out isolation, and shared preferences");

    var savedProfiles = JsonSerializer.Serialize(profileStore.Load().ServerProfiles, CompanionJson.Options);
    var savedDefaultId = multiServer.DefaultServerProfileId;
    multiServer.Server = "https://draft.example.test:7281";
    multiServer.DashboardUrl = "https://draft.example.test:9000";
    multiServer.Theme = "Light";
    multiServer.SavePasscode = true;
    multiServer.DefaultServerProfileId = firstProfileId;
    profileStore.UpdateDraft(multiServer, "draft-fixture-passcode");
    Check(profileStore.ReadSettingsJson() == profileJson &&
        profileStore.RestorePasscode(multiServer) == "draft-fixture-passcode",
        "Updating an in-memory profile draft wrote settings to disk or lost its passcode.");
    profileStore.SaveOffice(new OfficeSettings { Company = "Office-only update" }, 2);
    var officeOnlySettings = profileStore.Load();
    Check(JsonSerializer.Serialize(officeOnlySettings.ServerProfiles, CompanionJson.Options) == savedProfiles &&
        officeOnlySettings.DefaultServerProfileId == savedDefaultId && officeOnlySettings.Theme != "Light" &&
        officeOnlySettings.OfficeVariants[1].Company == "Office-only update",
        "Office auto-save committed an unsaved server/default/theme draft.");
    profileStore.Save(multiServer, "draft-fixture-passcode");
    var explicitlySavedSettings = profileStore.Load();
    Check(explicitlySavedSettings.Server == multiServer.Server &&
        explicitlySavedSettings.DefaultServerProfileId == firstProfileId && explicitlySavedSettings.Theme == "Light" &&
        profileStore.RestorePasscode(explicitlySavedSettings) == "draft-fixture-passcode" &&
        !profileStore.ReadSettingsJson()!.Contains("draft-fixture-passcode"),
        "An explicit save did not persist the draft with an encrypted passcode.");
    Console.WriteLine("PASS: connection drafts remain in memory until explicit save, and Office auto-save does not commit them");

    var originalTestKey = Environment.GetEnvironmentVariable(SettingsStore.TestKeyVariable);
    try
    {
        foreach (var invalidKey in new[] { @"Software\Microsoft\Windows", SettingsStore.TestKeyPrefix })
        {
            Environment.SetEnvironmentVariable(SettingsStore.TestKeyVariable, invalidKey);
            rejected = false;
            try { SettingsStore.ForApplication(Path.Combine(root, "data")); }
            catch (InvalidDataException) { rejected = true; }
            Check(rejected, $"The test settings key override accepted {invalidKey}.");
        }
        Environment.SetEnvironmentVariable(SettingsStore.TestKeyVariable, settingsKeyRoot + @"\main");
        Check(SettingsStore.ForApplication(Path.Combine(root, "data")).SettingsLocation == $@"HKCU\{settingsKeyRoot}\main",
            "A valid test settings key was not used.");
        Environment.SetEnvironmentVariable(SettingsStore.TestKeyVariable, null);
        Check(SettingsStore.ForApplication(Path.Combine(root, "data")).SettingsLocation == $@"HKLM\{SettingsStore.MachineKeyPath}",
            "The app does not default to the machine settings key.");
    }
    finally { Environment.SetEnvironmentVariable(SettingsStore.TestKeyVariable, originalTestKey); }
    Console.WriteLine("PASS: settings default to HKLM and the test override is limited to its HKCU test key");

    if (!DataRootProtection.IsElevated) Console.WriteLine("SKIP: data folder and HKLM settings lockdown tests need an elevated session");
    else
    {
        var usersSid = new SecurityIdentifier(WellKnownSidType.BuiltinUsersSid, null);
        var administratorsSid = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
        const FileSystemRights writeRights = FileSystemRights.WriteData | FileSystemRights.AppendData | FileSystemRights.Delete |
            FileSystemRights.WriteAttributes | FileSystemRights.ChangePermissions | FileSystemRights.TakeOwnership;
        bool UsersCanWrite(FileSystemSecurity security) => security.GetAccessRules(true, true, typeof(SecurityIdentifier))
            .Cast<FileSystemAccessRule>().Any(rule => rule.IdentityReference == usersSid &&
                rule.AccessControlType == AccessControlType.Allow && (rule.FileSystemRights & writeRights) != 0);
        // Recreates the inherited Users write access that earlier versions got from C:\ProgramData.
        DirectoryInfo LegacyFolder(string name)
        {
            var folder = Directory.CreateDirectory(Path.Combine(root, name));
            var security = folder.GetAccessControl();
            security.AddAccessRule(new FileSystemAccessRule(usersSid, FileSystemRights.Modify,
                InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
            folder.SetAccessControl(security);
            Directory.CreateDirectory(Path.Combine(folder.FullName, "Downloads"));
            File.WriteAllText(Path.Combine(folder.FullName, "Downloads", "fixture.txt"), "fixture");
            return folder;
        }
        void RequireRefused(DirectoryInfo folder, string expected, string message)
        {
            var refusal = "";
            try { DataRootProtection.Secure(folder.FullName); }
            catch (CompanionSecurityException exception) { refusal = exception.Message; }
            Check(refusal.Contains(expected) && !new DirectoryInfo(folder.FullName).GetAccessControl().AreAccessRulesProtected &&
                UsersCanWrite(new FileInfo(Path.Combine(folder.FullName, "Downloads", "fixture.txt")).GetAccessControl()), message);
        }

        var freshRoot = new DirectoryInfo(Path.Combine(root, "secure-new", "DeployRCompanion"));
        DataRootProtection.Secure(freshRoot.FullName);
        var freshSecurity = freshRoot.GetAccessControl();
        Check(freshSecurity.AreAccessRulesProtected && freshSecurity.GetOwner(typeof(SecurityIdentifier)) == administratorsSid &&
            !UsersCanWrite(freshSecurity) && freshSecurity.GetAccessRules(true, true, typeof(SecurityIdentifier))
                .Cast<FileSystemAccessRule>().Any(rule => rule.IdentityReference == usersSid && rule.FileSystemRights.HasFlag(FileSystemRights.ReadAndExecute)),
            "A new data folder was not created locked with read-only access for Users.");

        var legacyRoot = LegacyFolder("secure-existing");
        var legacyFile = new FileInfo(Path.Combine(legacyRoot.FullName, "Downloads", "fixture.txt"));
        Check(UsersCanWrite(legacyFile.GetAccessControl()), "The legacy fixture did not grant Users write access.");
        DataRootProtection.Secure(legacyRoot.FullName);
        Check(new DirectoryInfo(legacyRoot.FullName).GetAccessControl().AreAccessRulesProtected &&
            !UsersCanWrite(new FileInfo(legacyFile.FullName).GetAccessControl()) && File.ReadAllText(legacyFile.FullName) == "fixture",
            "An existing data folder and its contents were not locked in place.");
        DataRootProtection.Secure(legacyRoot.FullName);

        var linkRoot = LegacyFolder("secure-link");
        Directory.CreateSymbolicLink(Path.Combine(linkRoot.FullName, "Downloads", "elsewhere"), Path.Combine(root, "secure-new"));
        RequireRefused(linkRoot, "is a link", "A data folder containing a link was locked or not reported.");

        var hardRoot = LegacyFolder("secure-hard");
        File.WriteAllText(Path.Combine(root, "outside.txt"), "outside");
        await RunProcessAsync("cmd.exe", "/d", "/c", "mklink", "/H", Path.Combine(hardRoot.FullName, "linked.txt"), Path.Combine(root, "outside.txt"));
        RequireRefused(hardRoot, "hard link", "A data folder containing a hard link was locked or not reported.");

        var broadRoot = LegacyFolder("secure-broad");
        var plantedFile = new FileInfo(Path.Combine(broadRoot.FullName, "Downloads", "planted.ps1"));
        File.WriteAllText(plantedFile.FullName, "# fixture");
        var plantedSecurity = plantedFile.GetAccessControl();
        plantedSecurity.SetAccessRuleProtection(true, true);
        plantedSecurity.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(WellKnownSidType.WorldSid, null),
            FileSystemRights.Modify, AccessControlType.Allow));
        plantedFile.SetAccessControl(plantedSecurity);
        RequireRefused(broadRoot, "lets ordinary users change it", "A file writable by Everyone was locked in place or not reported.");

        var rootLink = Path.Combine(root, "secure-root-link");
        Directory.CreateSymbolicLink(rootLink, legacyRoot.FullName);
        rejected = false;
        try { DataRootProtection.Secure(rootLink); }
        catch (CompanionSecurityException) { rejected = true; }
        Check(rejected, "A data folder that is itself a link was accepted.");
        Console.WriteLine("PASS: data folder lockdown creates locked folders, migrates safe trees, and refuses links, hard links and user-writable files");

        var machineKeyPath = $@"SOFTWARE\2Pint Community\DeployRCompanionTests\{Guid.NewGuid():N}";
        try
        {
            var machineStore = new SettingsStore(Path.Combine(root, "data"), RegistryHive.LocalMachine, machineKeyPath);
            machineStore.WriteSettingsJson(store.ReadSettingsJson()!);
            using (var machineKey = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64).OpenSubKey(machineKeyPath,
                RegistryKeyPermissionCheck.ReadWriteSubTree, RegistryRights.ReadKey | RegistryRights.ChangePermissions)!)
            {
                var keySecurity = machineKey.GetAccessControl();
                var keyRules = keySecurity.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<RegistryAccessRule>().ToArray();
                Check(keySecurity.AreAccessRulesProtected && keySecurity.GetOwner(typeof(SecurityIdentifier)) == administratorsSid &&
                    keyRules.Length == 2 && keyRules.All(rule => rule.IdentityReference.Value is "S-1-5-18" or "S-1-5-32-544") &&
                    machineStore.Load().Server == store.Load().Server,
                    "Machine settings were not saved to a key that only SYSTEM and Administrators can access.");
                keySecurity.AddAccessRule(new RegistryAccessRule(usersSid, RegistryRights.SetValue, AccessControlType.Allow));
                machineKey.SetAccessControl(keySecurity);
            }
            rejected = false;
            try { machineStore.Load(); }
            catch (CompanionSecurityException) { rejected = true; }
            Check(rejected, "Machine settings that Users can change were loaded.");
        }
        finally
        {
            using var machineHive = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64);
            machineHive.DeleteSubKeyTree(machineKeyPath, throwOnMissingSubKey: false);
            DeleteEmptyKey(machineHive, @"SOFTWARE\2Pint Community\DeployRCompanionTests");
            DeleteEmptyKey(machineHive, @"SOFTWARE\2Pint Community");
        }
        Console.WriteLine("PASS: machine settings key is locked to SYSTEM and Administrators, and a user-writable key is refused");
    }

    var moduleDirectory = Path.GetDirectoryName(defaults.ModulePath)!;
    Directory.CreateDirectory(moduleDirectory);
    File.WriteAllText(defaults.ModulePath, "@{ ModuleVersion = '9.8.7'; RootModule = 'DeployR.Utility.psm1' }");
    File.WriteAllText(Path.Combine(moduleDirectory, "DeployR.Utility.psm1"), """
        $script:authenticated = $false
        function Connect-DeployR {
            [CmdletBinding()] param($Url, $Passcode)
            if ($Url -eq 'https://exit.test:7281') { [Environment]::Exit(7) }
            if ($Url -eq 'https://waiting.test:7281') {
                Set-Content -LiteralPath "$env:COMPANION_NATIVE_TEST_LOG.waiting" -Value 'waiting'
                Start-Sleep -Seconds 120
            }
            if ($Url -ne 'https://example.test:7281' -or $Passcode -ne 'fixture-native-passcode') { throw 'Fixture authentication rejected.' }
            Add-Content -LiteralPath $env:COMPANION_NATIVE_TEST_LOG -Value 'connect'
            $script:authenticated = $true
        }
        function Get-DeployRMetadata {
            [CmdletBinding()] param($Type)
            if (-not $script:authenticated) { throw 'Authentication was lost.' }
            if (Test-Path -LiteralPath "$env:COMPANION_NATIVE_TEST_LOG.expired") { throw 'Fixture session expired.' }
        }
        """);
    var pwsh = Environment.GetEnvironmentVariable("PATH")!.Split(Path.PathSeparator)
        .Select(path => Path.Combine(path, "pwsh.exe")).First(File.Exists);
    var clientAssembly = Path.Combine(root, "TwoPint.DeployR.ClientEngine.dll");
    File.Copy(pwsh, clientAssembly);
    var version = FileVersionInfo.GetVersionInfo(clientAssembly);
    var expectedClient = $"{version.FileMajorPart}.{version.FileMinorPart}.{version.FileBuildPart}.{version.FilePrivatePart}";
    var workerPath = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, @"..\..\..\..\..\CompanionWorker.ps1"));
    using var worker = new WorkerSession(workerPath, store.DataRoot);
    var progress = new Progress<string>(_ => { });
    var info = await worker.RunAsync("ClientInfo", new { defaults.ModulePath }, "", true, progress, CancellationToken.None);
    Check(info.Completion.Success && info.Result!["clientVersion"]!.GetValue<string>() == expectedClient &&
        info.Result["moduleVersion"]!.GetValue<string>() == "9.8.7", "Native client version was not read from the assembly file.");
    var remoteProductCheck = await worker.RunAsync("ProductStatus",
        new { server = "https://not-this-machine.invalid:7281", includePreview = false },
        "", true, progress, CancellationToken.None);
    Check(!remoteProductCheck.Completion.Success &&
        remoteProductCheck.Completion.ErrorMessage?.Contains("only on the selected DeployR server", StringComparison.Ordinal) == true,
        "The real worker protocol did not enforce local-server-only product checks.");
    var request = new { defaults.Server, defaults.ModulePath };
    var first = await worker.RunAsync("Connect", request, passcode, true, progress, CancellationToken.None);
    var second = await worker.RunAsync("Connect", request, "", false, progress, CancellationToken.None);
    Check(first.Completion.Success && second.Completion.Success && File.ReadAllLines(log).Length == 1, "The native bridge did not reuse the authenticated process.");
    foreach (var file in Directory.EnumerateFiles(Path.Combine(store.DataRoot, "Runs"), "*", SearchOption.AllDirectories))
        Check(!File.ReadAllText(file).Contains(passcode), "The bridge persisted a plaintext passcode in operation files.");
    File.WriteAllText(log + ".expired", "");
    var expired = await worker.RunAsync("Connect", request, "", false, progress, CancellationToken.None);
    Check(!expired.Completion.Success && expired.Completion.Connection is null && File.ReadAllLines(log).Length == 1, "An expired session silently reauthenticated.");
    File.Delete(log + ".expired");
    var reconnected = await worker.RunAsync("Connect", request, passcode, false, progress, CancellationToken.None);
    Check(reconnected.Completion.Success && File.ReadAllLines(log).Length == 2, "Explicit reconnection did not recover.");
    Console.WriteLine("PASS: real worker pipe protocol, local file versions, authentication reuse, secret-free operation files, and expired-session recovery");

    using var cancellation = new CancellationTokenSource();
    var pending = worker.RunAsync("Connect", new { server = "https://waiting.test:7281", defaults.ModulePath },
        "", false, progress, cancellation.Token);
    for (var i = 0; i < 100 && !File.Exists(log + ".waiting"); i++) await Task.Delay(100);
    Check(File.Exists(log + ".waiting"), "The simulated sign-in did not start.");
    cancellation.Cancel();
    rejected = false;
    try { await pending; }
    catch (OperationCanceledException) { rejected = true; }
    worker.Stop();
    Check(rejected, "Pending sign-in could not be cancelled.");
    var recovered = await worker.RunAsync("Connect", request, passcode, false, progress, CancellationToken.None);
    Check(recovered.Completion.Success, "Cancelled workers could not reconnect.");
    rejected = false;
    try
    {
        await worker.RunAsync("Connect", new { server = "https://exit.test:7281", defaults.ModulePath },
            "", false, progress, CancellationToken.None);
    }
    catch (WorkerUnavailableException) { rejected = true; }
    Check(rejected, "An unexpected worker exit was reported as success.");
    recovered = await worker.RunAsync("Connect", request, passcode, false, progress, CancellationToken.None);
    Check(recovered.Completion.Success, "An exited worker could not be replaced.");
    Console.WriteLine("PASS: cancellation during sign-in, explicit reconnect, worker-exit detection and recovery");

    var traceLog = Path.Combine(root, "commands-test.log");
    await File.WriteAllTextAsync(traceLog,
        "{\"kind\":\"Command\",\"text\":\"Connect-DeployR -Url 'https://dr.test:7281' -Passcode (Read-Host 'DeployR passcode' -MaskInput)\",\"why\":\"Sign in\",\"time\":\"2026-12-16T10:00:00Z\"}\n" +
        "{\"kind\":\"Command\",\"text\":\"Get-DeployRMetadata -Type Content\",\"why\":\"\",\"time\":\"2026-12-16T10:00:01Z\"}\n" +
        "not json\n{\"kind\":\"Note\",\"text\":\"SQLite backup has no cmdlet\",\"why\":\"\",\"time\":\"2026-12-16T10:00:02Z\"}\n" +
        "{\"kind\":\"Command\",\"text\":\"partial");
    var traceReader = new CommandTraceReader(traceLog, "Test");
    var firstRead = traceReader.ReadNew();
    Check(firstRead.Count == 3 && firstRead[0].Why == "Sign in" && firstRead[2].Kind == "Note",
        "The trace reader did not return the complete lines only, skipping malformed ones.");
    await File.AppendAllTextAsync(traceLog, "\",\"why\":\"\",\"time\":\"2026-12-16T10:00:03Z\"}\n");
    var secondRead = traceReader.ReadNew();
    Check(secondRead.Count == 1 && secondRead[0].Text == "partial" && traceReader.ReadNew().Count == 0,
        "The trace reader did not finish a partially written line exactly once.");
    var generated = CommandTraceScript.Build([.. firstRead, .. secondRead,
        new CommandTraceEntry(DateTimeOffset.Now, "Command", firstRead[0].Text, "", "Test"),
        new CommandTraceEntry(DateTimeOffset.Now, "Result", "Completed.", "", "Test")], false, new DateTime(2026, 12, 16));
    Check(generated.Contains(".SYNOPSIS") && generated.Contains("Created: 2026-12-16") &&
        generated.Contains("-Passcode (Read-Host 'DeployR passcode' -MaskInput)") &&
        generated.IndexOf("Connect-DeployR", StringComparison.Ordinal) == generated.LastIndexOf("Connect-DeployR", StringComparison.Ordinal) &&
        generated.Contains("# Sign in") && generated.Contains("# SQLite backup has no cmdlet") && generated.Contains("# Result: Completed."),
        "The generated console script was missing its help, passcode prompt, de-duplicated sign-in or comments.");
    var commandsOnly = CommandTraceScript.Build(firstRead, true, new DateTime(2026, 12, 16));
    Check(!commandsOnly.Contains("SQLite backup") && !commandsOnly.Contains("# Sign in") && !commandsOnly.Contains("# ---- Test") &&
        commandsOnly.Contains(firstRead[0].Text) && commandsOnly.Contains("Get-DeployRMetadata -Type Content"),
        "The commands-only script kept operation comments or dropped commands.");
    Console.WriteLine("PASS: PowerShell console trace parsing, partial lines and script generation");

    CommandTraceEntry HubEntry(int number) => new(DateTimeOffset.Now, "Command", $"Get-Item {number}", "", "Hub");
    CommandTraceHub.Clear();
    var hubStart = CommandTraceHub.ReadFrom(0);
    CommandTraceHub.Publish([HubEntry(1), HubEntry(2)]);
    var hubShown = CommandTraceHub.ReadFrom(hubStart.Next);
    CommandTraceHub.Publish([HubEntry(3)]);
    var hubAppended = CommandTraceHub.ReadFrom(hubShown.Next);
    Check(hubShown.Entries.Count == 2 && hubAppended.First == hubShown.First && hubAppended.Entries.Count == 1 &&
        hubAppended.Entries[0].Text == "Get-Item 3" && hubAppended.Next == hubShown.Next + 1,
        "The console hub did not return only the entries published since the last read.");
    CommandTraceHub.Publish(Enumerable.Range(4, 3000).Select(HubEntry));
    var hubKept = CommandTraceHub.ReadFrom(0);
    Check(hubKept.First > hubAppended.First && hubKept.Entries.Count <= 3000 && hubKept.Entries[^1].Text == "Get-Item 3003" &&
        hubKept.Next - hubKept.First == hubKept.Entries.Count && CommandTraceHub.ReadFrom(hubAppended.Next).First == hubKept.First,
        "Trimming did not keep the newest console entries or signal that older entries were removed.");
    CommandTraceHub.Clear();
    var hubCleared = CommandTraceHub.ReadFrom(hubKept.Next);
    Check(hubCleared.First == hubKept.Next && hubCleared.Entries.Count == 0 && CommandTraceHub.Count == 0,
        "Clearing the console hub did not signal that every shown entry was removed.");
    Console.WriteLine("PASS: console hub returns only new entries and signals trims and clears");

    static string ReleaseJson(string tag, string page, string? asset = null, string? assetUrl = null, bool draft = false, bool preview = false) =>
        JsonSerializer.Serialize(new
        {
            tag_name = tag, html_url = page, draft, prerelease = preview,
            assets = asset is null ? Array.Empty<object>() : new object[] { new { name = asset, browser_download_url = assetUrl } }
        });
    static bool RejectsRelease(string json)
    {
        try { CompanionUpdate.ReadRelease(json); return false; }
        catch (InvalidDataException) { return true; }
    }
    static bool RejectsTag(string tag)
    {
        try { CompanionUpdate.ParseTag(tag); return false; }
        catch (InvalidDataException) { return true; }
    }
    const string releasePage = "https://github.com/gwblok/DeployRCompanion/releases/tag/v1.0.2701.0810";
    const string releaseAsset = "https://github.com/gwblok/DeployRCompanion/releases/download/v1.0.2701.0810/DeployRCompanion-1.0.2701.0810-win-x64.zip";
    var latestRelease = CompanionUpdate.ReadRelease(ReleaseJson("v1.0.2701.0810", releasePage, "DeployRCompanion-1.0.2701.0810-win-x64.zip", releaseAsset));
    Check(latestRelease.Version == new Version(1, 0, 2701, 810) && latestRelease.DisplayVersion == "1.0.2701.0810" &&
        latestRelease.ReleasePage.AbsoluteUri == releasePage && latestRelease.Download?.AbsoluteUri == releaseAsset,
        "A valid GitHub release was not read with its version, page and ZIP link.");
    Check(CompanionUpdate.IsNewer(latestRelease, new Version(1, 0, 2612, 1709)) && !CompanionUpdate.IsNewer(latestRelease, new Version(1, 0, 2701, 810)) &&
        !CompanionUpdate.IsNewer(latestRelease, new Version(1, 0, 2701, 811)), "Release versions did not compare by build date and hour.");
    Check(CompanionUpdate.ReadRelease(ReleaseJson("1.0.2701.0810", releasePage, "Other.zip", releaseAsset)).Download is null &&
        CompanionUpdate.ReadRelease(ReleaseJson("v1.0.2701.0810", releasePage)).Download is null,
        "A release without the expected portable ZIP still offered a download link.");
    Check(RejectsRelease(ReleaseJson("v1.0.2701.0810", releasePage, draft: true)) &&
        RejectsRelease(ReleaseJson("v1.0.2701.0810", releasePage, preview: true)),
        "A draft or preview release was offered as an update.");
    Check(RejectsRelease(ReleaseJson("v1.0.2701.0810", "https://example.com/gwblok/DeployRCompanion/releases/tag/x")) &&
        RejectsRelease(ReleaseJson("v1.0.2701.0810", "https://github.com/someone/DeployRCompanion/releases/tag/x")) &&
        RejectsRelease(ReleaseJson("v1.0.2701.0810", "http://github.com/gwblok/DeployRCompanion/releases/tag/x")) &&
        RejectsRelease(ReleaseJson("v1.0.2701.0810", "https://user@github.com/gwblok/DeployRCompanion/releases/tag/x")) &&
        RejectsRelease(ReleaseJson("v1.0.2701.0810", releasePage, "DeployRCompanion-1.0.2701.0810-win-x64.zip",
            "https://github.com/gwblok/DeployRCompanion/archive/main.zip")) &&
        RejectsRelease("{\"tag_name\":\"v1.0.2701.0810\"}") && RejectsRelease("not json"),
        "A release link outside this repository's GitHub release pages, or malformed release data, was accepted.");
    Check(CompanionUpdate.ParseTag("V1.2") == new Version(1, 2, 0, 0) && RejectsTag("latest") && RejectsTag("v1") &&
        RejectsTag("v1.0.2701.0810-beta") && RejectsTag("v1.0.2701.0810.1") && RejectsTag("v99999999999.0"),
        "Release tags that are not plain version numbers were accepted.");
    Check(CompanionUpdate.BuildTime(new Version(1, 0, 2701, 810)) == new DateTime(2027, 1, 8, 10, 0, 0) &&
        CompanionUpdate.BuildTime(new Version(1, 0, 0, 0)) is null && CompanionUpdate.BuildTime(new Version(1, 0, 2613, 101)) is null &&
        CompanionUpdate.BuildTime(new Version(1, 0, 2602, 3001)) is null && CompanionUpdate.BuildTime(new Version(1, 0, 2612, 1724)) is null,
        "The 1.0.YYMM.DDHH build stamp was not decoded, or an invalid stamp was accepted.");
    Version bundledRunner = new(1, 0, 2701, 810);
    Check(CompanionUpdate.RunnerWarning(new Version(1, 0, 2612, 1709), null) is null &&
        CompanionUpdate.RunnerWarning(null, new Version(1, 0, 0, 0)) is null &&
        CompanionUpdate.RunnerWarning(bundledRunner, bundledRunner) is null &&
        CompanionUpdate.RunnerWarning(new Version(1, 0, 2702, 100), bundledRunner) is null,
        "A runner warning was shown without a newer bundled runner.");
    Check(CompanionUpdate.RunnerWarning(null, bundledRunner)?.Contains("missing", StringComparison.Ordinal) == true &&
        CompanionUpdate.RunnerWarning(new Version(1, 0, 2612, 1709), bundledRunner)?.Contains("1.0.2612.1709", StringComparison.Ordinal) == true,
        "A missing or older installed runner was not reported.");
    var versionProbe = Path.Combine(root, "not-a-runner.exe");
    Check(CompanionUpdate.ReadFileVersion(versionProbe) is null && CompanionUpdate.ReadFileVersion("relative\\runner.exe") is null &&
        CompanionUpdate.ReadFileVersion(Environment.ProcessPath!) is not null,
        "Runner file versions were not read, or a missing or relative path returned a version.");
    Console.WriteLine("PASS: Companion release parsing, link validation, version comparison and runner warnings");
}
finally
{
    Environment.SetEnvironmentVariable("COMPANION_NATIVE_TEST_LOG", oldLog);
    Directory.Delete(root, recursive: true);
    Registry.CurrentUser.DeleteSubKeyTree(settingsKeyRoot, throwOnMissingSubKey: false);
    DeleteEmptyKey(Registry.CurrentUser, @"Software\2Pint Community\DeployRCompanionTests");
    DeleteEmptyKey(Registry.CurrentUser, @"Software\2Pint Community");
}

static void Check(bool condition, string message)
{
    if (!condition) throw new InvalidOperationException(message);
}

static void DeleteEmptyKey(RegistryKey hive, string path)
{
    using (var key = hive.OpenSubKey(path))
        if (key is null || key.SubKeyCount > 0 || key.ValueCount > 0) return;
    hive.DeleteSubKey(path, throwOnMissingSubKey: false);
}

static async Task RunProcessAsync(string fileName, params string[] arguments)
{
    var info = new ProcessStartInfo(fileName) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
    foreach (var argument in arguments) info.ArgumentList.Add(argument);
    using var process = Process.Start(info) ?? throw new IOException($"Could not start {fileName}.");
    var error = process.StandardError.ReadToEndAsync();
    await process.StandardOutput.ReadToEndAsync();
    await process.WaitForExitAsync();
    if (process.ExitCode != 0) throw new IOException($"{fileName} failed: {await error}");
}

static async Task<string> PowerShellAsync(string script, string settingsPath, string input = "")
{
    var info = new ProcessStartInfo("pwsh.exe")
    {
        UseShellExecute = false, CreateNoWindow = true,
        RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true
    };
    info.Environment["COMPANION_TEST_SETTINGS"] = settingsPath;
    foreach (var argument in new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script }) info.ArgumentList.Add(argument);
    using var process = Process.Start(info) ?? throw new IOException("Could not start the test PowerShell process.");
    var output = process.StandardOutput.ReadToEndAsync();
    var error = process.StandardError.ReadToEndAsync();
    await process.StandardInput.WriteLineAsync(input);
    process.StandardInput.Close();
    await process.WaitForExitAsync();
    if (process.ExitCode != 0) throw new IOException(await error);
    return await output;
}

sealed class FixtureDownloadHandler(byte[] bytes, string? contentDisposition = null,
    DateTimeOffset? lastModified = null, string? etag = null) : HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var response = new HttpResponseMessage(System.Net.HttpStatusCode.OK)
        {
            RequestMessage = request,
            Content = new ByteArrayContent(bytes)
        };
        if (contentDisposition is not null)
            response.Content.Headers.TryAddWithoutValidation("Content-Disposition", contentDisposition);
        if (lastModified is not null) response.Content.Headers.LastModified = lastModified;
        if (etag is not null)
        {
            if (request.Headers.IfMatch.SingleOrDefault()?.ToString() != etag)
                throw new InvalidDataException("Conditional download omitted the expected ETag.");
            response.Headers.ETag = System.Net.Http.Headers.EntityTagHeaderValue.Parse(etag);
        }
        return Task.FromResult(response);
    }
}
