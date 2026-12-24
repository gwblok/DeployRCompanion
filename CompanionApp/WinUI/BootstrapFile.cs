using System.Security.Cryptography;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace DeployRCompanion;

public sealed record BootstrapVariable(string Name, string Value);

/// <summary>
/// Reads and safely replaces the DeployR client's Bootstrap.json, which the server adds to each boot image it generates.
/// The file can hold a passcode, so the app edits it directly: worker requests and logs are kept on disk.
/// </summary>
public sealed partial class BootstrapFile
{
    private static readonly JsonSerializerOptions WriteOptions = new()
    {
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };

    private readonly JsonObject root;
    private readonly string variablesKey;
    private readonly string hash;

    public static string DefaultPath => System.IO.Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"2Pint Software\DeployR\Client\Bootstrap.json");

    public string Path { get; }
    public IReadOnlyList<BootstrapVariable> Variables { get; }

    private BootstrapFile(string path, byte[] bytes)
    {
        Path = path;
        hash = Convert.ToHexString(SHA256.HashData(bytes));
        using var reader = new StreamReader(new MemoryStream(bytes), Encoding.UTF8);
        try
        {
            root = JsonNode.Parse(reader.ReadToEnd()) as JsonObject
                ?? throw new InvalidDataException($"{path} does not contain a JSON object.");
            // Reading every property also detects duplicate names, which would otherwise be lost on save.
            variablesKey = root.Select(entry => entry.Key).ToArray()
                .FirstOrDefault(key => key.Equals("Variables", StringComparison.OrdinalIgnoreCase)) ?? "Variables";
            Variables = root[variablesKey] switch
            {
                null => [],
                JsonObject variables => variables.Select(entry => new BootstrapVariable(entry.Key, TextOf(entry.Value))).ToArray(),
                _ => throw new InvalidDataException($"'Variables' in {path} is not a JSON object.")
            };
        }
        catch (Exception exception) when (exception is JsonException or ArgumentException)
        {
            throw new InvalidDataException($"{path} is not valid JSON. Correct it before editing it here. {exception.Message}", exception);
        }
    }

    public static BootstrapFile Read(string path)
    {
        if (!File.Exists(path)) throw new FileNotFoundException($"Bootstrap.json was not found at {path}.", path);
        return new BootstrapFile(path, File.ReadAllBytes(path));
    }

    public string Value(string name) =>
        Variables.FirstOrDefault(item => item.Name.Equals(name, StringComparison.OrdinalIgnoreCase))?.Value ?? "";

    public static bool IsSecret(string name) => SecretPattern().IsMatch(name);

    public static string? ValidateName(string name) =>
        name.StartsWith('_') ? $"'{name}' is read-only in DeployR and cannot be set in Bootstrap.json."
        : NamePattern().IsMatch(name) ? null
        : $"'{name}' is not a valid variable name. Use letters, digits, underscores, or hyphens, starting with a letter.";

    /// <summary>Returns the first problem with the edited variables, or null when they can be saved.</summary>
    public static string? Validate(IReadOnlyList<BootstrapVariable> variables)
    {
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (name, value) in variables)
        {
            if (ValidateName(name) is { } invalid) return invalid;
            if (!names.Add(name)) return $"The variable '{name}' is listed more than once.";
            if (string.IsNullOrWhiteSpace(value)) return $"Enter a value for {name}, or remove it.";
            if (name.Equals("DeployRHost", StringComparison.OrdinalIgnoreCase) &&
                (!Uri.TryCreate(value, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps || uri.UserInfo.Length > 0))
                return "DeployRHost must be a full HTTPS address, for example https://deployr.contoso.com:7281.";
            if (BootstrapVariableCatalog.Find(name)?.Kind == BootstrapValueKind.Number && !(int.TryParse(value, out var number) && number >= 0))
                return $"{name} must be a whole number.";
            if (name.Equals("TSID", StringComparison.OrdinalIgnoreCase) && !IsTaskSequenceId(value))
                return "TSID must be a task sequence GUID followed by a version, for example e968c49f-b3dc-4f0d-979d-292ed8ffc36a:1.";
        }
        return null;
    }

    /// <summary>Backs up the current file, then replaces it. Untouched values and unknown settings keep their JSON types.</summary>
    /// <returns>The backup path.</returns>
    public string Save(IReadOnlyList<BootstrapVariable> variables, string backupFolder)
    {
        if (Validate(variables) is { } problem) throw new InvalidDataException(problem);
        // Other programs, such as DeployR, cannot write to the file from this check until it is replaced.
        using var guard = new FileStream(Path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
        var current = new byte[guard.Length];
        guard.ReadExactly(current);
        if (Convert.ToHexString(SHA256.HashData(current)) != hash)
            throw new IOException("Bootstrap.json changed after it was opened. Nothing was saved; open it again and repeat your changes.");

        var original = root[variablesKey] as JsonObject;
        var updated = new JsonObject();
        foreach (var (name, value) in variables)
        {
            var existing = original is not null && original.TryGetPropertyValue(name, out var node) ? node : null;
            var unchanged = Variables.Any(item => item.Name == name && item.Value == value);
            updated[name] = unchanged ? existing?.DeepClone() : JsonValue.Create(value);
        }
        var output = (JsonObject)root.DeepClone();
        output[variablesKey] = updated;

        Directory.CreateDirectory(backupFolder);
        var backup = System.IO.Path.Combine(backupFolder, $"Bootstrap-{DateTime.Now:yyyyMMdd-HHmmss-fff}.json");
        using (var stream = new FileStream(backup, FileMode.CreateNew, FileAccess.Write)) stream.Write(current);

        // Replace the file in one step so DeployR never reads half of it; File.Replace also keeps its permissions.
        var temporary = Path + $".{Guid.NewGuid():N}.tmp";
        try
        {
            File.WriteAllText(temporary, output.ToJsonString(WriteOptions), new UTF8Encoding(false));
            File.Replace(temporary, Path, null);
        }
        finally { File.Delete(temporary); }
        return backup;
    }

    /// <summary>
    /// Returns the value to save for a text field. An untouched field keeps its exact value, which the text box may show
    /// differently; spaces around an edited documented value are typing mistakes, but can be intended in a custom one.
    /// </summary>
    public static string EditedValue(string original, string shown, string text, bool documented) =>
        text == shown ? original : documented ? text.Trim() : text;

    private static bool IsTaskSequenceId(string value)
    {
        var parts = value.Split(':');
        return parts.Length is 1 or 2 && Guid.TryParseExact(parts[0], "D", out var id) && id != Guid.Empty &&
            (parts.Length == 1 || int.TryParse(parts[1], out var version) && version > 0);
    }

    private static string TextOf(JsonNode? node) =>
        node is JsonValue value && value.TryGetValue<string>(out var text) ? text : node?.ToJsonString() ?? "";

    [GeneratedRegex(@"\A[A-Za-z][A-Za-z0-9_-]{0,127}\z")]
    private static partial Regex NamePattern();

    [GeneratedRegex("pass(code|word|phrase)|pwd|secret|token|api_?key", RegexOptions.IgnoreCase)]
    private static partial Regex SecretPattern();
}
