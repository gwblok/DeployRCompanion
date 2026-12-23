namespace DeployRCompanion;

internal static class AutomationStore
{
    internal static void EnsureNoLinks(string path)
    {
        var fullPath = Path.GetFullPath(path);
        for (var current = new DirectoryInfo(fullPath); current is not null; current = current.Parent)
        {
            if (current.Exists && (current.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new IOException($"Automation paths cannot contain links or junctions: {current.FullName}");
        }
    }
}
