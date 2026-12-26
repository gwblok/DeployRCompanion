using System.Text.Json;

namespace DeployRCompanion;

/// <summary>One product as it was reviewed for an upgrade, or as it is now.</summary>
public sealed record ProductUpgradeTarget(string Id, string Name, string Version, string Channel, string InstalledState,
    string Source, string ZipFingerprint, bool CanUpgrade, string Error);

/// <summary>What the worker finished before an attempt stopped.</summary>
public sealed class ProductUpgradeProgress
{
    public List<string> Products { get; set; } = [];
    public List<string> Services { get; set; } = [];

    /// <summary>Reads the progress of one attempt; the worker writes no file when nothing was installed.</summary>
    public static ProductUpgradeProgress Read(string runDirectory)
    {
        var path = Path.Combine(runDirectory, "upgrade-progress.json");
        if (!File.Exists(path)) return new();
        var progress = JsonSerializer.Deserialize<ProductUpgradeProgress>(File.ReadAllText(path), CompanionJson.Options);
        return progress is { Products: not null, Services: not null } ? progress
            : throw new InvalidDataException("The upgrade progress file is invalid. Check versions and review the upgrade again.");
    }
}

public static class ProductUpgradeRetry
{
    /// <summary>The worker's error kind for an installer that ended with a failure code.</summary>
    public const string InstallerFailed = "InstallerFailed";

    /// <summary>
    /// Matches the unfinished products with their current state, read in resume mode. That mode still offers a bundle whose base
    /// product is already current, because its other components may be missing. A different release needs a new review.
    /// </summary>
    public static ProductUpgradeTarget[] Remaining(IEnumerable<ProductUpgradeTarget> unfinished, IReadOnlyCollection<ProductUpgradeTarget> current) =>
    [
        .. unfinished.Select(target =>
        {
            var now = current.SingleOrDefault(item => item.Id == target.Id);
            if (now is null || now.Error.Length > 0)
                throw new InvalidOperationException($"{target.Name} could not be checked again{(now is null ? "" : $": {now.Error}")}. Check versions and review the upgrade again.");
            if (!now.CanUpgrade || now.Version != target.Version || now.Channel != target.Channel || now.Source != target.Source || now.ZipFingerprint != target.ZipFingerprint)
                throw new InvalidOperationException($"The release or installation changed for {target.Name} since the review. Check versions and review the upgrade again.");
            return now;
        })
    ];
}
