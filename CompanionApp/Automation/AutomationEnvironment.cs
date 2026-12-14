using System.Security.AccessControl;
using System.Security.Principal;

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
        if (Directory.Exists(LegacyDataRoot))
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
}
