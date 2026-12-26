using System.Text.Json;
using DeployRCompanion;

internal static class ContentUsageTests
{
    internal static void Run()
    {
        const string unused = "11111111-0000-4000-8000-000000000001", check = "11111111-0000-4000-8000-000000000002", used = "11111111-0000-4000-8000-000000000003";
        ContentUsageScan Scan(string json) => JsonSerializer.Deserialize<ContentUsageScan>(json, new JsonSerializerOptions(JsonSerializerDefaults.Web))!;
        string Item(string id, string state, long size) => $$"""{"id":"{{id}}","state":"{{state}}","size":{{size}},"usedBy":["Task sequence: Win11"],"reasons":["By tag."]}""";

        var items = Scan($$"""{"items":[{{Item(unused, "Unused", 1610612736)}},{{Item(check, "Check", 2048)}},{{Item(used, "Used", 5)}}]}""").ById();
        Check(items[unused.ToUpperInvariant()].Label == "Not used", "Usage was not found by ID.");
        Check(items[check].Details.Contains("By tag.") && !items[check].Details.StartsWith("Not used"), "Indirect selection was reported as unused.");
        Check(items[used].Details.Contains("Task sequence: Win11"), "The referring object was not shown.");
        var gigabytes = $"{1.5:0.#} GB";
        Check(ContentUsageScan.Summarize(items.Values) == $"1 not used ({gigabytes}), 1 to check first (2 KB), 1 used.", "The usage summary is wrong.");
        Check(ContentUsage.FormatSize(0) == "0 bytes" && ContentUsage.FormatSize(1L << 40) == "1 TB" && ContentUsage.FormatSize(1L << 51) == "2048 TB", "Sizes are formatted incorrectly.");

        foreach (var invalid in new[] { Item("not-a-guid", "Unused", 1), Item(unused, "Unknown", 1), Item(unused, "Unused", -1), $"{Item(unused, "Unused", 1)},{Item(unused, "Used", 1)}" })
        {
            try { Scan($$"""{"items":[{{invalid}}]}""").ById(); }
            catch (InvalidDataException) { continue; }
            throw new InvalidOperationException($"An invalid usage result was accepted: {invalid}");
        }
        Console.WriteLine("PASS: content usage results, labels, sizes, and invalid data");
    }

    private static void Check(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }
}
