namespace DeployRCompanion;

/// <summary>One product as it was reviewed for an upgrade, or as it is now.</summary>
public sealed record ProductUpgradeTarget(string Id, string Name, string Version, string Channel, string InstalledState,
    string Source, string ZipFingerprint, bool CanUpgrade, string Error);

public static class ProductUpgradeRetry
{
    /// <summary>The worker's error kind for an installer that ended with a failure code.</summary>
    public const string InstallerFailed = "InstallerFailed";

    /// <summary>Returns what is still to install, using the current installed state. A release that differs from the reviewed one needs a new review.</summary>
    public static ProductUpgradeTarget[] Remaining(IEnumerable<ProductUpgradeTarget> reviewed, IReadOnlyCollection<ProductUpgradeTarget> current)
    {
        var remaining = new List<ProductUpgradeTarget>();
        foreach (var target in reviewed)
        {
            var now = current.SingleOrDefault(item => item.Id == target.Id);
            if (now is null || now.Error.Length > 0)
                throw new InvalidOperationException($"{target.Name} could not be checked again{(now is null ? "" : $": {now.Error}")}. Check versions and review the upgrade again.");
            if (!now.CanUpgrade) continue;
            if (now.Version != target.Version || now.Channel != target.Channel || now.Source != target.Source || now.ZipFingerprint != target.ZipFingerprint)
                throw new InvalidOperationException($"The release for {target.Name} changed since the review. Check versions and review the upgrade again.");
            remaining.Add(now);
        }
        return remaining.Count > 0 ? [.. remaining]
            : throw new InvalidOperationException("Nothing is left to install. Check versions to see what is installed now.");
    }
}
