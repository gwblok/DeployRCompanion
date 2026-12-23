using System.Diagnostics;
using System.IO.Compression;
using System.Globalization;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace DeployRCompanion;

public sealed record ApplicationDefinition(string Id, string Name, string[] Architectures,
    string? Repository, string SilentArguments, string Publisher, bool Localized = false);

public sealed record ApplicationRelease(string Version, Uri Url, string? Sha256 = null,
    DateTimeOffset? LastModified = null, string? ETag = null);
public sealed record PreparedApplication(string Folder, string InstallerFile, string InstallationCommand);

public static class ApplicationPackage
{
    public static readonly string[] Languages = ["en-US", "de", "fr", "es-ES"];
    public static readonly string[] NewArchitectures = ["x64"];
    public static readonly ApplicationDefinition[] Catalog =
    [
        new("firefox", "Firefox", ["x64", "x86"], null, "", "Mozilla", true),
        new("thunderbird", "Thunderbird", ["x64", "x86"], null, "", "Mozilla", true),
        new("notepad-plus-plus", "Notepad++", ["x64", "x86"], "notepad-plus-plus/notepad-plus-plus", "/S", "Don Ho|Notepad"),
        new("vlc", "VLC Media Player", ["x64", "x86"], null, "/L=1033 /S", "VideoLAN"),
        new("7zip", "7-Zip", ["x64", "x86"], "ip7z/7zip", "", "Igor Pavlov"),
        new("jiffshot", "Jiffshot", ["x64", "arm64"], "Devolutions/jiffshot", "", "Devolutions"),
        new("rdm", "Remote Desktop Manager", ["x64"], null, "", "Devolutions"),
        new("powertoys", "Microsoft PowerToys", ["x64"], "microsoft/PowerToys", "/quiet /norestart", "Microsoft Corporation"),
        new("windirstat", "WinDirStat", ["x64"], "windirstat/windirstat", "", "Open Source Developer Bryan Berns"),
        new("obsidian", "Obsidian", ["x64"], "obsidianmd/obsidian-releases", "/S /allusers", "Dynalist Inc"),
        new("sysinternals", "Sysinternals Suite", ["x64"], null, "", "Microsoft Corporation"),
        new("git", "Git for Windows", ["x64"], "git-for-windows/git", "/SP- /VERYSILENT /SUPPRESSMSGBOXES /NORESTART", "Johannes Schindelin"),
        new("chrome", "Google Chrome", ["x64"], null, "", "Google LLC"),
        new("brave", "Brave", ["x64"], "brave/brave-browser", "/silent /install", "Brave Software"),
        new("libreoffice", "LibreOffice", ["x64"], null, "", "The Document Foundation"),
        new("paintdotnet", "Paint.NET", ["x64", "arm64"], "paintdotnet/release", "/auto DESKTOPSHORTCUT=0", "dotPDN"),
        new("obs", "OBS Studio", ["x64", "arm64"], "obsproject/obs-studio", "/S", "OBS"),
        new("vscode", "VS Code", ["x64", "arm64"], null, "/VERYSILENT /NORESTART /MERGETASKS=!runcode", "Microsoft Corporation")
    ];

    public static Version ParseVersion(string value)
    {
        if (!Regex.IsMatch(value, @"^\d+\.\d+(?:\.\d+){0,2}$") || !Version.TryParse(value, out var version))
            throw new InvalidDataException($"Invalid application version: '{value}'.");
        return new Version(version.Major, version.Minor, Math.Max(version.Build, 0), Math.Max(version.Revision, 0));
    }

    public static string[] SplitTags(string value) => value.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
        .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();

    public static async Task<ApplicationRelease> GetReleaseAsync(ApplicationDefinition app, ApplicationSettings settings, CancellationToken token)
    {
        if (!app.Architectures.Contains(settings.Architecture)) throw new InvalidDataException($"Unsupported architecture for {app.Name}.");
        if (app.Localized && !Languages.Contains(settings.Language))
            throw new InvalidDataException($"Unsupported language for {app.Name}.");
        using var http = CreateClient();
        http.Timeout = TimeSpan.FromSeconds(30);
        if (app.Id == "sysinternals")
        {
            var suiteUrl = new Uri("https://download.sysinternals.com/files/SysinternalsSuite.zip");
            using var head = await GetAsync(http, app, suiteUrl, token, HttpMethod.Head);
            return SysinternalsRelease(head.Content.Headers.LastModified, head.Headers.ETag?.ToString());
        }
        var source = app.Repository is not null ? $"https://api.github.com/repos/{app.Repository}/releases/latest"
            : app.Id is "firefox" or "thunderbird" ? $"https://product-details.mozilla.org/1.0/{app.Id}_versions.json"
            : app.Id == "vscode" ? $"https://update.code.visualstudio.com/api/update/win32-{settings.Architecture}/stable/latest"
            : app.Id == "rdm" ? "https://devolutions.net/remote-desktop-manager/download/"
            : app.Id == "chrome" ? "https://chromiumdash.appspot.com/fetch_releases?channel=Stable&platform=Windows&num=1"
            : app.Id == "libreoffice" ? "https://download.documentfoundation.org/libreoffice/stable/"
            : "https://download.videolan.org/pub/videolan/vlc/last/";
        using var response = await GetAsync(http, app, new Uri(source), token);
        var release = ReadRelease(app, settings, await response.Content.ReadAsStringAsync(token));
        if (app.Id == "libreoffice")
        {
            var checksumUrl = new Uri($"https://download.documentfoundation.org/libreoffice/stable/{release.Version}/win/x86_64/LibreOffice_{release.Version}_Win_x86-64.msi.sha256");
            using var checksum = await GetAsync(http, app, checksumUrl, token);
            return release with { Sha256 = ReadLibreOfficeChecksum(release.Version, await checksum.Content.ReadAsStringAsync(token)) };
        }
        return release;
    }

    public static ApplicationRelease ReadRelease(ApplicationDefinition app, ApplicationSettings settings, string content)
    {
        string version;
        Uri url;
        string? hash = null;
        if (app.Id == "libreoffice")
        {
            var matches = Regex.Matches(content, """href\s*=\s*["'](?<version>\d+\.\d+\.\d+(?:\.\d+)?)/["']""", RegexOptions.IgnoreCase);
            var latest = matches.Cast<Match>().OrderByDescending(match => ParseVersion(match.Groups["version"].Value)).FirstOrDefault()
                ?? throw new InvalidDataException("LibreOffice's stable directory did not identify a release.");
            version = latest.Groups["version"].Value;
            url = new Uri($"https://ftp.osuosl.org/pub/tdf/libreoffice/stable/{version}/win/x86_64/LibreOffice_{version}_Win_x86-64.msi");
        }
        else if (app.Id == "vlc")
        {
            var match = Regex.Match(content, @"vlc-(\d+(?:\.\d+){1,3})\.tar\.xz");
            if (!match.Success) throw new InvalidDataException("VideoLAN's release directory did not identify the latest version.");
            version = match.Groups[1].Value;
            var arch = settings.Architecture == "x64" ? "win64" : "win32";
            url = new Uri($"https://download.videolan.org/pub/videolan/vlc/{version}/{arch}/vlc-{version}-{arch}.exe");
        }
        else if (app.Id == "rdm")
        {
            var matches = Regex.Matches(content,
                """<a\b[^>]*\bhref\s*=\s*["'](?<url>https://cdn\.devolutions\.net/download/Setup\.RemoteDesktopManager\.win-x64\.(?<version>\d+\.\d+\.\d+\.\d+)\.msi)["']""",
                RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
            var latest = matches.Cast<Match>()
                .OrderByDescending(match => ParseVersion(match.Groups["version"].Value))
                .FirstOrDefault() ?? throw new InvalidDataException("Devolutions' download page did not identify an x64 MSI.");
            version = latest.Groups["version"].Value;
            url = new Uri(latest.Groups["url"].Value);
        }
        else
        {
            using var json = JsonDocument.Parse(content);
            var root = json.RootElement;
            if (app.Id == "chrome")
            {
                var releases = root.EnumerateArray().ToArray();
                if (releases.Length == 0) throw new InvalidDataException("Chrome's stable release feed returned no versions.");
                version = releases[0].GetProperty("version").GetString()!;
                url = new Uri("https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi");
            }
            else if (app.Id is "firefox" or "thunderbird")
            {
                version = root.GetProperty(app.Id == "firefox" ? "LATEST_FIREFOX_VERSION" : "LATEST_THUNDERBIRD_VERSION").GetString()!;
                var arch = settings.Architecture == "x64" ? "win64" : "win32";
                var product = app.Id == "firefox" ? "Firefox" : "Thunderbird";
                url = new Uri($"https://archive.mozilla.org/pub/{app.Id}/releases/{version}/{arch}/{settings.Language}/{product}%20Setup%20{version}.msi");
            }
            else if (app.Id == "vscode")
            {
                version = root.GetProperty("productVersion").GetString()!;
                url = new Uri(root.GetProperty("url").GetString()!);
                hash = root.GetProperty("sha256hash").GetString();
            }
            else
            {
                var tag = root.GetProperty("tag_name").GetString()!;
                var gitTag = Regex.Match(tag, @"^v(?<version>\d+\.\d+\.\d+)\.windows\.(?<revision>\d+)$");
                version = app.Id == "git" && gitTag.Success
                    ? gitTag.Groups["version"].Value + (gitTag.Groups["revision"].Value == "1" ? "" : "." + gitTag.Groups["revision"].Value)
                    : app.Id == "windirstat" && tag.StartsWith("release/v", StringComparison.OrdinalIgnoreCase)
                        ? tag["release/v".Length..] : tag.TrimStart('v');
                ParseVersion(version);
                var arch = Regex.Escape(settings.Architecture);
                var v = Regex.Escape(version);
                var pattern = app.Id switch
                {
                    "notepad-plus-plus" => $@"^npp\.{v}\.Installer{(settings.Architecture == "x64" ? @"\.x64" : "")}\.exe$",
                    "7zip" => $@"^7z\d+{(settings.Architecture == "x64" ? "-x64" : "")}\.msi$",
                    "jiffshot" => $@"^Devolutions\.Jiffshot-windows-{arch}-.+\.msi$",
                    "powertoys" => $@"^PowerToysSetup-(?<assetVersion>\d+\.\d+(?:\.\d+){{0,2}})-{arch}\.exe$",
                    "windirstat" => $@"^WinDirStat-{arch}\.msi$",
                    "obsidian" => $@"^Obsidian-{v}\.exe$",
                    "git" => $@"^Git-{v}-64-bit\.exe$",
                    "brave" => @"^BraveBrowserStandaloneSetup\.exe$",
                    "paintdotnet" => $@"^paint\.net\.{v}\.winmsi\.{arch}\.zip$",
                    "obs" => $@"^OBS-Studio-.+-Windows-{arch}-Installer\.exe$",
                    _ => throw new InvalidDataException($"Unsupported application: {app.Name}.")
                };
                var assets = root.GetProperty("assets").EnumerateArray()
                    .Where(asset =>
                    {
                        var match = Regex.Match(asset.GetProperty("name").GetString()!, pattern, RegexOptions.IgnoreCase);
                        return match.Success && (app.Id != "powertoys" ||
                            ParseVersion(match.Groups["assetVersion"].Value) == ParseVersion(version));
                    }).ToArray();
                if (assets.Length != 1) throw new InvalidDataException($"No unique {settings.Architecture} installer was found for {app.Name} {version}.");
                if (app.Id == "powertoys")
                    version = Regex.Match(assets[0].GetProperty("name").GetString()!, pattern, RegexOptions.IgnoreCase).Groups["assetVersion"].Value;
                url = new Uri(assets[0].GetProperty("browser_download_url").GetString()!);
                if (assets[0].TryGetProperty("digest", out var digest) && digest.GetString() is string digestText)
                {
                    if (!digestText.StartsWith("sha256:", StringComparison.OrdinalIgnoreCase))
                        throw new InvalidDataException("Unsupported installer digest.");
                    hash = digestText[7..];
                }
            }
        }
        ParseVersion(version);
        ValidateUrl(app, url);
        if (hash is not null && !Regex.IsMatch(hash, "^[a-fA-F0-9]{64}$")) throw new InvalidDataException("Invalid published SHA-256 digest.");
        return new ApplicationRelease(version, url, hash);
    }

    private static HttpClient CreateClient()
    {
        var http = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false }) { Timeout = TimeSpan.FromMinutes(10) };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("DeployRCompanion/1.0");
        return http;
    }

    private static void ValidateUrl(ApplicationDefinition app, Uri uri)
    {
        string[] hosts = app.Repository is not null
            ? ["api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
            : app.Id is "firefox" or "thunderbird"
                ? ["product-details.mozilla.org", "archive.mozilla.org", "download-installer.cdn.mozilla.net", "download.cdn.mozilla.net"]
                : app.Id == "vlc" ? ["download.videolan.org"]
                : app.Id == "rdm" ? ["devolutions.net", "cdn.devolutions.net"]
                : app.Id == "chrome" ? ["chromiumdash.appspot.com", "dl.google.com"]
                : app.Id == "libreoffice" ? ["download.documentfoundation.org", "ftp.osuosl.org"]
                : app.Id == "sysinternals" ? ["download.sysinternals.com"]
                : ["update.code.visualstudio.com", "vscode.download.prss.microsoft.com", "az764295.vo.msecnd.net"];
        if (uri.Scheme != Uri.UriSchemeHttps || uri.UserInfo.Length > 0 || !hosts.Contains(uri.Host, StringComparer.OrdinalIgnoreCase))
            throw new InvalidDataException($"Unexpected {app.Name} download URL: {uri.Host}.");
    }

    internal static ApplicationRelease SysinternalsRelease(DateTimeOffset? lastModified, string? etag)
    {
        if (lastModified is null || string.IsNullOrWhiteSpace(etag) ||
            !EntityTagHeaderValue.TryParse(etag, out var parsedTag) || parsedTag.IsWeak)
            throw new InvalidDataException("Sysinternals download metadata has no valid modification time and strong ETag.");
        var utc = lastModified.Value.ToUniversalTime();
        var version = utc.ToString("yyyy.M.d.HHmmss", CultureInfo.InvariantCulture);
        return new ApplicationRelease(version, new Uri("https://download.sysinternals.com/files/SysinternalsSuite.zip"),
            LastModified: utc, ETag: etag);
    }

    internal static string ReadLibreOfficeChecksum(string version, string content)
    {
        ParseVersion(version);
        var filename = Regex.Escape($"LibreOffice_{version}_Win_x86-64.msi");
        var match = Regex.Match(content, $@"^\s*(?<hash>[a-fA-F0-9]{{64}})\s+{filename}\s*$", RegexOptions.CultureInvariant);
        if (!match.Success) throw new InvalidDataException("LibreOffice's published SHA-256 checksum is missing or invalid.");
        return match.Groups["hash"].Value;
    }

    private static async Task<HttpResponseMessage> GetAsync(HttpClient http, ApplicationDefinition app, Uri url, CancellationToken token,
        HttpMethod? method = null, string? ifMatch = null)
    {
        for (var redirect = 0; redirect < 6; redirect++)
        {
            ValidateUrl(app, url);
            using var request = new HttpRequestMessage(method ?? HttpMethod.Get, url);
            if (ifMatch is not null) request.Headers.IfMatch.Add(EntityTagHeaderValue.Parse(ifMatch));
            var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token);
            if ((int)response.StatusCode is >= 300 and < 400)
            {
                var location = response.Headers.Location;
                response.Dispose();
                if (location is null) throw new InvalidDataException("Download redirect has no destination.");
                url = new Uri(url, location);
                continue;
            }
            if (!response.IsSuccessStatusCode)
            {
                var status = response.StatusCode;
                response.Dispose();
                throw new HttpRequestException($"{app.Name} lookup/download returned HTTP {(int)status}.", null, status);
            }
            return response;
        }
        throw new InvalidDataException("Too many installer download redirects.");
    }

    public static async Task<PreparedApplication> PrepareAsync(ApplicationDefinition app, ApplicationRelease release,
        string root, IProgress<string> progress, CancellationToken token, string powerShellPath = "pwsh.exe")
    {
        using var http = CreateClient();
        return await PrepareAsync(app, release, root, progress, token, powerShellPath, http);
    }

    internal static async Task<PreparedApplication> PrepareAsync(ApplicationDefinition app, ApplicationRelease release,
        string root, IProgress<string> progress, CancellationToken token, string powerShellPath, HttpClient http)
    {
        if (!Path.IsPathFullyQualified(root)) throw new InvalidDataException("Application working folder must be an absolute path.");
        var folder = Path.Combine(root, app.Id, $"{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}");
        Directory.CreateDirectory(folder);
        var extension = app.Id is "paintdotnet" or "sysinternals" ? ".zip" : app.Id is "firefox" or "thunderbird" or "7zip" or "jiffshot" or "rdm" or "windirstat" or "chrome" or "libreoffice" ? ".msi" : ".exe";
        progress.Report($"Downloading {app.Name} {release.Version} to {folder}.");
        string file;
        if (app.Id == "sysinternals" && (release.LastModified is null || string.IsNullOrWhiteSpace(release.ETag)))
            throw new InvalidDataException("Refresh Sysinternals release metadata before downloading.");
        using (var response = await GetAsync(http, app, release.Url, token, ifMatch: app.Id == "sysinternals" ? release.ETag : null))
        {
            if (app.Id == "sysinternals" &&
                (response.Content.Headers.LastModified != release.LastModified || response.Headers.ETag?.ToString() != release.ETag))
                throw new InvalidDataException("Sysinternals changed during download. Refresh its version and retry.");
            var downloadName = GetDownloadFileName(response, release.Url, extension);
            if (app.Id == "sysinternals" && !downloadName.Equals("SysinternalsSuite.zip", StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("The Sysinternals download returned an unexpected filename.");
            file = Path.Combine(folder, downloadName);
            await using var source = await response.Content.ReadAsStreamAsync(token);
            await using var target = new FileStream(file, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            await source.CopyToAsync(target, token);
        }
        if (release.Sha256 is not null)
        {
            await using var stream = File.OpenRead(file);
            var hash = Convert.ToHexString(await SHA256.HashDataAsync(stream, token));
            if (!hash.Equals(release.Sha256, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException($"{app.Name} installer checksum does not match the published release.");
        }
        if (app.Id == "sysinternals")
        {
            await ValidateSysinternalsArchiveAsync(file, folder, progress, powerShellPath, token);
            return new PreparedApplication(folder, Path.GetFileName(file), InstallCommand(app, Path.GetFileName(file)));
        }
        if (extension == ".zip")
        {
            ZipFile.ExtractToDirectory(file, folder);
            var installers = Directory.GetFiles(folder, "*.msi", SearchOption.AllDirectories);
            if (installers.Length != 1 || Path.GetDirectoryName(installers[0]) != folder)
                throw new InvalidDataException("Paint.NET archive did not contain exactly one top-level MSI installer.");
            File.Delete(file);
            file = installers[0];
        }
        ValidateInstaller(file);
        if (release.Sha256 is null)
        {
            progress.Report($"Checking {app.Name}'s publisher signature.");
            var info = new ProcessStartInfo(powerShellPath) { UseShellExecute = false, CreateNoWindow = true };
            info.Environment["COMPANION_APP_INSTALLER"] = file;
            info.Environment["COMPANION_APP_PUBLISHER"] = app.Publisher;
            foreach (var arg in new[] { "-NoProfile", "-NonInteractive", "-Command",
                "$s=Get-AuthenticodeSignature -LiteralPath $env:COMPANION_APP_INSTALLER; if($s.Status -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch $env:COMPANION_APP_PUBLISHER){throw 'Installer publisher signature could not be verified.'}" })
                info.ArgumentList.Add(arg);
            await OfficePackage.RunAsync(info, token);
        }
        if (app.Id == "chrome")
        {
            var info = new ProcessStartInfo(powerShellPath) { UseShellExecute = false, CreateNoWindow = true };
            info.Environment["COMPANION_APP_INSTALLER"] = file;
            info.Environment["COMPANION_APP_VERSION"] = release.Version;
            foreach (var arg in new[] { "-NoProfile", "-NonInteractive", "-Command", """
                $ErrorActionPreference = 'Stop'
                $installer = New-Object -ComObject WindowsInstaller.Installer
                $database = $installer.OpenDatabase($env:COMPANION_APP_INSTALLER, 0)
                $view = $database.OpenView("SELECT `Value` FROM `Property` WHERE `Property`='ProductVersion'")
                $view.Execute()
                $version = $view.Fetch().StringData(1)
                if ($version -ne $env:COMPANION_APP_VERSION) { throw "Chrome installer version $version does not match the stable release. Refresh and retry." }
                """ })
                info.ArgumentList.Add(arg);
            try { await OfficePackage.RunAsync(info, token); }
            catch (InvalidOperationException ex) { throw new InvalidDataException("Chrome installer version validation failed. Refresh its version and retry.", ex); }
        }
        var name = Path.GetFileName(file);
        var command = InstallCommand(app, name);
        return new PreparedApplication(folder, name, command);
    }

    private static async Task ValidateSysinternalsArchiveAsync(string file, string folder, IProgress<string> progress,
        string powerShellPath, CancellationToken token)
    {
        string[] allowed = [".exe", ".dll", ".sys", ".chm", ".txt"];
        using (var archive = ZipFile.OpenRead(file))
        {
            var entries = archive.Entries.Where(entry => entry.Name.Length > 0).ToArray();
            if (!entries.Any(entry => Path.GetExtension(entry.Name).Equals(".exe", StringComparison.OrdinalIgnoreCase)) ||
                entries.Any(entry => !allowed.Contains(Path.GetExtension(entry.Name), StringComparer.OrdinalIgnoreCase)))
                throw new InvalidDataException("The Sysinternals archive contains no executables or contains unexpected file types.");
        }
        var inspection = Path.Combine(folder, ".signature-verification");
        try
        {
            progress.Report("Checking Microsoft signatures in the Sysinternals archive.");
            ZipFile.ExtractToDirectory(file, inspection);
            var info = new ProcessStartInfo(powerShellPath) { UseShellExecute = false, CreateNoWindow = true };
            info.Environment["COMPANION_SYSINTERNALS_INSPECTION"] = inspection;
            foreach (var arg in new[] { "-NoProfile", "-NonInteractive", "-Command", """
                $ErrorActionPreference = 'Stop'
                $files = @(Get-ChildItem -LiteralPath $env:COMPANION_SYSINTERNALS_INSPECTION -File -Recurse |
                    Where-Object Extension -in '.exe', '.dll', '.sys')
                if ($files.Count -eq 0) { throw 'The Sysinternals archive contains no signed binaries.' }
                foreach ($file in $files) {
                    $signature = Get-AuthenticodeSignature -LiteralPath $file.FullName
                    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
                        throw "Sysinternals publisher signature could not be verified: $($file.Name)"
                    }
                }
                """ })
                info.ArgumentList.Add(arg);
            try { await OfficePackage.RunAsync(info, token); }
            catch (InvalidOperationException ex) { throw new InvalidDataException("Sysinternals publisher signature verification failed.", ex); }
        }
        finally
        {
            if (Directory.Exists(inspection)) Directory.Delete(inspection, recursive: true);
        }
    }

    private static string GetDownloadFileName(HttpResponseMessage response, Uri releaseUrl, string extension)
    {
        var disposition = response.Content.Headers.ContentDisposition;
        var name = disposition?.FileNameStar ?? disposition?.FileName?.Trim('"');
        if (string.IsNullOrWhiteSpace(name))
        {
            var urls = new[] { releaseUrl, response.RequestMessage?.RequestUri };
            name = urls.Where(url => url is not null)
                .Select(url => Uri.UnescapeDataString(url!.Segments.LastOrDefault() ?? ""))
                .FirstOrDefault(candidate => candidate.EndsWith(extension, StringComparison.OrdinalIgnoreCase));
        }
        if (string.IsNullOrWhiteSpace(name) || name is "." or ".." ||
            name.EndsWith(' ') || name.EndsWith('.') ||
            name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
            Regex.IsMatch(name, @"^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(\.|$)", RegexOptions.IgnoreCase) ||
            !name.EndsWith(extension, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException($"The download did not provide a safe {extension} filename.");
        return name;
    }

    public static string InstallCommand(ApplicationDefinition app, string file) =>
        app.Id == "sysinternals"
            ? $"powershell.exe -NoProfile -NonInteractive -Command \"Expand-Archive -LiteralPath '{file}' -DestinationPath 'C:\\SysInternals' -Force -ErrorAction Stop\""
            : Path.GetExtension(file).Equals(".msi", StringComparison.OrdinalIgnoreCase)
            ? $"msiexec.exe /i \"{file}\" /qn /norestart" : $"\"{file}\" {app.SilentArguments}";

    public static void ValidateInstaller(string file)
    {
        using var stream = File.OpenRead(file);
        Span<byte> header = stackalloc byte[8];
        if (stream.Read(header) != header.Length ||
            (Path.GetExtension(file).Equals(".msi", StringComparison.OrdinalIgnoreCase)
                ? !header.SequenceEqual(new byte[] { 0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1 })
                : header[0] != 'M' || header[1] != 'Z'))
            throw new InvalidDataException("Downloaded file is not a Windows installer (it may be an HTML error page).");
        if (Path.GetExtension(file).Equals(".exe", StringComparison.OrdinalIgnoreCase))
        {
            if (stream.Length < 64) throw new InvalidDataException("Downloaded EXE has no Windows PE header.");
            stream.Position = 60;
            using var reader = new BinaryReader(stream);
            var offset = reader.ReadInt32();
            if (offset < 64 || offset > stream.Length - 4) throw new InvalidDataException("Downloaded EXE has an invalid PE header offset.");
            stream.Position = offset;
            if (reader.ReadUInt32() != 0x00004550) throw new InvalidDataException("Downloaded EXE is not a Windows PE executable (possibly a 16-bit application).");
        }
    }
}
