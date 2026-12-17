using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;

namespace DeployRCompanion;

public static class AutomationEnvironment
{
    private static readonly HashSet<string> TrustedSids =
    [
        "S-1-5-18", "S-1-5-32-544",
        "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464"
    ];
    public static string DataRoot => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
        "DeployRCompanion", "Automation");
    public static string LegacyDataRoot => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
        "DeployRCompanionAutomation");
    public static string InstallRoot => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "DeployRCompanionAutomation");
    public const string RunnerFileName = "DeployRCompanion.Runner.exe";
    // Builds before 2026-12-17 named the runner DeployRMarket.Runner. Jobs saved then keep using that installed copy until saved again.
    public const string LegacyRunnerFileName = "DeployRMarket.Runner.exe";
    public static string ModulePath => new CompanionSettings().ModulePath;
    public static string PowerShellPath => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"PowerShell\7\pwsh.exe");
    public static bool IsAdministrator => new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator);

    public static DeployRRegistryConnection RequireServer()
    {
        var connection = DeployRRegistryConnectionReader.ReadLocalMachine()
            ?? throw new InvalidOperationException("Scheduled Tasks can only be managed on the DeployR server.");
        var serverInstall = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"2Pint Software\DeployR");
        if (!Directory.Exists(serverInstall)) throw new InvalidOperationException("The local DeployR installation could not be found.");
        return connection;
    }

    public static void RequireAdministrator()
    {
        if (!IsAdministrator) throw new UnauthorizedAccessException("Run DeployR Companion as administrator to manage local scheduled tasks.");
    }

    public static void SecureDirectory(string path, bool readableByUsers = false)
    {
        AutomationStore.EnsureNoLinks(Path.GetDirectoryName(path)!);
        if (Directory.Exists(path)) RequireRestrictedAccess(new DirectoryInfo(path));
        Directory.CreateDirectory(path);
        AutomationStore.EnsureNoLinks(path);
        new DirectoryInfo(path).SetAccessControl(DirectoryPermissions(readableByUsers));
    }

    private static DirectorySecurity DirectoryPermissions(bool readableByUsers)
    {
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        foreach (var sid in new[] { WellKnownSidType.LocalSystemSid, WellKnownSidType.BuiltinAdministratorsSid })
            security.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(sid, null), FileSystemRights.FullControl,
                InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        if (readableByUsers)
            security.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(WellKnownSidType.BuiltinUsersSid, null),
                FileSystemRights.ReadAndExecute, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
                PropagationFlags.None, AccessControlType.Allow));
        security.SetOwner(new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null));
        return security;
    }

    public static void RequireTrustedPath(string path)
    {
        var full = Path.GetFullPath(path);
        var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles) + Path.DirectorySeparatorChar;
        if (!full.StartsWith(programFiles, StringComparison.OrdinalIgnoreCase))
            throw new UnauthorizedAccessException("Unattended code must be installed beneath Program Files.");
        if (!File.Exists(full) && !Directory.Exists(full)) throw new FileNotFoundException("Required automation code is missing.", full);
        AutomationStore.EnsureNoLinks(Directory.Exists(full) ? full : Path.GetDirectoryName(full)!);
        FileSystemInfo? current = File.Exists(full) ? new FileInfo(full) : new DirectoryInfo(full);
        while (current is not null && current.FullName.StartsWith(programFiles, StringComparison.OrdinalIgnoreCase))
        {
            RequireRestrictedAccess(current);
            current = current is DirectoryInfo d ? d.Parent : ((FileInfo)current).Directory;
        }
    }

    public static void RequireSecureData()
    {
        if (HasLegacyData)
            throw new InvalidOperationException($"Legacy automation data exists at {LegacyDataRoot}. An administrator must migrate it to {DataRoot}; this version does not perform legacy migration.");
        if (!Directory.Exists(DataRoot)) return;
        RequireSafeDataParent(Path.GetDirectoryName(DataRoot)!);
        AutomationStore.EnsureNoLinks(DataRoot);
        RequireRestrictedAccess(new DirectoryInfo(DataRoot));
        var jobs = Path.Combine(DataRoot, "Jobs");
        if (!Directory.Exists(jobs)) return;
        AutomationStore.EnsureNoLinks(jobs);
        RequireRestrictedAccess(new DirectoryInfo(jobs));
        foreach (var file in Directory.GetFiles(jobs))
        {
            if ((File.GetAttributes(file) & FileAttributes.ReparsePoint) != 0) throw new IOException("Job files cannot be links.");
            RequireRestrictedAccess(new FileInfo(file));
        }
    }

    private static void RequireRestrictedAccess(FileSystemInfo item)
    {
        var acl = item is DirectoryInfo directory ? (FileSystemSecurity)directory.GetAccessControl() : ((FileInfo)item).GetAccessControl();
        var owner = acl.GetOwner(typeof(SecurityIdentifier)) ?? throw new UnauthorizedAccessException($"Could not determine the owner of {item.FullName}");
        if (!TrustedSids.Contains(owner.Value))
            throw new UnauthorizedAccessException($"Automation code/data must be owned by Administrators, SYSTEM, or TrustedInstaller: {item.FullName}");
        foreach (FileSystemAccessRule rule in acl.GetAccessRules(true, true, typeof(SecurityIdentifier)))
            if (rule.AccessControlType == AccessControlType.Allow && (rule.PropagationFlags & PropagationFlags.InheritOnly) == 0 &&
                !TrustedSids.Contains(rule.IdentityReference.Value) &&
                (rule.FileSystemRights & (FileSystemRights.Write | FileSystemRights.Delete | FileSystemRights.DeleteSubdirectoriesAndFiles |
                    FileSystemRights.ChangePermissions | FileSystemRights.TakeOwnership)) != 0)
                throw new UnauthorizedAccessException($"Automation code/data has write access for {rule.IdentityReference.Value}: {item.FullName}. Read access is allowed. An administrator must remove untrusted write access before automation can run.");
    }

    private static void RequireSafeDataParent(string path)
    {
        var acl = new DirectoryInfo(path).GetAccessControl();
        var owner = acl.GetOwner(typeof(SecurityIdentifier));
        if (owner is null || !TrustedSids.Contains(owner.Value))
            throw new UnauthorizedAccessException($"The Companion data root must be owned by Administrators or SYSTEM: {path}");
        foreach (FileSystemAccessRule rule in acl.GetAccessRules(true, true, typeof(SecurityIdentifier)))
            if (rule.AccessControlType == AccessControlType.Allow &&
                (rule.PropagationFlags & PropagationFlags.InheritOnly) == 0 &&
                !TrustedSids.Contains(rule.IdentityReference.Value) &&
                (rule.FileSystemRights & (FileSystemRights.Delete | FileSystemRights.DeleteSubdirectoriesAndFiles |
                    FileSystemRights.ChangePermissions | FileSystemRights.TakeOwnership)) != 0)
                throw new UnauthorizedAccessException($"The Companion data root allows non-administrators to replace protected automation data: {path}");
    }

    // Any user can create folders in ProgramData, so only an administrator-owned folder that holds jobs is legacy data.
    public static bool HasLegacyData => IsLegacyData(LegacyDataRoot);

    internal static bool IsLegacyData(string path)
    {
        var root = new DirectoryInfo(path);
        if (!root.Exists || (root.Attributes & FileAttributes.ReparsePoint) != 0) return false;
        try
        {
            var owner = root.GetAccessControl(AccessControlSections.Owner).GetOwner(typeof(SecurityIdentifier));
            if (owner is null || !TrustedSids.Contains(owner.Value)) return false;
        }
        catch (Exception exception) when (exception is UnauthorizedAccessException or IOException or PrivilegeNotHeldException) { return false; }
        return Directory.Exists(Path.Combine(path, "Jobs"));
    }

    /// <summary>
    /// Appends runner diagnostics only while the data folder itself is administrator-controlled, so SYSTEM never
    /// writes through a user-controlled path. Unlike <see cref="RequireSecureData"/>, legacy data or a bad job file
    /// does not suppress the log.
    /// </summary>
    public static void AppendRunnerError(string text)
    {
        if (!Directory.Exists(DataRoot)) return;
        RequireSafeDataParent(Path.GetDirectoryName(DataRoot)!);
        AutomationStore.EnsureNoLinks(DataRoot);
        RequireRestrictedAccess(new DirectoryInfo(DataRoot));
        var path = Path.Combine(DataRoot, "runner-errors.log");
        if (File.Exists(path) && (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new IOException($"The runner error log cannot be a link: {path}");
        File.AppendAllText(path, text);
    }

    /// <summary>
    /// Opens an exclusive lease on a lock file that only SYSTEM and Administrators can open. Throws an
    /// <see cref="IOException"/> with a sharing-violation HResult when another process holds the lease.
    /// </summary>
    public static FileStream OpenLockFile(string path) =>
        PrepareLockFile(path, FileShare.None) ?? new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.None);

    /// <summary>
    /// Creates or repairs a lock file used by another process (for example the product-update worker) so a
    /// standard user cannot hold it open and block the operation.
    /// </summary>
    public static void SecureLockFile(string path) => PrepareLockFile(path, FileShare.ReadWrite | FileShare.Delete)?.Dispose();

    private static FileStream? PrepareLockFile(string path, FileShare share)
    {
        path = Path.GetFullPath(path);
        AutomationStore.EnsureNoLinks(Path.GetDirectoryName(path)!);
        for (var attempt = 0; attempt < 3; attempt++)
        {
            var identity = ReadFileIdentity(path);
            if (identity is null)
            {
                try
                {
                    return new FileInfo(path).Create(FileMode.CreateNew, FileSystemRights.ReadData | FileSystemRights.WriteData,
                        share, 1, FileOptions.None, LockPermissions(setOwner: true));
                }
                catch (IOException) when (File.Exists(path)) { continue; }
            }
            var (attributes, links) = identity.Value;
            if ((attributes & FileAttributes.ReparsePoint) != 0 || (attributes & FileAttributes.Directory) != 0)
                throw new IOException($"Lock files cannot be links or folders: {path}");
            var file = new FileInfo(path);
            var acl = file.GetAccessControl();
            var owner = acl.GetOwner(typeof(SecurityIdentifier));
            // Never rewrite the ACL of a hard-linked or user-owned file; replace this name instead.
            if (links == 1 && owner is not null && TrustedSids.Contains(owner.Value))
            {
                if (HasLockPermissions(acl)) return null;
                try
                {
                    file.SetAccessControl(LockPermissions(setOwner: false));
                    return null;
                }
                catch (UnauthorizedAccessException) { }
            }
            file.Delete();
        }
        throw new IOException($"Could not create a protected lock file: {path}");
    }

    private static bool HasLockPermissions(FileSecurity acl)
    {
        var rules = acl.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>().ToArray();
        return acl.AreAccessRulesProtected && rules.Length > 0 && rules.All(rule =>
            rule.AccessControlType == AccessControlType.Deny || TrustedSids.Contains(rule.IdentityReference.Value));
    }

    private static FileSecurity LockPermissions(bool setOwner)
    {
        var security = new FileSecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        foreach (var sid in new[] { WellKnownSidType.LocalSystemSid, WellKnownSidType.BuiltinAdministratorsSid })
            security.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(sid, null), FileSystemRights.FullControl, AccessControlType.Allow));
        if (setOwner && IsAdministrator) security.SetOwner(new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null));
        return security;
    }

    private static (FileAttributes Attributes, uint Links)? ReadFileIdentity(string path)
    {
        // FILE_READ_ATTRIBUTES is not subject to sharing modes, so this works while another process holds the lease.
        using var handle = CreateFileW(path, 0x80, FileShare.ReadWrite | FileShare.Delete, 0, FileMode.Open, 0x02200000, 0);
        if (handle.IsInvalid)
        {
            var error = Marshal.GetLastWin32Error();
            if (error is 2 or 3) return null;
            throw new IOException($"Could not inspect lock file {path}.", Marshal.GetHRForLastWin32Error());
        }
        if (!GetFileInformationByHandle(handle, out var information))
            throw new IOException($"Could not inspect lock file {path}.", Marshal.GetHRForLastWin32Error());
        return ((FileAttributes)information.Attributes, information.Links);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FileInformation
    {
        public uint Attributes, CreationLow, CreationHigh, AccessLow, AccessHigh, WriteLow, WriteHigh;
        public uint VolumeSerialNumber, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string name, uint access, FileShare share, nint security,
        FileMode disposition, uint flags, nint template);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out FileInformation information);
}
