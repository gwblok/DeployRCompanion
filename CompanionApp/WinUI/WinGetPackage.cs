using System.Diagnostics;
using System.Net;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace DeployRCompanion;

public sealed record WinGetSearchResult(string Name, string Id, string Version);

public sealed record WinGetPrepared(string Name, string Id, string Version, string Architecture,
    string Folder, string InstallerFile, string InstallationCommand, string InstallerType, string Sha256,
    string InstallerUrl, string Locale);

public static class WinGetPackage
{
    private static readonly TimeSpan ProcessTimeout = TimeSpan.FromMinutes(10);
    private const int MaximumManifestBytes = 2_000_000;
    internal const string SearchPowerShellScript = """
        $ErrorActionPreference = 'Stop'
        if (-not (Get-Module -ListAvailable -Name Microsoft.WinGet.Client)) {
            [Console]::Error.WriteLine('The Microsoft.WinGet.Client PowerShell module is required for WinGet search. To install it for the current user, run this in PowerShell 7 (pwsh), then retry: Install-Module -Name Microsoft.WinGet.Client -Scope CurrentUser -Repository PSGallery. Companion will not install modules or make machine-wide changes.')
            exit 41
        }
        Import-Module Microsoft.WinGet.Client -ErrorAction Stop
        if (-not (Get-Command Find-WinGetPackage -ErrorAction SilentlyContinue)) {
            [Console]::Error.WriteLine('Microsoft.WinGet.Client is installed but Find-WinGetPackage is unavailable. Update the module manually, then retry.')
            exit 42
        }
        $results = @(Find-WinGetPackage -Query $env:COMPANION_WINGET_QUERY -Source winget -ErrorAction Stop |
            Select-Object Name, Id, Version)
        ConvertTo-Json -InputObject $results -Depth 5 -Compress
        """;

    public static async Task<IReadOnlyList<WinGetSearchResult>> SearchAsync(string query, CancellationToken token)
    {
        if (string.IsNullOrWhiteSpace(query) || query.Trim().Length > 256)
            throw new InvalidDataException("Enter a WinGet search term of 1–256 characters.");
        var info = CreatePowerShellStartInfo(SearchPowerShellScript);
        info.Environment["COMPANION_WINGET_QUERY"] = query.Trim();
        var output = await RunProcessAsync(info, token, TimeSpan.FromSeconds(60));
        using var document = JsonDocument.Parse(output);
        var results = new List<WinGetSearchResult>();
        var matches = document.RootElement.ValueKind == JsonValueKind.Array
            ? document.RootElement.EnumerateArray().ToArray()
            : [document.RootElement];
        foreach (var item in matches)
        {
            var name = GetString(item, "Name");
            var id = GetString(item, "Id");
            var version = GetString(item, "Version");
            if (!IsSafePackageName(name, id) || !IsSafeVersion(version))
                continue;
            results.Add(new WinGetSearchResult(name, id, version));
        }
        return results;
    }

    public static async Task<WinGetPrepared> PrepareAsync(WinGetSearchResult result, string architecture, string root,
        IProgress<string> progress, CancellationToken token)
    {
        ArgumentNullException.ThrowIfNull(result);
        ArgumentNullException.ThrowIfNull(progress);
        if (!IsSafePackageName(result.Name, result.Id) || !IsSafeVersion(result.Version))
            throw new InvalidDataException("The selected WinGet result has an invalid name, package ID, or version.");
        if (architecture is not ("x64" or "x86" or "arm64"))
            throw new InvalidDataException("Choose x64, x86, or arm64 for the WinGet package.");
        if (!Path.IsPathFullyQualified(root))
            throw new InvalidDataException("The WinGet working folder must be an absolute path.");

        var fullRoot = Path.GetFullPath(root);
        AutomationStore.EnsureNoLinks(fullRoot);
        Directory.CreateDirectory(fullRoot);
        AutomationStore.EnsureNoLinks(fullRoot);
        var folder = Path.Combine(fullRoot, "WinGet", result.Id.ToLowerInvariant(),
            $"{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}");
        Directory.CreateDirectory(folder);
        AutomationStore.EnsureNoLinks(folder);
        if (Directory.EnumerateFileSystemEntries(folder).Any())
            throw new IOException("The new WinGet operation folder is not empty.");

        var manifest = await DownloadInstallerManifestAsync(result, folder, token);
        var parsed = await ParseInstallerManifestAsync(manifest.Path, token);
        ValidateManifestIdentity(parsed, result,
            "The downloaded WinGet manifest does not match the selected package ID and version. Refresh search and retry.");
        progress.Report($"Reviewing WinGet manifest for {result.Name} {result.Version} ({architecture}).");

        var downloadDirectory = Path.Combine(folder, "download");
        Directory.CreateDirectory(downloadDirectory);
        AutomationStore.EnsureNoLinks(downloadDirectory);
        if (Directory.EnumerateFileSystemEntries(downloadDirectory).Any())
            throw new IOException("The new WinGet download folder is not empty.");
        progress.Report($"Downloading {result.Name} {result.Version} from the winget source.");
        await RunProcessAsync(CreateWingetDownloadInfo(result.Id, result.Version, downloadDirectory, architecture),
            token, ProcessTimeout);

        var files = GetSafeFiles(downloadDirectory);
        var downloaded = ClassifyDownloadedFiles(files);

        var downloadedHash = await ComputeSha256Async(downloaded.InstallerPath, token);
        var selection = SelectInstaller(parsed, result, architecture, downloadedHash);
        var installerFile = Path.GetFileName(downloaded.InstallerPath);
        ValidateInstallerName(installerFile, selection.InstallerType);
        var payloadDirectory = Path.Combine(folder, "payload");
        Directory.CreateDirectory(payloadDirectory);
        AutomationStore.EnsureNoLinks(payloadDirectory);
        if (Directory.EnumerateFileSystemEntries(payloadDirectory).Any())
            throw new IOException("The new prepared WinGet content folder is not empty.");
        var preparedInstaller = Path.Combine(payloadDirectory, installerFile);
        var actualHash = await CopyInstallerAndVerifyAsync(downloaded.InstallerPath, preparedInstaller,
            selection.Sha256, token);
        ApplicationPackage.ValidateInstaller(preparedInstaller);
        var installationCommand = BuildInstallationCommand(installerFile, selection.InstallerType, selection.SilentSwitch);
        var payloadFiles = GetSafeFiles(payloadDirectory);
        if (payloadFiles.Length != 1 || !Path.GetFullPath(payloadFiles[0]).Equals(
                Path.GetFullPath(preparedInstaller), StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("The prepared WinGet content folder must contain only the verified installer.");
        progress.Report($"Verified {result.Name} {result.Version}: {selection.InstallerType}, {architecture}, " +
                        $"{(string.IsNullOrWhiteSpace(selection.Locale) ? "locale unspecified" : selection.Locale)}, SHA-256 {actualHash}.");
        return new WinGetPrepared(result.Name, result.Id, result.Version, architecture, payloadDirectory, installerFile,
            installationCommand, selection.InstallerType, actualHash, selection.InstallerUrl, selection.Locale);
    }

    public static string BuildInstallationCommand(string installerFile, string installerType, string? silentSwitch)
    {
        ValidateInstallerName(installerFile, installerType);
        if (Path.GetExtension(installerFile).Equals(".msi", StringComparison.OrdinalIgnoreCase))
            return $"msiexec.exe /i \"{installerFile}\" /qn /norestart";
        var switches = installerType.ToLowerInvariant() switch
        {
            "inno" => string.IsNullOrWhiteSpace(silentSwitch)
                ? "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-"
                : ValidateSwitches(silentSwitch),
            "nullsoft" => string.IsNullOrWhiteSpace(silentSwitch) ? "/S" : ValidateSwitches(silentSwitch),
            "wix" => string.IsNullOrWhiteSpace(silentSwitch) ? "/quiet /norestart" : ValidateSwitches(silentSwitch),
            "exe" when !string.IsNullOrWhiteSpace(silentSwitch) => ValidateSwitches(silentSwitch),
            "exe" => throw new InvalidDataException("This EXE manifest has no safe silent installer switch. The package is not supported."),
            _ => throw new InvalidDataException($"WinGet installer type '{installerType}' is not supported.")
        };
        return $"\"{installerFile}\" {switches}";
    }

    internal static string ValidateSwitches(string value)
    {
        if (value.Length > 512 || value.Contains('\r') || value.Contains('\n') ||
            Regex.IsMatch(value, @"[;&|<>`$%(){}\[\]]") ||
            !Regex.IsMatch(value, @"^(?:--?[A-Za-z0-9][A-Za-z0-9_.:+/=-]*|/[A-Za-z0-9][A-Za-z0-9_.:+/=-]*)(?:\s+(?:--?[A-Za-z0-9][A-Za-z0-9_.:+/=-]*|/[A-Za-z0-9][A-Za-z0-9_.:+/=-]*))*$"))
            throw new InvalidDataException("The manifest contains unsafe or unsupported silent-install switches.");
        return value;
    }

    private static ProcessStartInfo CreatePowerShellStartInfo(string script)
    {
        var info = new ProcessStartInfo("pwsh.exe")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        foreach (var argument in new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script })
            info.ArgumentList.Add(argument);
        return info;
    }

    internal static ProcessStartInfo CreateWingetDownloadInfo(string id, string version, string downloadDirectory,
        string architecture)
    {
        var info = new ProcessStartInfo("winget.exe")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        foreach (var argument in new[]
                 {
                     "download", "--id", id, "--exact", "--source", "winget", "--version", version,
                     "--architecture", architecture, "--download-directory", downloadDirectory, "--disable-interactivity"
                 })
            info.ArgumentList.Add(argument);
        return info;
    }

    private static async Task<ManifestFile> DownloadInstallerManifestAsync(WinGetSearchResult result, string folder,
        CancellationToken token)
    {
        using var http = CreateHttpClient();
        var path = string.Join('/', new[] { "manifests", result.Id[..1].ToLowerInvariant() }
            .Concat(result.Id.Split('.'))
            .Concat([result.Version])
            .Select(Uri.EscapeDataString));
        var apiUri = new Uri($"https://api.github.com/repos/microsoft/winget-pkgs/contents/{path}");
        using var response = await http.GetAsync(apiUri, HttpCompletionOption.ResponseHeadersRead, token);
        if (response.StatusCode == HttpStatusCode.NotFound)
            throw new InvalidDataException($"No WinGet manifest was found for {result.Id} {result.Version}. Refresh the search results and retry.");
        if (!response.IsSuccessStatusCode)
            throw new HttpRequestException($"Could not read the WinGet manifest directory (HTTP {(int)response.StatusCode}).", null, response.StatusCode);

        await using var input = await response.Content.ReadAsStreamAsync(token);
        using var document = await JsonDocument.ParseAsync(input, cancellationToken: token);
        if (document.RootElement.ValueKind != JsonValueKind.Array)
            throw new InvalidDataException("The WinGet manifest directory response was invalid.");
        var entries = document.RootElement.EnumerateArray()
            .Where(item => item.TryGetProperty("type", out var type) && type.GetString() == "file" &&
                           item.TryGetProperty("name", out var name) &&
                           name.GetString() is string fileName &&
                           (fileName.EndsWith(".installer.yaml", StringComparison.OrdinalIgnoreCase) ||
                            fileName.Equals(result.Id + ".yaml", StringComparison.OrdinalIgnoreCase)))
            .ToArray();
        if (entries.Length != 1)
            throw new InvalidDataException(entries.Length == 0
                ? $"The WinGet manifest for {result.Id} {result.Version} has no installer YAML file."
                : $"The WinGet manifest for {result.Id} {result.Version} is ambiguous; no installer was selected.");

        var selected = entries[0];
        var nameText = GetString(selected, "name");
        var downloadUrl = GetString(selected, "download_url");
        if (string.IsNullOrWhiteSpace(nameText) || Path.GetFileName(nameText) != nameText ||
            nameText.EndsWith(' ') || nameText.EndsWith('.') ||
            nameText.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
            !Uri.TryCreate(downloadUrl, UriKind.Absolute, out var uri) ||
            uri.Scheme != Uri.UriSchemeHttps || uri.Host != "raw.githubusercontent.com" || uri.UserInfo.Length != 0)
            throw new InvalidDataException("The WinGet manifest has an unsafe download path or a non-HTTPS/untrusted URL.");

        using var manifestResponse = await http.GetAsync(uri, HttpCompletionOption.ResponseHeadersRead, token);
        if (!manifestResponse.IsSuccessStatusCode)
            throw new HttpRequestException($"Could not download the WinGet installer manifest (HTTP {(int)manifestResponse.StatusCode}).",
                null, manifestResponse.StatusCode);
        if (manifestResponse.Content.Headers.ContentLength > MaximumManifestBytes)
            throw new InvalidDataException("The WinGet installer manifest is too large to safely review.");
        var yaml = await manifestResponse.Content.ReadAsByteArrayAsync(token);
        if (yaml.Length == 0 || yaml.Length > MaximumManifestBytes)
            throw new InvalidDataException("The WinGet installer manifest is empty or too large.");
        var manifestPath = Path.Combine(folder, nameText);
        await File.WriteAllBytesAsync(manifestPath, yaml, token);
        return new ManifestFile(manifestPath);
    }

    private static async Task<JsonElement> ParseInstallerManifestAsync(string manifestPath, CancellationToken token)
    {
        const string script = """
            $ErrorActionPreference = 'Stop'
            if (-not (Get-Module -ListAvailable -Name powershell-yaml)) {
                [Console]::Error.WriteLine('The powershell-yaml PowerShell module is required to review WinGet manifests. To install it for the current user, run this in PowerShell 7 (pwsh), then retry: Install-Module -Name powershell-yaml -Scope CurrentUser -Repository PSGallery. Companion will not install modules or make machine-wide changes.')
                exit 43
            }
            Import-Module powershell-yaml -ErrorAction Stop
            if (-not (Get-Command ConvertFrom-Yaml -ErrorAction SilentlyContinue)) {
                [Console]::Error.WriteLine('powershell-yaml is installed but ConvertFrom-Yaml is unavailable. Update the module manually, then retry.')
                exit 44
            }
            $manifest = Get-Content -LiteralPath $env:COMPANION_WINGET_MANIFEST -Raw -ErrorAction Stop | ConvertFrom-Yaml
            ConvertTo-Json -InputObject $manifest -Depth 40 -Compress
            """;
        var info = CreatePowerShellStartInfo(script);
        info.Environment["COMPANION_WINGET_MANIFEST"] = manifestPath;
        var output = await RunProcessAsync(info, token, TimeSpan.FromSeconds(60));
        using var document = JsonDocument.Parse(output);
        return document.RootElement.Clone();
    }

    internal static WinGetInstallerSelection SelectInstaller(JsonElement manifest, WinGetSearchResult result,
        string architecture, string downloadedHash)
    {
        ValidateManifestIdentity(manifest, result,
            "The downloaded WinGet manifest does not match the selected package ID and version. Refresh search and retry.");

        if (!manifest.TryGetProperty("Installers", out var installers) || installers.ValueKind != JsonValueKind.Array)
            throw new InvalidDataException("The WinGet manifest does not contain an installer list.");
        if (HasEntries(manifest, "Dependencies") || HasEntries(manifest, "PackageDependencies") ||
            HasEntries(manifest, "WindowsFeatures"))
            throw new InvalidDataException("This WinGet package declares dependencies or Windows features. Companion only supports one standalone installer and will not omit or download dependencies.");
        if (!Regex.IsMatch(downloadedHash, "^[a-fA-F0-9]{64}$"))
            throw new InvalidDataException("The downloaded WinGet installer has an invalid SHA-256 hash.");
        var candidates = installers.EnumerateArray()
            .Where(item =>
                (GetString(item, "Architecture").Equals(architecture, StringComparison.OrdinalIgnoreCase) ||
                 GetString(item, "Architecture").Equals("neutral", StringComparison.OrdinalIgnoreCase)) &&
                GetString(item, "InstallerSha256").Equals(downloadedHash, StringComparison.OrdinalIgnoreCase))
            .ToArray();
        if (candidates.Length != 1)
            throw new InvalidDataException(candidates.Length == 0
                ? $"The downloaded installer hash does not match any {architecture} or neutral WinGet manifest installer."
                : $"The downloaded installer hash matches multiple {architecture} or neutral WinGet manifest entries; no installer was selected.");

        var selected = candidates[0];
        if (HasEntries(selected, "Dependencies") || HasEntries(selected, "PackageDependencies"))
            throw new InvalidDataException("The selected WinGet installer declares additional dependencies. Companion only supports one standalone installer.");
        var installerUrl = GetString(selected, "InstallerUrl");
        if (!Uri.TryCreate(installerUrl, UriKind.Absolute, out var installerUri) ||
            installerUri.Scheme != Uri.UriSchemeHttps || installerUri.UserInfo.Length != 0 ||
            !string.IsNullOrEmpty(installerUri.Fragment))
            throw new InvalidDataException("The selected WinGet installer URL is missing or is not a safe HTTPS URL.");
        var hash = GetString(selected, "InstallerSha256");
        if (!Regex.IsMatch(hash, "^[a-fA-F0-9]{64}$"))
            throw new InvalidDataException("The selected WinGet manifest does not contain a valid SHA-256 hash.");
        var typeText = GetString(selected, "InstallerType");
        if (string.IsNullOrWhiteSpace(typeText)) typeText = GetString(manifest, "InstallerType");
        var type = typeText.ToLowerInvariant();
        if (type is not ("exe" or "msi" or "inno" or "nullsoft" or "wix"))
            throw new InvalidDataException($"WinGet installer type '{type}' is unsupported and cannot be published.");
        var locale = GetString(selected, "InstallerLocale");
        if (string.IsNullOrWhiteSpace(locale)) locale = GetString(manifest, "PackageLocale");
        var silentSwitch = GetObjectString(selected, "InstallerSwitches", "Silent");
        if (string.IsNullOrWhiteSpace(silentSwitch))
            silentSwitch = GetObjectString(manifest, "InstallerSwitches", "Silent");
        return new WinGetInstallerSelection(type, hash, installerUri.AbsoluteUri, locale, silentSwitch);
    }

    private static void ValidateInstallerName(string file, string installerType)
    {
        if (string.IsNullOrWhiteSpace(file) || file != Path.GetFileName(file) || file is "." or ".." ||
            file.EndsWith(' ') || file.EndsWith('.') || file.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
            Regex.IsMatch(file, @"^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)", RegexOptions.IgnoreCase))
            throw new InvalidDataException("The WinGet installer has an unsafe filename.");
        var extension = Path.GetExtension(file);
        var isMsi = extension.Equals(".msi", StringComparison.OrdinalIgnoreCase);
        var isExe = extension.Equals(".exe", StringComparison.OrdinalIgnoreCase);
        var isMsiType = installerType.Equals("msi", StringComparison.OrdinalIgnoreCase);
        var isWixType = installerType.Equals("wix", StringComparison.OrdinalIgnoreCase);
        if ((!isMsi && !isExe) || (isMsiType && !isMsi) ||
            (!isMsiType && !isWixType && !isExe))
            throw new InvalidDataException($"The WinGet installer does not match the selected {installerType} installer type.");
    }

    internal static DownloadedFiles ClassifyDownloadedFiles(IEnumerable<string> paths)
    {
        var files = paths.ToArray();
        var installerFiles = files.Where(path =>
            Path.GetExtension(path).Equals(".exe", StringComparison.OrdinalIgnoreCase) ||
            Path.GetExtension(path).Equals(".msi", StringComparison.OrdinalIgnoreCase)).ToArray();
        if (installerFiles.Length != 1)
            throw new InvalidDataException("WinGet must produce exactly one installer file.");
        var manifests = files.Where(path => !installerFiles.Contains(path, StringComparer.OrdinalIgnoreCase)).ToArray();
        if (manifests.Length > 16 || manifests.Any(path =>
                !Path.GetExtension(path).Equals(".yaml", StringComparison.OrdinalIgnoreCase) &&
                !Path.GetExtension(path).Equals(".yml", StringComparison.OrdinalIgnoreCase)))
            throw new InvalidDataException("WinGet created unsupported side files. Only package manifest YAML files may accompany the single installer.");
        return new DownloadedFiles(installerFiles[0], manifests);
    }

    private static async Task<string> ComputeSha256Async(string path, CancellationToken token)
    {
        await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        return Convert.ToHexString(await SHA256.HashDataAsync(stream, token));
    }

    internal static void ValidateManifestIdentity(JsonElement manifest, WinGetSearchResult result, string message)
    {
        if (!GetString(manifest, "PackageIdentifier").Equals(result.Id, StringComparison.OrdinalIgnoreCase) ||
            !GetStringOrNumber(manifest, "PackageVersion").Equals(result.Version, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException(message);
    }

    private static string GetStringOrNumber(JsonElement value, string name)
    {
        if (value.ValueKind != JsonValueKind.Object || !value.TryGetProperty(name, out var property))
            return "";
        return property.ValueKind switch
        {
            JsonValueKind.String => property.GetString() ?? "",
            JsonValueKind.Number => property.GetRawText(),
            _ => ""
        };
    }

    private static async Task<string> CopyInstallerAndVerifyAsync(string sourcePath, string destinationPath,
        string expectedHash, CancellationToken token)
    {
        await using var source = new FileStream(sourcePath, FileMode.Open, FileAccess.Read, FileShare.Read);
        var sourceHash = Convert.ToHexString(await SHA256.HashDataAsync(source, token));
        if (!sourceHash.Equals(expectedHash, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("The WinGet installer SHA-256 does not match the selected manifest.");
        source.Position = 0;
        await using (var destination = new FileStream(destinationPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
        {
            await source.CopyToAsync(destination, token);
            await destination.FlushAsync(token);
        }
        await using var staged = File.OpenRead(destinationPath);
        var stagedHash = Convert.ToHexString(await SHA256.HashDataAsync(staged, token));
        if (!stagedHash.Equals(expectedHash, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("The staged WinGet installer SHA-256 does not match the selected manifest.");
        return stagedHash;
    }

    private static string[] GetSafeFiles(string directory)
    {
        var root = Path.GetFullPath(directory).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        var pending = new Stack<string>();
        var files = new List<string>();
        var entriesSeen = 0;
        pending.Push(directory);
        while (pending.TryPop(out var current))
        {
            foreach (var entry in Directory.EnumerateFileSystemEntries(current))
            {
                if (++entriesSeen > 4096)
                    throw new InvalidDataException("The WinGet download folder contains too many files or directories.");
                var fullPath = Path.GetFullPath(entry);
                if (!fullPath.StartsWith(root, StringComparison.OrdinalIgnoreCase) ||
                    (File.GetAttributes(fullPath) & FileAttributes.ReparsePoint) != 0)
                    throw new InvalidDataException("WinGet created an unsafe path or symbolic link in its download folder.");
                if (Directory.Exists(fullPath))
                    pending.Push(fullPath);
                else
                    files.Add(fullPath);
                if (files.Count > 256)
                    throw new InvalidDataException("The WinGet download folder contains too many files.");
            }
        }
        return files.ToArray();
    }

    private static bool IsSafePackageId(string id) =>
        !string.IsNullOrWhiteSpace(id) && id.Length <= 256 &&
        Regex.IsMatch(id, @"^[A-Za-z0-9][A-Za-z0-9_-]*(?:\.[A-Za-z0-9][A-Za-z0-9_-]*)+$");

    internal static bool IsSafePackageName(string name, string id) =>
        IsSafePackageId(id) && !string.IsNullOrWhiteSpace(name) &&
        !name.Any(char.IsControl) &&
        (long)name.Length + 3 + id.Length <= 256;

    private static bool IsSafeVersion(string version) =>
        !string.IsNullOrWhiteSpace(version) && version.Length <= 128 &&
        Regex.IsMatch(version, @"^[A-Za-z0-9][A-Za-z0-9._+-]*$");

    private static string GetString(JsonElement value, string name) =>
        value.ValueKind == JsonValueKind.Object && value.TryGetProperty(name, out var property) &&
        property.ValueKind == JsonValueKind.String ? property.GetString() ?? "" : "";

    private static string GetObjectString(JsonElement value, string objectName, string propertyName)
    {
        return value.ValueKind == JsonValueKind.Object && value.TryGetProperty(objectName, out var parent) &&
               parent.ValueKind == JsonValueKind.Object
            ? GetString(parent, propertyName)
            : "";
    }

    private static bool HasEntries(JsonElement value, string propertyName)
    {
        if (value.ValueKind != JsonValueKind.Object || !value.TryGetProperty(propertyName, out var property))
            return false;
        return property.ValueKind switch
        {
            JsonValueKind.Array => property.GetArrayLength() > 0,
            JsonValueKind.Object => property.EnumerateObject().Any(),
            JsonValueKind.String => !string.IsNullOrWhiteSpace(property.GetString()),
            _ => false
        };
    }

    private static HttpClient CreateHttpClient()
    {
        var http = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false })
        {
            Timeout = TimeSpan.FromSeconds(30),
            MaxResponseContentBufferSize = MaximumManifestBytes
        };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("DeployRCompanion/1.0");
        http.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
        return http;
    }

    private static async Task<string> RunProcessAsync(ProcessStartInfo info, CancellationToken token, TimeSpan timeout)
    {
        Process started;
        try { started = Process.Start(info) ?? throw new IOException($"Could not start {info.FileName}."); }
        catch (System.ComponentModel.Win32Exception exception) when (info.FileName.Equals("winget.exe", StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException("Windows Package Manager (winget.exe) is unavailable. Install or enable it yourself, then retry; Companion will not install it or change system configuration.", exception);
        }
        using var process = started;
        using var timeoutSource = new CancellationTokenSource(timeout);
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(token, timeoutSource.Token);
        var stdout = process.StandardOutput.ReadToEndAsync();
        var stderr = process.StandardError.ReadToEndAsync();
        try
        {
            await process.WaitForExitAsync(linked.Token);
        }
        catch (OperationCanceledException)
        {
            try { if (!process.HasExited) process.Kill(entireProcessTree: true); }
            catch (InvalidOperationException) { }
            await process.WaitForExitAsync(CancellationToken.None);
            if (token.IsCancellationRequested) throw;
            var duration = timeout.TotalMinutes >= 1
                ? $"{timeout.TotalMinutes:0} minutes"
                : $"{timeout.TotalSeconds:0} seconds";
            throw new TimeoutException($"{Path.GetFileName(info.FileName)} did not finish within {duration}.");
        }
        var output = await stdout;
        var error = await stderr;
        if (process.ExitCode == 0) return output.Trim();

        var details = WebUtility.HtmlDecode(error.Trim());
        if (details.Length > 4000) details = details[^4000..];
        if (string.IsNullOrWhiteSpace(details)) details = output.Trim();
        if (info.FileName.Equals("winget.exe", StringComparison.OrdinalIgnoreCase) &&
            (details.Contains("agreement", StringComparison.OrdinalIgnoreCase) ||
             details.Contains("accept", StringComparison.OrdinalIgnoreCase)))
            throw new InvalidOperationException("WinGet requires source or package agreement acceptance. Companion did not accept it. Review the agreement yourself in an explicitly started WinGet session, then retry.");
        if (info.FileName.Equals("pwsh.exe", StringComparison.OrdinalIgnoreCase) &&
            (details.Contains("agreement", StringComparison.OrdinalIgnoreCase) ||
             details.Contains("accept source", StringComparison.OrdinalIgnoreCase)))
            throw new InvalidOperationException("WinGet search requires source agreement acceptance. Companion did not accept it. Review the agreement yourself in an explicitly started WinGet session, then retry.");
        if (info.FileName.Equals("pwsh.exe", StringComparison.OrdinalIgnoreCase) &&
            details.Contains("not recognized", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException($"A required PowerShell command or module is unavailable. {details}");
        throw new InvalidOperationException($"{Path.GetFileName(info.FileName)} failed with exit code {process.ExitCode}. {details}");
    }

    internal sealed record DownloadedFiles(string InstallerPath, string[] ManifestFiles);
    private sealed record ManifestFile(string Path);
    internal sealed record WinGetInstallerSelection(string InstallerType, string Sha256, string InstallerUrl,
        string Locale, string SilentSwitch);
}
