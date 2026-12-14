using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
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
            prepared.InstallationCommand != "msiexec.exe /i \"installer.msi\" /qn /norestart")
            throw new InvalidDataException("Downloaded installer was not prepared for silent MSI installation.");
        Console.WriteLine($"PASS: official Jiffshot {release.Version} installer downloaded and validated without running it");
    }
    finally { if (Directory.Exists(downloadRoot)) Directory.Delete(downloadRoot, true); }
    return;
}

var root = Path.Combine(Path.GetTempPath(), $"DeployRCompanionNativeTests-{Guid.NewGuid():N}");
Directory.CreateDirectory(root);
var oldLog = Environment.GetEnvironmentVariable("COMPANION_NATIVE_TEST_LOG");
var log = Path.Combine(root, "connect.log");
Environment.SetEnvironmentVariable("COMPANION_NATIVE_TEST_LOG", log);
try
{
    foreach (var app in ApplicationPackage.Catalog)
    {
        foreach (var architecture in app.Architectures)
        {
            var options = new ApplicationSettings { Architecture = architecture };
            var asset = app.Id switch
            {
                "notepad-plus-plus" => $"npp.1.2.3.Installer{(architecture == "x64" ? ".x64" : "")}.exe",
                "7zip" => $"7z123{(architecture == "x64" ? "-x64" : "")}.msi",
                "jiffshot" => $"Devolutions.Jiffshot-windows-{architecture}-1.2.3.msi",
                "paintdotnet" => $"paint.net.1.2.3.winmsi.{architecture}.zip",
                "obs" => $"OBS-Studio-1.2.3-Windows-{architecture}-Installer.exe",
                _ => ""
            };
            var metadata = app.Id is "firefox" or "thunderbird"
                ? """{"LATEST_FIREFOX_VERSION":"1.2.3","LATEST_THUNDERBIRD_VERSION":"1.2.3"}"""
                : app.Id == "vscode" ? $$"""{"productVersion":"1.2.3","url":"https://vscode.download.prss.microsoft.com/installer.exe","sha256hash":"{{new string('a', 64)}}"}"""
                : app.Id == "vlc" ? "<a>vlc-1.2.3.tar.xz</a>"
                : $$"""{"tag_name":"v1.2.3","assets":[{"name":"{{asset}}","browser_download_url":"https://github.com/vendor/app/releases/download/v1.2.3/{{asset}}","digest":"sha256:{{new string('a', 64)}}"}]}""";
            var release = ApplicationPackage.ReadRelease(app, options, metadata);
            Check(release.Version == "1.2.3" && release.Url.Scheme == "https", $"{app.Name} {architecture} metadata was not resolved.");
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
    Console.WriteLine("PASS: application release metadata, supported architectures, numeric comparisons, and installer validation");
    var store = new SettingsStore(Path.Combine(root, "data"));
    var passcode = "fixture-native-passcode";
    var defaults = store.Load();
    Check(defaults.OfficePath == Path.Combine(store.DataRoot, "Office"), "Office staging folder must default under the data root.");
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
    defaults.Server = "https://example.test:7281";
    defaults.ModulePath = Path.Combine(root, "PSModules", "DeployR.Utility", "DeployR.Utility.psd1");
    store.Save(defaults, passcode);
    Check(!File.ReadAllText(store.SettingsPath).Contains(passcode) && store.Load().ProtectedPasscode == "", "A non-opted-in passcode was persisted.");
    defaults.SavePasscode = true;
    defaults.AlwaysOverwrite = true;
    defaults.AutoConnect = true;
    store.Save(defaults, passcode);
    Check(store.RestorePasscode(store.Load()) == passcode && store.Load().AlwaysOverwrite && store.Load().AutoConnect,
        "Native settings round trip failed.");
    Check(!File.ReadAllText(store.SettingsPath).Contains(passcode), "A saved passcode must not be plaintext.");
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
    var profileFile = File.ReadAllText(store.SettingsPath);
    foreach (var invalidIndex in new[] { -1, 4 })
    {
        var failed = false;
        try { store.SaveOffice(office, invalidIndex); }
        catch (ArgumentOutOfRangeException) { failed = true; }
        Check(failed && File.ReadAllText(store.SettingsPath) == profileFile, "Invalid profile overwrote saved settings.");
    }
    var legacySettings = System.Text.Json.Nodes.JsonNode.Parse(profileFile)!.AsObject();
    legacySettings.Remove("officeVariants");
    legacySettings.Remove("selectedOfficeProfile");
    File.WriteAllText(store.SettingsPath, legacySettings.ToJsonString());
    Check(store.Load().Office.Architecture == "32" && store.Load().OfficeVariants.Count == 3 &&
        store.Load().SelectedOfficeProfile == 0, "Legacy Office selections did not become Default.");
    File.WriteAllText(store.SettingsPath, profileFile);
    Console.WriteLine("PASS: independent Office profiles, suffix defaults, selection persistence, and legacy compatibility");
    var application = new ApplicationSettings { ItemTags = "Finance", VersionTags = "Pilot", Selected = true, CreateNewVersion = true };
    store.SaveApplication("jiffshot", application);
    var afterApplication = store.Load();
    Check(afterApplication.Applications["jiffshot"].ItemTags == "Finance" && afterApplication.Applications["jiffshot"].VersionTags == "Pilot" &&
        afterApplication.Applications["jiffshot"].Selected && afterApplication.Applications["jiffshot"].CreateNewVersion &&
        afterApplication.ProtectedPasscode == protectedBeforeOfficeSave &&
        JsonSerializer.Serialize(afterApplication.OfficeVariants) == JsonSerializer.Serialize(profiles.OfficeVariants),
        "Application save lost tags, selection, Office profiles, or protected passcode.");
    var taggedOffice = afterApplication.Office;
    taggedOffice.ItemTags = "Office item";
    taggedOffice.VersionTags = "Office version";
    store.SaveOffice(taggedOffice);
    Check(store.Load().Applications["jiffshot"].VersionTags == "Pilot" && store.Load().Office.VersionTags == "Office version",
        "Office tag save lost application settings.");

    var legacyDecoded = await PowerShellAsync(
        "$s = Get-Content -LiteralPath $env:COMPANION_TEST_SETTINGS -Raw | ConvertFrom-Json; " +
        "$secure = ConvertTo-SecureString $s.protectedPasscode; [Net.NetworkCredential]::new('', $secure).Password",
        store.SettingsPath);
    Check(legacyDecoded.Trim() == passcode, "PowerShell could not decrypt the native saved passcode.");
    var legacyCipher = await PowerShellAsync(
        "$value = [Console]::In.ReadLine(); ConvertTo-SecureString -String $value -AsPlainText -Force | ConvertFrom-SecureString",
        store.SettingsPath, passcode);
    defaults.ProtectedPasscode = legacyCipher.Trim();
    File.WriteAllText(store.SettingsPath, JsonSerializer.Serialize(defaults, CompanionJson.Options));
    Check(store.RestorePasscode(store.Load()) == passcode, "Native code could not decrypt the PowerShell saved passcode.");
    defaults.SavePasscode = false;
    store.Save(defaults, passcode);
    Check(store.Load().ProtectedPasscode == "", "Opt-out did not remove the encrypted passcode.");
    var saved = File.ReadAllText(store.SettingsPath);
    defaults.DownloadPath = "relative-path";
    var rejected = false;
    try { store.Save(defaults, passcode); }
    catch (InvalidDataException) { rejected = true; }
    Check(rejected && File.ReadAllText(store.SettingsPath) == saved, "Invalid input overwrote valid settings.");
    defaults.DownloadPath = Path.Combine(root, "downloads");
    defaults.SavePasscode = true;
    defaults.ProtectedPasscode = "invalid-cipher";
    rejected = false;
    try { store.RestorePasscode(defaults); }
    catch (Exception exception) when (exception is FormatException or CryptographicException) { rejected = true; }
    Check(rejected, "Invalid ciphertext was silently accepted.");
    Console.WriteLine("PASS: default-off settings, DPAPI compatibility in both directions, opt-out removal, and invalid settings protection");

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
}
finally
{
    Environment.SetEnvironmentVariable("COMPANION_NATIVE_TEST_LOG", oldLog);
    Directory.Delete(root, recursive: true);
}

static void Check(bool condition, string message)
{
    if (!condition) throw new InvalidOperationException(message);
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
