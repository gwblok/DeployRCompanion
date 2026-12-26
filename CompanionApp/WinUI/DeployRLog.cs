using System.Globalization;
using System.Text.RegularExpressions;

namespace DeployRCompanion;

public enum DeployRLogLevel { Info = 1, Warning = 2, Error = 3 }

/// <summary>One CMTrace entry from DeployR.log. Messages can span several lines.</summary>
public sealed record DeployRLogEntry(int Index, DateTimeOffset Time, DeployRLogLevel Level, string Component, string Source, string Message)
{
    /// <summary>Progress lines from the download engine; there are many of them for each download.</summary>
    public bool IsDownloadDetail => Message.StartsWith("BCMon:", StringComparison.Ordinal);
}

/// <summary>A step or group, combined across restarts by its ID.</summary>
public sealed class DeployRLogStep
{
    internal DeployRLogStep(string id, string name, int order, int depth, DeployRLogStep? parent)
    {
        Id = id;
        Name = name;
        Order = order;
        Depth = depth;
        Parent = parent;
    }

    public string Id { get; }
    public string Name { get; }
    /// <summary>Position in the task sequence (first initialization order).</summary>
    public int Order { get; }
    public int Depth { get; }
    public DeployRLogStep? Parent { get; }
    public bool IsGroup { get; internal set; }
    /// <summary>Success, Failed, or InProgress from DeployR; Skipped (condition false), Not run, Interrupted (restarted outside DeployR's control), or Incomplete otherwise.</summary>
    public string State { get; internal set; } = "";
    public DateTimeOffset Initialized { get; internal set; }
    /// <summary>When DeployR started preparing the step (content download included).</summary>
    public DateTimeOffset? Start { get; internal set; }
    /// <summary>When the step's own work began, after its content was ready.</summary>
    public DateTimeOffset? RunStart { get; internal set; }
    public DateTimeOffset? End { get; internal set; }
    /// <summary>Time spent running, without restarts in between.</summary>
    public double ActiveSeconds { get; internal set; }
    public int Runs { get; internal set; }
    public int? ReturnCode { get; internal set; }
    public string? ErrorMessage { get; internal set; }
    public bool RestartRequested { get; internal set; }
    /// <summary>The device restarted while the step was running, without DeployR asking for it.</summary>
    public bool Interrupted { get; internal set; }
    public List<string> Content { get; } = [];
    public List<DeployRLogEntry> Lines { get; } = [];
    public bool Ran => Runs > 0;
    public string Path => Parent is null ? Name : $"{Parent.Path} > {Name}";
    public string Phase => Parent is null ? Name : Parent.Phase;
    /// <summary>Time from the start of preparation to the step's own work, which is mostly content download.</summary>
    public double PreparationSeconds => Start is { } start && RunStart is { } run && run > start ? (run - start).TotalSeconds : 0;
    internal DateTimeOffset? RunningSince { get; set; }
}

/// <summary>Reads DeployR.log: the steps that ran, the variables that were set, and how the run ended.</summary>
public sealed partial class DeployRLog
{
    public const string FileName = "DeployR.log";
    private const string Masked = "********";

    private DeployRLog() { }

    public IReadOnlyList<DeployRLogEntry> Entries { get; private set; } = [];
    /// <summary>Steps and groups in task sequence order.</summary>
    public IReadOnlyList<DeployRLogStep> Steps { get; private set; } = [];
    /// <summary>The last non-empty value of each public variable. Secret values are masked.</summary>
    public IReadOnlyDictionary<string, string> Variables { get; private set; } = new Dictionary<string, string>();
    public string? TaskSequenceName { get; private set; }
    public DateTimeOffset FirstEntry => Entries[0].Time;
    public DateTimeOffset LastEntry => Entries[^1].Time;
    public DateTimeOffset? TaskSequenceStart { get; private set; }
    public DateTimeOffset? TaskSequenceEnd { get; private set; }
    /// <summary>Success, Failed, or Incomplete when the log ends before the task sequence finished.</summary>
    public string Outcome { get; private set; } = "Incomplete";
    public string? FailureMessage { get; private set; }
    public int Restarts { get; private set; }
    /// <summary>Restarts DeployR did not ask for, such as a firmware update restarting the device in the middle of a step.</summary>
    public int UnexpectedRestarts { get; private set; }
    /// <summary>When the device was restarting, from the last line of one DeployR session to the first line of the next.</summary>
    public IReadOnlyList<(DateTimeOffset Start, DateTimeOffset End)> RestartGaps => restartGaps;
    private readonly List<(DateTimeOffset, DateTimeOffset)> restartGaps = [];
    /// <summary>Time the device was restarting: from the end of one DeployR session to the start of the next.</summary>
    public double RestartSeconds { get; private set; }
    public double WebPromptSeconds { get; private set; }
    public long? DownloadTotalBytes { get; private set; }
    public long? DownloadCacheBytes { get; private set; }
    public long? DownloadPeerBytes { get; private set; }
    public double? DownloadEfficiency { get; private set; }
    public double TotalSeconds => Math.Max(0, ((TaskSequenceEnd ?? LastEntry) - FirstEntry).TotalSeconds);
    public double PreparationSeconds => TaskSequenceStart is { } start ? (start - FirstEntry).TotalSeconds : 0;
    public IEnumerable<DeployRLogEntry> Problems => Entries.Where(entry => entry.Level != DeployRLogLevel.Info);

    /// <summary>Returns the step whose lines include the entry, if any.</summary>
    public DeployRLogStep? StepOf(DeployRLogEntry entry) => stepOfEntry.GetValueOrDefault(entry.Index);

    public string? Variable(string name) => Variables.TryGetValue(name, out var value) ? value : null;

    private readonly Dictionary<int, DeployRLogStep> stepOfEntry = [];

    /// <summary>Clock times as logged, and what was added to them.</summary>
    private sealed record ClockPeriod(DateTimeOffset Start, DateTimeOffset End, TimeSpan Correction);
    private List<ClockPeriod> clockPeriods = [];

    public static bool IsSecret(string name) => SecretName().IsMatch(name);

    public static DeployRLog Parse(string text)
    {
        var entries = new List<DeployRLogEntry>();
        foreach (Match match in EntryPattern().Matches(text))
        {
            var attributes = AttributePattern().Matches(match.Groups["attributes"].Value)
                .ToDictionary(item => item.Groups[1].Value, item => item.Groups[2].Value, StringComparer.OrdinalIgnoreCase);
            if (!TryParseTime(attributes.GetValueOrDefault("time"), attributes.GetValueOrDefault("date"), out var time)) continue;
            var level = attributes.GetValueOrDefault("type") switch { "2" => DeployRLogLevel.Warning, "3" => DeployRLogLevel.Error, _ => DeployRLogLevel.Info };
            entries.Add(new(entries.Count, time, level, attributes.GetValueOrDefault("component") ?? "", attributes.GetValueOrDefault("file") ?? "",
                Redact(match.Groups["message"].Value.TrimEnd())));
        }
        if (entries.Count == 0) throw new InvalidDataException($"{FileName} contains no DeployR log entries.");
        var clock = CorrectClock(entries);
        var log = new DeployRLog { Entries = entries, clockPeriods = clock };
        log.Read();
        return log;
    }

    /// <summary>
    /// Windows PE can start with a wrong clock that DeployR corrects during the deployment, often by whole hours.
    /// When the clock is set back, the earlier entries move by the same amount so the durations stay right.
    /// </summary>
    private static List<ClockPeriod> CorrectClock(List<DeployRLogEntry> entries)
    {
        var correction = TimeSpan.Zero;
        var periods = new List<ClockPeriod>();
        var periodEnd = entries[^1].Time;
        for (var index = entries.Count - 2; index >= 0; index--)
        {
            // Entries from parallel work can be slightly out of order; only a real clock change goes back this far.
            var back = entries[index].Time + correction - entries[index + 1].Time;
            if (back > TimeSpan.FromMinutes(1))
            {
                periods.Add(new(entries[index + 1].Time - correction, periodEnd, correction));
                periodEnd = entries[index].Time;
                correction -= back;
            }
            if (correction != TimeSpan.Zero) entries[index] = entries[index] with { Time = entries[index].Time + correction };
        }
        periods.Add(new(entries[0].Time - correction, periodEnd, correction));
        return periods;
    }

    /// <summary>
    /// The corrections that fit times another DeployR file recorded with the same clock. After the clock is set back, the same
    /// time can occur twice, so more than one can fit; the latest period comes first.
    /// </summary>
    internal IReadOnlyList<TimeSpan> ClockCorrections(DateTimeOffset start, DateTimeOffset end)
    {
        var margin = TimeSpan.FromSeconds(5);
        return clockPeriods.Where(period => start >= period.Start - margin && end <= period.End + margin).Select(period => period.Correction).ToList();
    }

    private void Read()
    {
        var steps = new Dictionary<string, DeployRLogStep>(StringComparer.OrdinalIgnoreCase);
        var variables = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var stack = new Stack<DeployRLogStep>();
        DeployRLogStep? pending = null;
        var sessionEnded = false;
        DateTimeOffset? sessionEnd = null, webPrompt = null;
        DeployRLogEntry? previous = null;

        void Attach(DeployRLogStep step, DeployRLogEntry entry)
        {
            step.Lines.Add(entry);
            stepOfEntry[entry.Index] = step;
        }
        void FinishPending()
        {
            if (pending is { Ran: false } step && step.State.Length == 0) step.State = "Not run";
            pending = null;
        }
        void Stop(DeployRLogStep step, DateTimeOffset time)
        {
            step.End = time;
            if (step.RunningSince is { } since) step.ActiveSeconds += Math.Max(0, (time - since).TotalSeconds);
            step.RunningSince = null;
        }
        void CloseOpen(DateTimeOffset time)
        {
            FinishPending();
            while (stack.Count > 0)
            {
                var step = stack.Pop();
                Stop(step, time);
                if (step.State.Length == 0) step.State = "Incomplete";
            }
        }

        foreach (var entry in Entries)
        {
            var message = entry.Message;
            if (webPrompt is { } shown)
            {
                WebPromptSeconds += (entry.Time - shown).TotalSeconds;
                webPrompt = null;
            }
            if (sessionEnded)
            {
                if (sessionEnd is { } end && entry.Time > end)
                {
                    RestartSeconds += (entry.Time - end).TotalSeconds;
                    restartGaps.Add((end, entry.Time));
                }
                sessionEnded = false;
            }
            // Each DeployR session starts by setting its root. Steps still running mean the previous session never ended.
            else if (previous is not null && stack.Count > 0 && message.StartsWith("Setting DEPLOYRROOT = ", StringComparison.Ordinal))
            {
                Restarts++;
                UnexpectedRestarts++;
                RestartSeconds += Math.Max(0, (entry.Time - previous.Time).TotalSeconds);
                restartGaps.Add((previous.Time, entry.Time));
                FinishPending();
                while (stack.Count > 0)
                {
                    var step = stack.Pop();
                    Stop(step, previous.Time);
                    step.Interrupted = true;
                    if (step.State.Length == 0) step.State = "Interrupted";
                }
            }
            previous = entry;

            Match match;
            if (TaskSequenceStartPattern().IsMatch(message))
            {
                CloseOpen(entry.Time);
                TaskSequenceStart ??= entry.Time;
                continue;
            }
            if ((match = BeginPattern().Match(message)).Success)
            {
                TaskSequenceName ??= match.Groups[1].Value.Trim();
                continue;
            }
            if ((match = InitializePattern().Match(message)).Success)
            {
                FinishPending();
                var id = match.Groups["id"].Value;
                if (!steps.TryGetValue(id, out var step))
                {
                    step = new DeployRLogStep(id, match.Groups["name"].Value.Trim(), steps.Count, stack.Count, stack.Count > 0 ? stack.Peek() : null) { Initialized = entry.Time };
                    steps[id] = step;
                }
                // After a restart DeployR walks the finished steps again without running them; those lines add nothing.
                if (step.Ran && step.State is not ("InProgress" or "Interrupted")) continue;
                pending = step;
                Attach(step, entry);
                continue;
            }
            if (pending is not null && message.StartsWith("Executing ", StringComparison.Ordinal))
            {
                var step = pending;
                pending = null;
                step.Runs++;
                step.Start ??= entry.Time;
                step.RunningSince = entry.Time;
                stack.Push(step);
                Attach(step, entry);
                continue;
            }
            if (pending is not null && SkippedPattern().IsMatch(message))
            {
                pending.State = "Skipped";
                Attach(pending, entry);
                pending = null;
                continue;
            }
            if (message.StartsWith("Step result:", StringComparison.Ordinal) || message.StartsWith("Group is ", StringComparison.Ordinal) ||
                message.StartsWith("Step failed:", StringComparison.Ordinal) || StepEndPattern().IsMatch(message))
                FinishPending();

            var current = pending ?? (stack.Count > 0 ? stack.Peek() : null);
            if (current is not null) Attach(current, entry);

            if ((match = VariablePattern().Match(message)).Success)
            {
                var value = match.Groups["value"].Value;
                if (value.Length > 0 && match.Groups["scope"].Value.Equals("Public", StringComparison.OrdinalIgnoreCase))
                    variables[match.Groups["name"].Value] = value;
            }
            else if (current is not null && message.StartsWith("Entering group ", StringComparison.Ordinal)) current.IsGroup = true;
            else if (current is not null && StepStartPattern().IsMatch(message)) current.RunStart ??= entry.Time;
            else if (current is not null && message.StartsWith("Step requested a reboot", StringComparison.Ordinal)) current.RestartRequested = true;
            else if (current is not null && (match = ResultPattern().Match(message)).Success) current.State = match.Groups[1].Value;
            else if (current is not null && message.StartsWith("Step failed: ", StringComparison.Ordinal))
                current.ErrorMessage ??= message["Step failed: ".Length..].Trim();
            else if (current is not null && (match = RequestContentPattern().Match(message)).Success) current.Content.Add(match.Groups[1].Value);
            else if (current is not null && !current.IsGroup && (match = ExitCodePattern().Match(message)).Success &&
                int.TryParse(match.Groups[1].Value, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var code))
                current.ReturnCode = code;
            else if (StepEndPattern().IsMatch(message))
            {
                if (stack.Count > 0) Stop(stack.Pop(), entry.Time);
            }
            else if (message.StartsWith("A reboot is needed before continuing", StringComparison.Ordinal)) Restarts++;
            else if (message.StartsWith("Final return code", StringComparison.Ordinal))
            {
                sessionEnded = true;
                sessionEnd = entry.Time;
            }
            else if (message.StartsWith("Displaying custom web page", StringComparison.Ordinal)) webPrompt = entry.Time;
            else if (message.StartsWith("Task sequence completed successfully", StringComparison.OrdinalIgnoreCase))
            {
                Outcome = "Success";
                TaskSequenceEnd = entry.Time;
            }
            else if ((match = StoppedPattern().Match(message)).Success)
            {
                Outcome = "Failed";
                FailureMessage = match.Groups[1].Value.Trim();
                TaskSequenceEnd = entry.Time;
            }
            else if ((match = DownloadTotalPattern().Match(message)).Success && long.TryParse(match.Groups["value"].Value, CultureInfo.InvariantCulture, out var bytes))
            {
                switch (match.Groups["name"].Value)
                {
                    case "Content download total bytes": DownloadTotalBytes = bytes; break;
                    case "From local cache": DownloadCacheBytes = bytes; break;
                    case "From peers": DownloadPeerBytes = bytes; break;
                    default: DownloadEfficiency = bytes; break;
                }
            }
        }
        CloseOpen(TaskSequenceEnd ?? LastEntry);
        if (Outcome == "Incomplete" && steps.Values.Any(step => step.State.Equals("Failed", StringComparison.OrdinalIgnoreCase))) Outcome = "Failed";
        Steps = steps.Values.OrderBy(step => step.Order).ToList();
        foreach (var name in variables.Keys.Where(IsSecret).ToList()) variables[name] = Masked;
        Variables = variables;
    }

    // DeployR masks its own secrets; this also covers values a step logs under a secret-looking name.
    private static string Redact(string message)
    {
        var match = VariablePattern().Match(message);
        if (match.Success && IsSecret(match.Groups["name"].Value))
            return $"Setting {match.Groups["name"].Value} = '{Masked}' ({match.Groups["scope"].Value}), was '{Masked}'";
        return BearerPattern().Replace(message, "Bearer [Redacted]");
    }

    // CMTrace writes local time plus the time zone bias in minutes, where UTC = local + bias.
    private static bool TryParseTime(string? time, string? date, out DateTimeOffset value)
    {
        value = default;
        if (time is null || date is null) return false;
        var bias = 0;
        var sign = time.IndexOfAny(['+', '-']);
        if (sign > 0)
        {
            if (!int.TryParse(time[sign..], NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out bias)) return false;
            time = time[..sign];
        }
        if (!DateTime.TryParseExact($"{date} {time}", ["M-d-yyyy H:mm:ss.FFFFFFF", "M-d-yyyy H:mm:ss"], CultureInfo.InvariantCulture,
            DateTimeStyles.None, out var local) || Math.Abs(bias) > 14 * 60) return false;
        value = new DateTimeOffset(local, TimeSpan.FromMinutes(-bias));
        return true;
    }

    [GeneratedRegex(@"<!\[LOG\[(?<message>.*?)\]LOG\]!><(?<attributes>[^>]*)>", RegexOptions.Singleline)]
    private static partial Regex EntryPattern();
    [GeneratedRegex(@"(\w+)=""([^""]*)""")]
    private static partial Regex AttributePattern();
    [GeneratedRegex(@"PASS|SECRET|TOKEN|KEY|CREDENTIAL|PWD", RegexOptions.IgnoreCase)]
    private static partial Regex SecretName();
    [GeneratedRegex(@"Bearer\s+(?!\[Redacted\])\S+", RegexOptions.IgnoreCase)]
    private static partial Regex BearerPattern();
    [GeneratedRegex(@"^=+\s*Task Sequence Start\s*=+$", RegexOptions.IgnoreCase)]
    private static partial Regex TaskSequenceStartPattern();
    [GeneratedRegex(@"^Begin execution of Task Sequence (.+) with run ID \S+$")]
    private static partial Regex BeginPattern();
    [GeneratedRegex(@"^Initializing step Name=(?<name>.*) ID=(?<id>[0-9a-fA-F-]{36})$")]
    private static partial Regex InitializePattern();
    [GeneratedRegex(@"^Step .+ will be skipped due to condition")]
    private static partial Regex SkippedPattern();
    [GeneratedRegex(@"^-+\s*Step Start\s*-+$")]
    private static partial Regex StepStartPattern();
    [GeneratedRegex(@"^-+\s*Step End\s*-+$")]
    private static partial Regex StepEndPattern();
    [GeneratedRegex(@"^Step result:\s*(\w+)")]
    private static partial Regex ResultPattern();
    [GeneratedRegex(@"^Requesting content (\S+)")]
    private static partial Regex RequestContentPattern();
    [GeneratedRegex(@"exit code = (-?\d+)")]
    private static partial Regex ExitCodePattern();
    [GeneratedRegex(@"^Task Sequence execution stopped due to error in step:\s*(.*)$", RegexOptions.Singleline | RegexOptions.IgnoreCase)]
    private static partial Regex StoppedPattern();
    [GeneratedRegex(@"^Setting (?<name>[A-Za-z0-9_\-]+) = '(?<value>.*)' \((?<scope>Public|Private)\), was '.*'$", RegexOptions.Singleline)]
    private static partial Regex VariablePattern();
    [GeneratedRegex(@"^\s*(?<name>Content download total bytes|From local cache|From peers|Efficiency):\s*(?<value>\d+)%?$")]
    private static partial Regex DownloadTotalPattern();
}
