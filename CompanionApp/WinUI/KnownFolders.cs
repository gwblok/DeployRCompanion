using System.Runtime.InteropServices;

namespace DeployRCompanion;

internal static class KnownFolders
{
    private static readonly Guid DownloadsId = new("374DE290-123F-4565-9164-39C4925E467B");

    // The shell knows where Downloads really is, including folders the user has moved or redirected.
    internal static string Downloads()
    {
        var id = DownloadsId;
        nint buffer = 0;
        try
        {
            if (SHGetKnownFolderPath(ref id, 0, 0, out buffer) == 0 && Marshal.PtrToStringUni(buffer) is { Length: > 0 } path)
                return path;
        }
        finally { if (buffer != 0) Marshal.FreeCoTaskMem(buffer); }
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
    }

    [DllImport("shell32.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int SHGetKnownFolderPath(ref Guid folderId, uint flags, nint token, out nint path);
}
