using System.Diagnostics;
using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Xml;
using System.Xml.Linq;

namespace DeployRCompanion;

public sealed record OfficeReleaseNote(Version Build, string Title, string Notes, Uri Source);
public sealed record OfficeChangelog(OfficeReleaseNote[] Releases, bool IncludesOnlineBuild, bool CoversUploadedBuild);

public static class OfficePackage
{
    public static Uri ReleaseNotesUri(string channel)
    {
        var page = channel.ToLowerInvariant() switch
        {
            "current" or "monthly" => "current-channel",
            "currentpreview" or "insiderslow" or "firstreleasecurrent" or "insiders" => "current-channel-preview",
            "monthlyenterprise" => "monthly-enterprise-channel",
            "semiannual" or "deferred" or "broad" => "semi-annual-enterprise-channel",
            "semiannualpreview" or "firstreleasedeferred" or "targeted" => "semi-annual-enterprise-channel-preview",
            _ => throw new InvalidDataException($"Release notes are not supported for Office channel '{channel}'.")
        };
        return new Uri($"https://learn.microsoft.com/en-us/officeupdates/{page}");
    }

    public static async Task<OfficeChangelog> GetChangelogAsync(string channel, Version uploaded, Version online, CancellationToken token)
    {
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(30), MaxResponseContentBufferSize = 2_000_000 };
        using var response = await http.GetAsync(ReleaseNotesUri(channel).AbsoluteUri + "?accept=text/markdown", token);
        response.EnsureSuccessStatusCode();
        if (response.Content.Headers.ContentType?.MediaType != "text/markdown")
            throw new InvalidDataException("Microsoft's release-notes response was not Markdown. Open the official release notes to review this build.");
        return ReadChangelog(await response.Content.ReadAsStringAsync(token), channel, uploaded, online);
    }

    public static OfficeChangelog ReadChangelog(string markdown, string channel, Version uploaded, Version online)
    {
        if (online <= uploaded) throw new InvalidDataException("The online Office build must be newer than the uploaded build.");
        if (markdown.Length > 2_000_000) throw new InvalidDataException("Microsoft's release notes exceed the supported size.");
        var source = ReleaseNotesUri(channel);
        var headings = Regex.Matches(markdown, @"(?m)^## (?<title>[^\r\n]+)\r?$");
        var releases = new List<OfficeReleaseNote>();
        for (var index = 0; index < headings.Count; index++)
        {
            var heading = headings[index];
            if (!heading.Groups["title"].Value.StartsWith("Version ", StringComparison.Ordinal)) continue;
            var start = heading.Index + heading.Length;
            var end = index + 1 < headings.Count ? headings[index + 1].Index : markdown.Length;
            var section = markdown[start..end];
            var metadata = Regex.Match(section, @"(?m)^[*_]?Version \d{4} \(Build (?<build>\d+\.\d+(?:\.\d+){0,2})\)[*_]?[ \t]*\r?$");
            if (!metadata.Success) throw new InvalidDataException($"Microsoft's release notes have no build number for '{heading.Groups["title"].Value}'.");
            var buildText = metadata.Groups["build"].Value;
            var build = ParseBuild(buildText.Count(character => character == '.') == 1 ? "16.0." + buildText : buildText);
            var notes = section[(metadata.Index + metadata.Length)..].Trim();
            notes = Regex.Replace(notes, @"(?m)^#{3,6}\s+", "");
            notes = Regex.Replace(notes, @"\[([^\]]+)\]\([^)]+\)", "$1");
            notes = WebUtility.HtmlDecode(notes.Replace("**", "").Replace("__", ""));
            if (notes.Length == 0) notes = "Microsoft has not provided change details for this release.";
            var title = heading.Groups["title"].Value.Trim();
            var anchor = Regex.Replace(Regex.Replace(title.ToLowerInvariant(), @"[^a-z0-9 -]", ""), @"\s+", "-");
            releases.Add(new(build, title, notes, new Uri(source.AbsoluteUri + "#" + anchor)));
        }
        if (releases.Count == 0) throw new InvalidDataException("Microsoft's release notes did not contain recognizable version sections.");
        return new(
            releases.Where(release => release.Build > uploaded && release.Build <= online)
                .OrderByDescending(release => release.Build).ToArray(),
            releases.Any(release => release.Build == online),
            releases.Any(release => release.Build <= uploaded));
    }

    public static async Task<Version> GetAvailableBuildAsync(XDocument configuration, CancellationToken token)
    {
        var add = configuration.Root!.Element("Add")!;
        var pinned = (string?)add.Attribute("Version");
        if (!string.IsNullOrWhiteSpace(pinned)) return ParseBuild(pinned);
        return await GetLatestBuildAsync(configuration, token);
    }

    public static async Task<Version> GetLatestBuildAsync(XDocument configuration, CancellationToken token)
    {
        var channel = (string?)configuration.Root!.Element("Add")!.Attribute("Channel") ?? "Current";
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
        var json = await http.GetStringAsync("https://clients.config.office.net/releases/v1.0/OfficeReleases", token);
        return ReadAvailableBuild(json, channel);
    }

    public static Version ReadAvailableBuild(string json, string channel)
    {
        using var releases = JsonDocument.Parse(json);
        var matches = releases.RootElement.EnumerateArray().Where(release =>
            release.GetProperty("channelId").GetString()?.Equals(channel, StringComparison.OrdinalIgnoreCase) == true ||
            release.GetProperty("alternateNames").EnumerateArray().Any(alias =>
                alias.GetString()?.Equals(channel, StringComparison.OrdinalIgnoreCase) == true)).ToArray();
        if (matches.Length != 1) throw new InvalidDataException($"Microsoft's release metadata did not identify channel '{channel}'.");
        return ParseBuild(matches[0].GetProperty("latestVersion").GetString());
    }

    internal static Version ParseBuild(string? value)
    {
        if (!Version.TryParse(value, out var build) || build.Build < 0 || build.Revision < 0)
            throw new InvalidDataException($"Invalid Office build number: '{value}'.");
        return build;
    }

    public static XDocument CreateConfiguration(string product, IEnumerable<string> additionalProducts,
        string architecture, string channel, string language, string additionalLanguages,
        IEnumerable<string> excludedApps, string company, bool removeMsi, bool showUi, bool acceptEula)
    {
        var languages = SplitIds(string.Join(",", new[] { language, additionalLanguages }))
            .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        if (languages.Length == 0) throw new InvalidDataException("Select an Office language.");
        if (languages.Contains("MatchInstalled", StringComparer.OrdinalIgnoreCase))
            throw new InvalidDataException("MatchInstalled cannot be used to download Office. Select explicit language IDs.");
        var exclusions = excludedApps.Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        var products = new[] { product }.Concat(additionalProducts).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        if (products.Any(id => id.StartsWith("Visio", StringComparison.OrdinalIgnoreCase) || id.StartsWith("Project", StringComparison.OrdinalIgnoreCase)) &&
            languages.Any(id => new[] { "en-GB", "fr-CA", "es-MX" }.Contains(id, StringComparer.OrdinalIgnoreCase)))
            throw new InvalidDataException("Visio and Project do not support en-GB, fr-CA, or es-MX. Choose languages supported by all selected products.");
        var add = new XElement("Add", new XAttribute("OfficeClientEdition", architecture), new XAttribute("Channel", channel));
        foreach (var productId in products)
        {
            var productElement = new XElement("Product", new XAttribute("ID", productId));
            foreach (var languageId in languages)
                productElement.Add(new XElement("Language", new XAttribute("ID", languageId)));
            // Exclusions belong to the suite; OneDrive also accompanies standalone products.
            foreach (var app in exclusions.Where(app => productId == product || app is "OneDrive" or "Groove"))
                productElement.Add(new XElement("ExcludeApp", new XAttribute("ID", app)));
            add.Add(productElement);
        }
        var configuration = new XElement("Configuration", add,
            new XElement("Display", new XAttribute("Level", showUi ? "Full" : "None"),
                new XAttribute("AcceptEULA", acceptEula ? "TRUE" : "FALSE")));
        if (removeMsi) configuration.Add(new XElement("RemoveMSI"));
        if (!string.IsNullOrWhiteSpace(company))
            configuration.Add(new XElement("AppSettings",
                new XElement("Setup", new XAttribute("Name", "Company"), new XAttribute("Value", company.Trim()))));
        return new XDocument(configuration);
    }

    private static string[] SplitIds(string value)
    {
        var ids = value.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (ids.Any(id => !Regex.IsMatch(id, @"^[A-Za-z0-9-]+$")))
            throw new InvalidDataException("Language IDs may contain only letters, numbers, and hyphens.");
        return ids;
    }

    public static XDocument ReadConfiguration(string xml)
    {
        using var reader = XmlReader.Create(new StringReader(xml), new XmlReaderSettings
        {
            DtdProcessing = DtdProcessing.Prohibit,
            XmlResolver = null,
            MaxCharactersInDocument = 2_000_000
        });
        var document = XDocument.Load(reader);
        var root = document.Root;
        if (root?.Name != "Configuration" || root.Elements("Add").Count() != 1)
            throw new InvalidDataException("The XML must contain a Configuration root and exactly one Add element.");
        var add = root.Element("Add")!;
        if (!add.Elements("Product").Any() || add.Elements("Product").Any(product =>
            string.IsNullOrWhiteSpace((string?)product.Attribute("ID")) ||
            !product.Elements("Language").Any(language => !string.IsNullOrWhiteSpace((string?)language.Attribute("ID")))))
            throw new InvalidDataException("Each Office product must have an ID and at least one language.");
        // The downloaded package must be self-contained, not refer to an original network source.
        add.Attribute("SourcePath")?.Remove();
        add.Attribute("DownloadPath")?.Remove();
        return document;
    }

    public static async Task<string> PrepareAsync(string root, XDocument configuration,
        IProgress<string> progress, CancellationToken token)
    {
        if (!Path.IsPathFullyQualified(root)) throw new InvalidDataException("Office working folder must be an absolute path.");
        var work = Path.Combine(root, $"{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}");
        var content = Path.Combine(work, "content");
        var tool = Path.Combine(work, "tool");
        Directory.CreateDirectory(content);
        Directory.CreateDirectory(tool);
        var installXml = Path.Combine(content, "configuration.xml");
        await File.WriteAllTextAsync(installXml, configuration.ToString(), new UTF8Encoding(false), token);
        var downloadConfiguration = new XDocument(configuration);
        downloadConfiguration.Root!.Element("Add")!.SetAttributeValue("SourcePath", content);
        var downloadXml = Path.Combine(work, "download.xml");
        await File.WriteAllTextAsync(downloadXml, downloadConfiguration.ToString(), new UTF8Encoding(false), token);
        progress.Report($"Working folder: {work}\nFinding the latest Office Deployment Tool on Microsoft.com.");
        using var http = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false }) { Timeout = TimeSpan.FromMinutes(10) };
        using var page = await GetMicrosoftAsync(http, new Uri("https://www.microsoft.com/en-us/download/details.aspx?id=49117"), token);
        var html = await page.Content.ReadAsStringAsync(token);
        var matches = Regex.Matches(WebUtility.HtmlDecode(html),
            @"https://download\.microsoft\.com/download/[^""'\s<>]+/officedeploymenttool_[^""'\s<>/]+\.exe",
            RegexOptions.IgnoreCase).Select(match => match.Value).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        if (matches.Length != 1) throw new InvalidDataException("Microsoft's download page did not contain exactly one Office Deployment Tool download link.");
        var installer = Path.Combine(work, "officedeploymenttool.exe");
        progress.Report($"Working folder: {work}\nDownloading the Office Deployment Tool.");
        using (var response = await GetMicrosoftAsync(http, new Uri(matches[0]), token))
        await using (var source = await response.Content.ReadAsStreamAsync(token))
        await using (var target = new FileStream(installer, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            await source.CopyToAsync(target, token);

        progress.Report($"Working folder: {work}\nChecking Microsoft's digital signature.");
        await RequireMicrosoftSignatureAsync(installer, "Office Deployment Tool", token);
        progress.Report($"Working folder: {work}\nExtracting the Office Deployment Tool.");
        var extract = new ProcessStartInfo(installer) { WorkingDirectory = tool, UseShellExecute = false, CreateNoWindow = true };
        extract.ArgumentList.Add("/quiet");
        extract.ArgumentList.Add($"/extract:{tool}");
        await RunAsync(extract, token);
        var setup = Path.Combine(tool, "setup.exe");
        if (!File.Exists(setup)) throw new FileNotFoundException("The Office Deployment Tool did not extract setup.exe.", setup);
        File.Copy(setup, Path.Combine(content, "setup.exe"));
        // setup.exe runs here as administrator and is later published to clients, so check the copy that is actually used.
        await RequireMicrosoftSignatureAsync(Path.Combine(content, "setup.exe"), "Office setup.exe", token);
        progress.Report($"Working folder: {work}\nDownloading Office content. This can take a long time.");
        var download = new ProcessStartInfo(Path.Combine(content, "setup.exe"))
        {
            WorkingDirectory = content, UseShellExecute = false, CreateNoWindow = true
        };
        download.ArgumentList.Add("/download");
        download.ArgumentList.Add(downloadXml);
        await RunAsync(download, token);
        var officeFolder = Path.Combine(content, "Office");
        if (!Directory.Exists(officeFolder) || !Directory.EnumerateFiles(officeFolder, "*", SearchOption.AllDirectories).Any())
            throw new InvalidDataException($"Office setup completed without downloaded content in {officeFolder}.");
        return content;
    }

    internal static async Task RequireMicrosoftSignatureAsync(string path, string name, CancellationToken token)
    {
        var signature = new ProcessStartInfo("pwsh.exe") { CreateNoWindow = true, UseShellExecute = false };
        signature.Environment["COMPANION_OFFICE_FILE"] = path;
        signature.Environment["COMPANION_OFFICE_NAME"] = name;
        foreach (var arg in new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-Command",
            "$s = Get-AuthenticodeSignature -LiteralPath $env:COMPANION_OFFICE_FILE; if ($s.Status -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch '(^|,\\s*)O=Microsoft Corporation(,|$)') { throw \"$env:COMPANION_OFFICE_NAME signature is not valid or not signed by Microsoft.\" }" })
            signature.ArgumentList.Add(arg);
        await RunAsync(signature, token);
    }

    private static async Task<HttpResponseMessage> GetMicrosoftAsync(HttpClient client, Uri uri, CancellationToken token)
    {
        for (var redirects = 0; redirects < 6; redirects++)
        {
            if (uri.Scheme != Uri.UriSchemeHttps ||
                !(uri.Host.Equals("www.microsoft.com", StringComparison.OrdinalIgnoreCase) ||
                  uri.Host.Equals("download.microsoft.com", StringComparison.OrdinalIgnoreCase)))
                throw new InvalidDataException($"Unexpected Office download host: {uri.Host}");
            var response = await client.GetAsync(uri, HttpCompletionOption.ResponseHeadersRead, token);
            if ((int)response.StatusCode is >= 300 and < 400)
            {
                var location = response.Headers.Location;
                response.Dispose();
                if (location is null) throw new InvalidDataException("The Office download redirect has no destination.");
                uri = new Uri(uri, location);
                continue;
            }
            response.EnsureSuccessStatusCode();
            return response;
        }
        throw new InvalidDataException("Too many redirects while downloading the Office Deployment Tool.");
    }

    internal static async Task RunAsync(ProcessStartInfo info, CancellationToken token)
    {
        using var process = Process.Start(info) ?? throw new IOException($"Could not start {info.FileName}.");
        try { await process.WaitForExitAsync(token); }
        catch (OperationCanceledException)
        {
            if (!process.HasExited) { process.Kill(entireProcessTree: true); await process.WaitForExitAsync(); }
            throw;
        }
        if (process.ExitCode != 0) throw new InvalidOperationException($"{Path.GetFileName(info.FileName)} failed with exit code {process.ExitCode}.");
    }
}
