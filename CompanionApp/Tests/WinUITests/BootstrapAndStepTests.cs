using System.Diagnostics;
using System.Text;
using System.Text.Json.Nodes;
using DeployRCompanion;

internal static class BootstrapAndStepTests
{
    internal static void Run()
    {
        var root = Path.Combine(Path.GetTempPath(), $"DeployRCompanionBootstrapTests-{Guid.NewGuid():N}");
        Directory.CreateDirectory(root);
        try
        {
            Bootstrap(root);
            Steps(root);
        }
        finally { Directory.Delete(root, true); }
    }

    private static void Bootstrap(string root)
    {
        var path = Path.Combine(root, "Bootstrap.json");
        var backups = Path.Combine(root, "Backups");
        const string original = """{"Variables":{"DeployRHost":"https://example.test:7281","Debug":true,"ProgressTimeout":"120"},"Hosts":[{"Url":"https://other.test"}]}""";
        File.WriteAllText(path, original, new UTF8Encoding(true));
        var file = BootstrapFile.Read(path);
        Check(file.Value("debug") == "true" && file.Variables.Count == 3, "Bootstrap.json values were not read.");
        var stale = BootstrapFile.Read(path);
        var changed = file.Variables.Where(item => item.Name != "ProgressTimeout")
            .Append(new("TSID", "e968c49f-b3dc-4f0d-979d-292ed8ffc36a:1")).Append(new("MyVariable", "é & <value>")).ToArray();
        var backup = file.Save(changed, backups);
        Check(Encoding.UTF8.GetString(File.ReadAllBytes(backup)).TrimStart('\uFEFF') == original, "The backup differs from the previous Bootstrap.json.");
        Check(File.ReadAllBytes(path)[0] == (byte)'{', "Bootstrap.json was written with a byte order mark.");
        var saved = JsonNode.Parse(File.ReadAllText(path))!;
        Check(saved["Hosts"]![0]!["Url"]!.GetValue<string>() == "https://other.test", "An unknown Bootstrap.json section was lost.");
        Check(saved["Variables"]!["Debug"]!.GetValue<bool>() && saved["Variables"]!["ProgressTimeout"] is null &&
            saved["Variables"]!["MyVariable"]!.GetValue<string>() == "é & <value>", "Bootstrap.json changes were not saved correctly.");
        Check(Directory.GetFiles(root, "*.tmp").Length == 0, "A temporary Bootstrap.json was left behind.");
        var after = File.ReadAllText(path);
        Rejects<IOException>(() => stale.Save(stale.Variables, backups), "changed after it was opened");
        Check(File.ReadAllText(path) == after && Directory.GetFiles(backups).Length == 1, "A stale editor changed Bootstrap.json.");

        var current = BootstrapFile.Read(path);
        using (new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.ReadWrite | FileShare.Delete))
        {
            var busy = false;
            try { current.Save(current.Variables, backups); }
            catch (IOException) { busy = true; }
            Check(busy, "Bootstrap.json was replaced while another program was writing it.");
        }
        Check(File.ReadAllText(path) == after && Directory.GetFiles(root, "*.tmp").Length == 0, "A blocked save changed Bootstrap.json.");
        Check(BootstrapFile.EditedValue(" prefix ", " prefix ", " prefix ", false) == " prefix " && BootstrapFile.EditedValue("a\nb", "a", "a", true) == "a\nb" &&
            BootstrapFile.EditedValue("", "", " x ", false) == " x " && BootstrapFile.EditedValue("", "", " 5 ", true) == "5", "Text values were not kept as entered.");

        foreach (var (name, value) in new[]
        {
            ("DeployRHost", "http://example.test"), ("TSID", "not-a-guid"), ("ProgressTimeout", "soon"), ("_Architecture", "x64"), ("bad name", "1"), ("Debug", " ")
        }) Check(BootstrapFile.Validate([new(name, value)]) is not null, $"Bootstrap.json accepted {name}={value}.");
        Check(BootstrapFile.Validate([new("Debug", "true"), new("debug", "false")]) is not null, "Duplicate variables were accepted.");
        File.WriteAllText(path, "{\"Variables\":[]}");
        Rejects<InvalidDataException>(() => BootstrapFile.Read(path), "not a JSON object");
        File.WriteAllText(path, "{");
        Rejects<InvalidDataException>(() => BootstrapFile.Read(path), "not valid JSON");

        var all = BootstrapVariableCatalog.All;
        Check(all.Select(item => item.Name).Distinct(StringComparer.OrdinalIgnoreCase).Count() == all.Count() &&
            all.All(item => item.Description.Length > 0 && (item.Kind != BootstrapValueKind.Choice || item.Choices is { Length: > 0 })), "The variable catalog has duplicates or incomplete entries.");
        Check(BootstrapVariableCatalog.Search("tsid", [], false).Any(item => item.Name == "TSID") &&
            BootstrapVariableCatalog.Search("tsid", ["TSID"], false).All(item => item.Name != "TSID"), "Variable search ignored the variables already used.");
        Check(BootstrapVariableCatalog.Search("", [], false).All(item => !item.SetByDeployR), "Automatic variables were listed without being requested.");
        Console.WriteLine($"PASS: Bootstrap.json editing, backup, stale-file and value checks, and {all.Count()} documented variables");
    }

    private static void Steps(string root)
    {
        var step = new StepDefinitionDraft
        {
            Name = "Set l'option: test", Description = "Ends a comment #> early\nSecond line", TypeName = StepDefinitionDraft.SuggestTypeName("Set l'option: test"), Tags = ["Custom"],
            Options =
            [
                new("Message", "Message", "", "Text", true, "Hello", []),
                new("Notes", "Notes", "", "LargeText", false, "", []),
                new("PauseDays", "Pause days", "", "Number", true, "3", []),
                new("Enabled", "Enabled", "", "Boolean", false, "true", []),
                new("Mode", "Mode", "", "DropDownList", true, "it’s", StepChoice.Parse("fast=Fast mode\r\n\r\nit’s")),
                new("Files", "Files", "", "Content", false, "", [])
            ]
        };
        Check(step.TypeName == "SetLOptionTest", "The suggested type name is wrong.");
        Check(step.Validate() is not null, "A step without a script was accepted.");
        step.Script = step.NewScript() + "Write-Host 'my code'\r\n";
        Check(step.Validate() is null, $"A valid step was rejected: {step.Validate()}");

        var steps = Path.Combine(root, "StepBuilder");
        var saved = step.Save(steps);
        CheckScript(root, saved.ScriptFile);
        var import = JsonNode.Parse(File.ReadAllText(saved.ImportFile))!;
        var options = import["versions"]![0]!["options"]!.AsArray();
        Check(options.Count == 7 && options[6]!["defaultValue"]!.GetValue<string>() == step.Script && options[6]!["hidden"]!.GetValue<bool>(), "The import file does not embed the script.");
        Check(options[4]!["dropdownOptions"]![0]!["displayName"]!.GetValue<string>() == "Fast mode", "Drop-down choices were not saved.");

        var opened = StepDefinitionDraft.Load(saved.SourceFile);
        Check(opened.Id == step.Id && opened.Script == step.Script && opened.Options.Count == 6 &&
            opened.Options.Zip(step.Options).All(pair => pair.First with { Choices = [] } == pair.Second with { Choices = [] } && pair.First.Choices.SequenceEqual(pair.Second.Choices)),
            "A saved step did not open with the same values.");
        Check(StepDefinitionDraft.Load(saved.ImportFile).Script == step.Script, "An import file with an embedded script did not open.");
        opened.Options.RemoveAt(0);
        var updated = opened.UpdateScript(opened.Script)!;
        Check(!updated.Contains("${TSEnv:Message}") && updated.Contains("Write-Host 'my code'"), "Updating the options lost user code or kept a removed option.");
        Check(opened.UpdateScript("Write-Host 'only mine'") is null, "A script without a generated block would have been replaced.");
        opened.Options.Add(new("Marker", "Marker", "", "DropDownList", false, "", StepChoice.Parse(StepDefinitionDraft.OptionsEnd + "\n" + StepDefinitionDraft.OptionsStart)));
        var marked = opened.UpdateScript(updated)!;
        opened.Options.RemoveAt(opened.Options.Count - 1);
        Check(marked.Contains("Marker") && opened.UpdateScript(marked) == updated, "A choice containing a block marker damaged the script.");
        opened.Name = "Renamed";
        Check(opened.Save(steps).Folder == saved.Folder && Directory.GetDirectories(steps).Length == 1, "Renaming a step created a second folder.");

        foreach (var option in new StepOption[]
        {
            new("1bad", "Bad", "", "Text", false, "", []), new("Script", "Script", "", "Text", false, "", []), new("Days", "Days", "", "Number", false, "x", []),
            new("Mode", "Mode", "", "DropDownList", false, "", []), new("Mode", "Mode", "", "DropDownList", false, "c", StepChoice.Parse("a\nb"))
        }) Check(StepDefinitionDraft.ValidateOption(option) is not null, $"Invalid option {option.Name} was accepted.");
        var purpose = Path.Combine(root, "purpose.json");
        File.WriteAllText(purpose, File.ReadAllText(saved.ImportFile).Replace("\"contentItemPurpose\": \"Other\"", "\"contentItemPurpose\": \"DriverPack\""));
        var restricted = StepDefinitionDraft.Load(purpose);
        var content = JsonNode.Parse(restricted.ToJson(restricted.Script))!["versions"]![0]!["options"]!.AsArray().Single(option => option!["type"]!.GetValue<string>() == "Content")!;
        Check(content["contentItemPurpose"]!.GetValue<string>() == "DriverPack", "Saving a step removed its content purpose.");
        var locked = Path.Combine(root, "locked.json");
        File.WriteAllText(locked, File.ReadAllText(saved.ImportFile).Replace("\"readOnly\": false", "\"readOnly\": true"));
        Rejects<InvalidDataException>(() => StepDefinitionDraft.Load(locked), "Built-in");
        Console.WriteLine("PASS: step builder options, script generation and execution, saved files, reopening, and script updates");
    }

    /// <summary>Runs the generated script with values standing in for DeployR's TSEnv drive.</summary>
    private static void CheckScript(string root, string script)
    {
        var harness = Path.Combine(root, "harness.ps1");
        File.WriteAllText(harness, """
            param([string]$Script, [string]$Files)
            $ErrorActionPreference = 'Stop'
            function Import-Module { }
            $code = Get-Content -LiteralPath $Script -Raw
            function Invoke-Step([hashtable]$Values) {
                $text = [regex]::Replace($code, '\$\{TSEnv:([^}]+)\}', { param($match) '$($Values[''' + $match.Groups[1].Value + '''])' })
                . ([scriptblock]::Create($text))
                $options
            }
            $values = @{ Message = ' Hi '; Notes = ''; PauseDays = '5'; Enabled = 'True'; Mode = "it$([char]0x2019)s"; '_Content-Files' = $Files }
            $options = Invoke-Step $values
            if ($options.Message -cne 'Hi' -or $options.PauseDays -isnot [int] -or $options.PauseDays -ne 5 -or $options.Enabled -isnot [bool] -or -not $options.Enabled -or
                $options.Mode -cne $values.Mode -or $options.Files -ne $Files) { throw "Wrong option values: $($options | ConvertTo-Json -Compress)" }
            foreach ($bad in @{ Message = ' ' }, @{ PauseDays = '' }, @{ Mode = 'other' }, @{ '_Content-Files' = "$Files\missing" }) {
                $case = $values.Clone(); foreach ($key in $bad.Keys) { $case[$key] = $bad[$key] }
                $failed = $false
                try { $null = Invoke-Step $case } catch { $failed = $true }
                if (-not $failed) { throw "Accepted $($bad | ConvertTo-Json -Compress)" }
            }
            """, new UTF8Encoding(true));
        // DeployR can run steps in either PowerShell, so the generated script must work in both.
        foreach (var shell in new[] { "pwsh.exe", "powershell.exe" })
        {
            var start = new ProcessStartInfo(shell) { RedirectStandardError = true, RedirectStandardOutput = true };
            foreach (var argument in new[] { "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", harness, script, root }) start.ArgumentList.Add(argument);
            using var process = Process.Start(start)!;
            var error = process.StandardError.ReadToEndAsync();
            var output = process.StandardOutput.ReadToEnd();
            process.WaitForExit();
            Check(process.ExitCode == 0, $"The generated script failed in {shell}: {output}{error.Result}");
        }
    }

    private static void Rejects<T>(Action action, string message) where T : Exception
    {
        try { action(); }
        catch (T exception) when (exception.Message.Contains(message, StringComparison.Ordinal)) { return; }
        throw new InvalidOperationException($"Expected an error containing '{message}'.");
    }

    private static void Check(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }
}
