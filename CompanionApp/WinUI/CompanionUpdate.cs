using System.Diagnostics;
using System.Net;
using System.Reflection;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace DeployRCompanion;

// The newest DeployR Companion release published on GitHub. DisplayVersion keeps the tag's digits, such as 0810.
public sealed record CompanionRelease(Version Version, string DisplayVersion, Uri ReleasePage, Uri? Download);

// Reads the running Companion version and the latest GitHub release. Companion only reports a newer release;
// it never downloads or installs one, because it runs elevated and its builds are not code-signed.
public static class CompanionUpdate
{
    public const string Repository = "gwblok/DeployRCompanion";
    public static readonly Uri LatestReleaseApi = new($"https://api.github.com/repos/{Repository}/releases/latest");
    private static readonly Version DevelopmentVersion = new(1, 0, 0, 0);

    // Build-WinUI.ps1 stamps 1.0.YYMM.DDHH. A build without -p:Version (dotnet build) reports 1.0.0.0.
    public static Version CurrentVersion { get; } = Normalize(typeof(CompanionUpdate).Assembly.GetName().Version ?? DevelopmentVersion);

    // The informational version keeps leading zeros (1.0.2701.0810) and adds +commit, which is shown separately.
    private static readonly string informational = typeof(CompanionUpdate).Assembly
        .GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? CurrentVersion.ToString();

    public static string CurrentDisplay => informational.Split('+')[0];

    public static string? CurrentCommit => informational.Split('+') is [_, var commit, ..] && commit.Length >= 7 ? commit[..7] : null;

    public static bool IsDevelopmentBuild => CurrentVersion == DevelopmentVersion;

    public static string Description
    {
        get
        {
            var details = new List<string> { $"DeployR Companion {CurrentDisplay}" };
            if (IsDevelopmentBuild) details.Add("Development build: GitHub update checks are skipped.");
            if (BuildTime(CurrentVersion) is DateTime built) details.Add($"Built {built:yyyy-MM-dd HH}:00 (build computer's local time)");
            if (CurrentCommit is string commit) details.Add($"Commit {commit}");
            return string.Join(Environment.NewLine, details);
        }
    }

    // Decodes the 1.0.YYMM.DDHH build stamp. Returns null for versions that do not follow it.
    public static DateTime? BuildTime(Version version)
    {
        int year = 2000 + version.Build / 100, month = version.Build % 100, day = version.Revision / 100, hour = version.Revision % 100;
        if (version.Major != 1 || version.Minor != 0 || version.Build < 0 || version.Revision < 0 ||
            month is < 1 or > 12 || hour > 23 || day < 1 || day > DateTime.DaysInMonth(year, month)) return null;
        return new DateTime(year, month, day, hour, 0, 0);
    }

    public static Version ParseTag(string tag)
    {
        var match = Regex.Match(tag, @"^[vV]?(\d+\.\d+(?:\.\d+){0,2})$");
        if (!match.Success || !Version.TryParse(match.Groups[1].Value, out var version))
            throw new InvalidDataException($"The latest GitHub release tag '{tag}' is not a version number.");
        return Normalize(version);
    }

    public static bool IsNewer(CompanionRelease release, Version current) => release.Version > Normalize(current);

    // Returns null when the repository has no published release yet (GitHub answers 404).
    public static async Task<CompanionRelease?> GetLatestAsync(CancellationToken token)
    {
        // Redirects are refused so the answer always comes from api.github.com.
        using var http = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false })
        {
            Timeout = TimeSpan.FromSeconds(15), MaxResponseContentBufferSize = 1024 * 1024
        };
        http.DefaultRequestHeaders.UserAgent.ParseAdd($"DeployRCompanion/{CurrentVersion}");
        http.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
        using var response = await http.GetAsync(LatestReleaseApi, token);
        if (response.StatusCode == HttpStatusCode.NotFound) return null;
        if (response.StatusCode is HttpStatusCode.Forbidden or HttpStatusCode.TooManyRequests)
            throw new HttpRequestException($"GitHub refused the request (HTTP {(int)response.StatusCode}). GitHub allows 60 unauthenticated " +
                "requests per hour from each IP address; the check runs again on the next launch.", null, response.StatusCode);
        if (!response.IsSuccessStatusCode)
            throw new HttpRequestException($"GitHub returned HTTP {(int)response.StatusCode} for the latest release.", null, response.StatusCode);
        return ReadRelease(await response.Content.ReadAsStringAsync(token));
    }

    public static CompanionRelease ReadRelease(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.TryGetProperty("draft", out var draft) && draft.ValueKind == JsonValueKind.True ||
                root.TryGetProperty("prerelease", out var preview) && preview.ValueKind == JsonValueKind.True)
                throw new InvalidDataException("GitHub returned a draft or preview release as the latest release.");
            var tag = root.GetProperty("tag_name").GetString() ?? "";
            var version = ParseTag(tag);
            var display = tag.TrimStart('v', 'V');
            var page = RequireReleaseUrl(root.GetProperty("html_url").GetString(), "/releases/");
            Uri? download = null;
            if (root.TryGetProperty("assets", out var assets) && assets.ValueKind == JsonValueKind.Array)
            {
                // Build-WinUI.ps1 names the portable release DeployRCompanion-<version>-win-x64.zip.
                var expected = $"DeployRCompanion-{display}-win-x64.zip";
                var matches = assets.EnumerateArray()
                    .Where(asset => string.Equals(asset.GetProperty("name").GetString(), expected, StringComparison.OrdinalIgnoreCase)).ToArray();
                if (matches.Length == 1)
                    download = RequireReleaseUrl(matches[0].GetProperty("browser_download_url").GetString(), "/releases/download/");
            }
            return new CompanionRelease(version, display, page, download);
        }
        catch (Exception exception) when (exception is JsonException or KeyNotFoundException or InvalidOperationException)
        {
            throw new InvalidDataException($"GitHub's latest release information could not be read: {exception.Message}", exception);
        }
    }

    // Companion opens these links in the browser, so only this repository's release pages on github.com are accepted.
    private static Uri RequireReleaseUrl(string? text, string path)
    {
        if (!Uri.TryCreate(text, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps || uri.UserInfo.Length > 0 ||
            !uri.IsDefaultPort || !string.Equals(uri.Host, "github.com", StringComparison.OrdinalIgnoreCase) ||
            !uri.AbsolutePath.StartsWith($"/{Repository}{path}", StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException($"GitHub returned an unexpected release link: {text}");
        return uri;
    }

    public static Version? ReadFileVersion(string path)
    {
        try
        {
            if (!Path.IsPathFullyQualified(path) || !File.Exists(path)) return null;
            var info = FileVersionInfo.GetVersionInfo(path);
            return new Version(info.FileMajorPart, info.FileMinorPart, info.FileBuildPart, info.FilePrivatePart);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or ArgumentException) { return null; }
    }

    // A saved Scheduled Task keeps running the runner copy installed when it was saved, so a Companion update does not
    // reach it. Returns a warning when that copy is missing or older than the runner bundled with this build.
    public static string? RunnerWarning(Version? installed, Version? bundled)
    {
        if (bundled is null || Normalize(bundled) == DevelopmentVersion) return null;
        if (installed is null)
            return "The installed automation runner is missing or unreadable. Select Edit task and save to reinstall it, then verify SYSTEM again.";
        return Normalize(installed) < Normalize(bundled)
            ? $"This task uses automation runner {installed}, older than the {bundled} runner in this Companion build. Select Edit task and save to use the new runner, then verify SYSTEM again."
            : null;
    }

    private static Version Normalize(Version version) =>
        new(version.Major, version.Minor, Math.Max(version.Build, 0), Math.Max(version.Revision, 0));
}
