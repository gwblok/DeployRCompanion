using System.Security.Cryptography;
using System.Text;

namespace DeployRCompanion;

public static class ContentStorage
{
    public sealed record PreparedStifleRContent(string Folder, string InstallerHash, string SettingsHash, string? PreviousFolder);

    public static void DeleteWinPEScratch(string dataRoot, string scratchRoot)
    {
        var full = Path.GetFullPath(scratchRoot);
        var parent = Path.GetFullPath(Path.Combine(dataRoot, "Temp"));
        var name = Path.GetFileName(full);
        if (!string.Equals(Path.GetDirectoryName(full), parent, StringComparison.OrdinalIgnoreCase) ||
            !name.StartsWith("WinPE-", StringComparison.Ordinal) ||
            !Guid.TryParseExact(name[6..], "N", out _))
            throw new InvalidDataException("The temporary WinPE folder is not an owned operation folder.");
        for (var directory = new DirectoryInfo(full); directory is not null; directory = directory.Parent)
        {
            if (directory.Exists && (directory.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new IOException($"Temporary WinPE storage cannot use a symbolic link or junction: {directory.FullName}");
        }
        if (File.Exists(full)) throw new IOException($"Temporary WinPE storage is not a directory: {full}");
        if (Directory.Exists(full)) Directory.Delete(full, recursive: true);
    }

    public static async Task<PreparedStifleRContent> PrepareStifleRAsync(string source, string version, string expectedHash,
        string settings, string applicationsRoot, string tempRoot, bool replaceExisting, CancellationToken token)
    {
        if (!Path.IsPathFullyQualified(source) || !Path.IsPathFullyQualified(applicationsRoot) || !Path.IsPathFullyQualified(tempRoot) ||
            !Version.TryParse(version, out _) || version.Any(character => !char.IsAsciiDigit(character) && character != '.'))
            throw new InvalidDataException("StifleR preparation requires absolute paths and a numeric client version.");
        var folder = Path.GetFullPath(Path.Combine(applicationsRoot, "StifleR Client", version));
        var operation = Path.GetFullPath(Path.Combine(tempRoot, $"StifleRClient-{Guid.NewGuid():N}"));
        if (operation.StartsWith(folder + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Temporary staging must be outside the prepared client version folder.");
        var staged = Path.Combine(operation, "Content");
        var previous = Path.Combine(operation, "Previous");
        var retainPrevious = false;
        try
        {
            Directory.CreateDirectory(staged);
            token.ThrowIfCancellationRequested();
            var installer = Path.Combine(staged, "StifleR-ClientApp-x64.msi");
            await Task.Run(() => File.Copy(source, installer, false), token);
            string installerHash;
            await using (var stream = File.OpenRead(installer))
                installerHash = Convert.ToHexString(await SHA256.HashDataAsync(stream, token));
            if (!string.Equals(installerHash, expectedHash, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("The client MSI changed while copying. Prepare again.");
            await File.WriteAllTextAsync(Path.Combine(staged, "StifleRClient.2psImport"), settings, new UTF8Encoding(false), token);
            var settingsHash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(settings)));
            token.ThrowIfCancellationRequested();
            Directory.CreateDirectory(Path.GetDirectoryName(folder) ?? throw new InvalidDataException("Missing application parent folder."));
            if (Directory.Exists(folder))
            {
                if (!replaceExisting) throw new IOException("Prepared content already exists. Review and confirm replacement.");
                Directory.Move(folder, previous);
                retainPrevious = true;
            }
            try { Directory.Move(staged, folder); }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
            {
                if (Directory.Exists(previous))
                {
                    try
                    {
                        Directory.Move(previous, folder);
                        retainPrevious = false;
                    }
                    catch (Exception recovery) when (recovery is IOException or UnauthorizedAccessException)
                    {
                        retainPrevious = true;
                        throw new IOException($"Could not replace or restore the prepared client folder. Previous files are retained at {previous}.",
                            new AggregateException(exception, recovery));
                    }
                }
                throw;
            }
            retainPrevious = Directory.Exists(previous);
            return new(folder, installerHash, settingsHash, retainPrevious ? previous : null);
        }
        finally
        {
            if (!retainPrevious && Directory.Exists(operation)) Directory.Delete(operation, true);
        }
    }

    public static string Resolve(string sourceRepo, bool localServer, string subfolder, string fallback, Action<string> log)
    {
        if (localServer && !string.IsNullOrWhiteSpace(sourceRepo))
        {
            try
            {
                if (!Path.IsPathFullyQualified(sourceRepo) || !Directory.Exists(sourceRepo))
                    throw new DirectoryNotFoundException($"SourceRepo does not exist: {sourceRepo}");
                var destination = Path.Combine(sourceRepo, subfolder);
                Directory.CreateDirectory(destination);
                using (var probe = new FileStream(Path.Combine(destination, $".companion-{Guid.NewGuid():N}.tmp"),
                    FileMode.CreateNew, FileAccess.Write, FileShare.None, 1, FileOptions.DeleteOnClose))
                    probe.WriteByte(0);
                log($"Storage: using SourceRepo at {destination}");
                return destination;
            }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or
                System.Security.SecurityException or ArgumentException or NotSupportedException)
            {
                log($"WARNING: SourceRepo unavailable: {exception.Message}. Using ProgramData at {fallback}.");
            }
        }
        else
            log($"Storage: using ProgramData at {fallback} ({(localServer ? "SourceRepo is not configured" : "not running on the selected DeployR server")}).");
        Directory.CreateDirectory(fallback);
        return fallback;
    }
}
