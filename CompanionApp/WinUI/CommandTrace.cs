using System.Text;
using System.Text.Json;

namespace DeployRCompanion;

// One line of the PowerShell console: an operation header, a real command, an explanation or a result.
public sealed record CommandTraceEntry(DateTimeOffset Time, string Kind, string Text, string Why, string Operation);

// Console entries from one read. First and Next count entries published since Companion started; First moves forward
// whenever older entries are trimmed or cleared.
public sealed record CommandTraceSlice(long First, long Next, IReadOnlyList<CommandTraceEntry> Entries);

// Collects the commands the worker reports so a separate window can show them while operations run.
public static class CommandTraceHub
{
    private const int MaxEntries = 3000;
    // Old entries are dropped in blocks so the console rebuilds once per block instead of on every new batch.
    private const int TrimEntries = 500;
    private static readonly object gate = new();
    private static readonly List<CommandTraceEntry> entries = [];
    private static long first;

    public static event Action? Changed;

    public static int Count
    {
        get { lock (gate) return entries.Count; }
    }

    public static IReadOnlyList<CommandTraceEntry> Snapshot()
    {
        lock (gate) return entries.ToArray();
    }

    // Returns the kept entries from position start onward, so a viewer can append only what it has not shown yet.
    public static CommandTraceSlice ReadFrom(long start)
    {
        lock (gate)
        {
            var skip = (int)Math.Clamp(start - first, 0, entries.Count);
            return new(first, first + entries.Count, entries.GetRange(skip, entries.Count - skip));
        }
    }

    public static void Publish(IEnumerable<CommandTraceEntry> items)
    {
        var added = false;
        lock (gate)
        {
            foreach (var item in items)
            {
                entries.Add(item);
                added = true;
            }
            if (entries.Count > MaxEntries)
            {
                var remove = entries.Count - MaxEntries + TrimEntries;
                entries.RemoveRange(0, remove);
                first += remove;
            }
        }
        if (added) Changed?.Invoke();
    }

    public static void Clear()
    {
        lock (gate)
        {
            first += entries.Count;
            entries.Clear();
        }
        Changed?.Invoke();
    }
}

// Reads the worker's commands.log (one JSON object per line) without re-reading what was already seen.
public sealed class CommandTraceReader(string path, string operation)
{
    private long position;

    public IReadOnlyList<CommandTraceEntry> ReadNew()
    {
        if (!File.Exists(path)) return [];
        byte[] bytes;
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            if (stream.Length <= position) return [];
            stream.Seek(position, SeekOrigin.Begin);
            bytes = new byte[stream.Length - position];
            var read = stream.Read(bytes, 0, bytes.Length);
            if (read < bytes.Length) Array.Resize(ref bytes, read);
        }
        catch (IOException) { return []; }
        // Only complete lines are used; a line still being written is read on the next poll.
        var lastNewLine = Array.LastIndexOf(bytes, (byte)'\n');
        if (lastNewLine < 0) return [];
        position += lastNewLine + 1;
        var result = new List<CommandTraceEntry>();
        foreach (var line in Encoding.UTF8.GetString(bytes, 0, lastNewLine + 1).Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            var entry = Parse(line.Trim(), operation);
            if (entry is not null) result.Add(entry);
        }
        return result;
    }

    public static CommandTraceEntry? Parse(string line, string operation)
    {
        if (string.IsNullOrWhiteSpace(line)) return null;
        try
        {
            using var document = JsonDocument.Parse(line);
            var root = document.RootElement;
            string Text(string name) => root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
                ? value.GetString() ?? "" : "";
            var kind = Text("kind");
            var text = Text("text");
            if (kind is not ("Command" or "Note" or "Result") || string.IsNullOrWhiteSpace(text)) return null;
            var time = DateTimeOffset.TryParse(Text("time"), out var parsed) ? parsed : DateTimeOffset.Now;
            return new CommandTraceEntry(time, kind, text, Text("why"), operation);
        }
        catch (JsonException) { return null; }
    }
}

public static class CommandTraceScript
{
    // Builds a script a person can read and run. Commands are real; notes and results become comments.
    public static string Build(IReadOnlyList<CommandTraceEntry> entries, bool commandsOnly, DateTime? now = null)
    {
        var stamp = (now ?? DateTime.Now).ToString("yyyy-MM-dd");
        var script = new StringBuilder();
        script.AppendLine("#Requires -Version 7.0");
        script.AppendLine();
        script.AppendLine("<#");
        script.AppendLine(".SYNOPSIS");
        script.AppendLine("    Repeats the DeployR commands that DeployR Companion ran.");
        script.AppendLine(".DESCRIPTION");
        script.AppendLine("    Generated from the Companion PowerShell console. Review every command before running it.");
        script.AppendLine("    Commands that use a variable such as $item rely on an earlier line; Companion also checks");
        script.AppendLine("    results between commands, which this script does not repeat. Passcodes are never saved:");
        script.AppendLine("    you are asked for the DeployR passcode when the script signs in.");
        script.AppendLine(".EXAMPLE");
        script.AppendLine("    .\\Repeat-CompanionCommands.ps1");
        script.AppendLine(".NOTES");
        script.AppendLine("    Author: Generated by DeployR Companion");
        script.AppendLine($"    Created: {stamp}");
        script.AppendLine("    Change History:");
        script.AppendLine($"    {stamp} - Generated from the Companion PowerShell console.");
        script.AppendLine("#>");
        script.AppendLine();
        script.AppendLine("$ErrorActionPreference = 'Stop'");
        var lastOperation = "";
        var signIn = new HashSet<string>(StringComparer.Ordinal);
        foreach (var entry in entries)
        {
            // Every run repeats its sign-in; a script only needs each distinct one once.
            if (entry.Kind == "Command" &&
                (entry.Text.StartsWith("Import-Module", StringComparison.Ordinal) ||
                 entry.Text.StartsWith("Connect-DeployR", StringComparison.Ordinal)) &&
                !signIn.Add(entry.Text))
                continue;
            if (!commandsOnly && entry.Operation != lastOperation && entry.Operation.Length > 0)
            {
                script.AppendLine();
                script.AppendLine($"# ---- {entry.Operation} ----");
                lastOperation = entry.Operation;
            }
            switch (entry.Kind)
            {
                case "Command":
                    if (!commandsOnly && entry.Why.Length > 0) script.AppendLine($"# {OneLine(entry.Why)}");
                    script.AppendLine(entry.Text);
                    break;
                case "Note" when !commandsOnly:
                    script.AppendLine($"# {OneLine(entry.Text)}");
                    break;
                case "Result" when !commandsOnly:
                    script.AppendLine($"# Result: {OneLine(entry.Text)}");
                    break;
            }
        }
        return script.ToString();
    }

    private static string OneLine(string text) => text.ReplaceLineEndings(" ");
}
