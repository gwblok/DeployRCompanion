using System.Diagnostics;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace DeployRCompanion;

public sealed record ApplicationDefinition(string Id, string Name, string[] Architectures,
    string? Repository, string SilentArguments, string Publisher, bool Localized = false);

public sealed record ApplicationRelease(string Version, Uri Url, string? Sha256 = null);
public sealed record PreparedApplication(string Folder, string InstallerFile, string InstallationCommand);

public static class ApplicationPackage
{
    public static readonly string[] Languages = ["en-US", "de", "fr", "es-ES"];
    public static readonly ApplicationDefinition[] Catalog =
    [
        new("firefox", "Firefox", ["x64", "x86"], null, "", "Mozilla", true),
        new("thunderbird", "Thunderbird", ["x64", "x86"], null, "", "Mozilla", true),
        new("notepad-plus-plus", "Notepad++", ["x64", "x86"], "notepad-plus-plus/notepad-plus-plus", "/S", "Don Ho|Notepad"),
        new("vlc", "VLC Media Player", ["x64", "x86"], null, "/L=1033 /S", "VideoLAN"),
        new("7zip", "7-Zip", ["x64", "x86"], "ip7z/7zip", "", "Igor Pavlov"),
        new("jiffshot", "Jiffshot", ["x64", "arm64"], "Devolutions/jiffshot", "", "Devolutions"),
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
        var source = app.Repository is not null ? $"https://api.github.com/repos/{app.Repository}/releases/latest"
            : app.Id is "firefox" or "thunderbird" ? $"https://product-details.mozilla.org/1.0/{app.Id}_versions.json"
            : app.Id == "vscode" ? $"https://update.code.visualstudio.com/api/update/win32-{settings.Architecture}/stable/latest"
            : "https://download.videolan.org/pub/videolan/vlc/last/";
        using var response = await GetAsync(http, app, new Uri(source), token);
        return ReadRelease(app, settings, await response.Content.ReadAsStringAsync(token));
    }

    public static ApplicationRelease ReadRelease(ApplicationDefinition app, ApplicationSettings settings, string content)
    {
        string version;
        Uri url;
        string? hash = null;
        if (app.Id == "vlc")
        {
            var match = Regex.Match(content, @"vlc-(\d+(?:\.\d+){1,3})\.tar\.xz");
            if (!match.Success) throw new InvalidDataException("VideoLAN's release directory did not identify the latest version.");
            version = match.Groups[1].Value;
            var arch = settings.Architecture == "x64" ? "win64" : "win32";
            url = new Uri($"https://download.videolan.org/pub/videolan/vlc/{version}/{arch}/vlc-{version}-{arch}.exe");
        }
        else
        {
            using var json = JsonDocument.Parse(content);
            var root = json.RootElement;
            if (app.Id is "firefox" or "thunderbird")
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
                version = root.GetProperty("tag_name").GetString()!.TrimStart('v');
                ParseVersion(version);
                var arch = Regex.Escape(settings.Architecture);
                var v = Regex.Escape(version);
                var pattern = app.Id switch
                {
                    "notepad-plus-plus" => $@"^npp\.{v}\.Installer{(settings.Architecture == "x64" ? @"\.x64" : "")}\.exe$",
                    "7zip" => $@"^7z\d+{(settings.Architecture == "x64" ? "-x64" : "")}\.msi$",
                    "jiffshot" => $@"^Devolutions\.Jiffshot-windows-{arch}-.+\.msi$",
                    "paintdotnet" => $@"^paint\.net\.{v}\.winmsi\.{arch}\.zip$",
                    "obs" => $@"^OBS-Studio-.+-Windows-{arch}-Installer\.exe$",
                    _ => throw new InvalidDataException($"Unsupported application: {app.Name}.")
                };
                var assets = root.GetProperty("assets").EnumerateArray()
                    .Where(asset => Regex.IsMatch(asset.GetProperty("name").GetString()!, pattern, RegexOptions.IgnoreCase)).ToArray();
                if (assets.Length != 1) throw new InvalidDataException($"No unique {settings.Architecture} installer was found for {app.Name} {version}.");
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
                : ["update.code.visualstudio.com", "vscode.download.prss.microsoft.com", "az764295.vo.msecnd.net"];
        if (uri.Scheme != Uri.UriSchemeHttps || uri.UserInfo.Length > 0 || !hosts.Contains(uri.Host, StringComparer.OrdinalIgnoreCase))
            throw new InvalidDataException($"Unexpected {app.Name} download URL: {uri.Host}.");
    }

    private static async Task<HttpResponseMessage> GetAsync(HttpClient http, ApplicationDefinition app, Uri url, CancellationToken token)
    {
        for (var redirect = 0; redirect < 6; redirect++)
        {
            ValidateUrl(app, url);
            var response = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, token);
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
        var extension = app.Id == "paintdotnet" ? ".zip" : app.Id is "firefox" or "thunderbird" or "7zip" or "jiffshot" ? ".msi" : ".exe";
        progress.Report($"Downloading {app.Name} {release.Version} to {folder}.");
        string file;
        using (var response = await GetAsync(http, app, release.Url, token))
        {
            var downloadName = GetDownloadFileName(response, release.Url, extension);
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
        var name = Path.GetFileName(file);
        var command = InstallCommand(app, name);
        return new PreparedApplication(folder, name, command);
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
        Path.GetExtension(file).Equals(".msi", StringComparison.OrdinalIgnoreCase)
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
