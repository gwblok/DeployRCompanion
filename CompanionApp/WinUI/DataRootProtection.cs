using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;

namespace DeployRCompanion;

/// <summary>A startup check failed because files or settings could have been changed by someone who is not an administrator.</summary>
public sealed class CompanionSecurityException(string message) : UnauthorizedAccessException(message);

/// <summary>
/// Locks the Companion ProgramData folder so only SYSTEM and administrators can change it; ordinary users keep read access.
/// The elevated app later runs, imports or publishes files from this folder, so a writable folder would let a standard user
/// plant code that runs as administrator.
/// </summary>
public static class DataRootProtection
{
    private const int MaxReported = 10;
    private const FileSystemRights WriteRights = FileSystemRights.WriteData | FileSystemRights.AppendData |
        FileSystemRights.WriteExtendedAttributes | FileSystemRights.WriteAttributes | FileSystemRights.Delete |
        FileSystemRights.DeleteSubdirectoriesAndFiles | FileSystemRights.ChangePermissions | FileSystemRights.TakeOwnership;
    private const int GenericWriteOrAll = 0x40000000 | 0x10000000;
    private const string TrustedInstaller = "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464";
    private static readonly SecurityIdentifier Administrators = new(WellKnownSidType.BuiltinAdministratorsSid, null);
    private static readonly SecurityIdentifier LocalSystem = new(WellKnownSidType.LocalSystemSid, null);
    // Groups that contain ordinary users. Write access for any of them means a non-administrator could change files.
    private static readonly HashSet<string> BroadSids =
        ["S-1-1-0", "S-1-5-2", "S-1-5-4", "S-1-5-7", "S-1-5-11", "S-1-5-14", "S-1-5-32-545", "S-1-5-32-546", "S-1-15-2-1"];
    private static readonly ConcurrentDictionary<string, bool> AdministratorAccounts = new(StringComparer.OrdinalIgnoreCase);

    public static bool IsElevated
    {
        get
        {
            using var identity = WindowsIdentity.GetCurrent();
            return new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
        }
    }

    public static void RequireElevated()
    {
        // The manifest requests elevation, but compatibility settings such as __COMPAT_LAYER=RunAsInvoker can bypass it.
        if (!IsElevated)
            throw new CompanionSecurityException("DeployR Companion must run as administrator.\n\n" +
                "It installs software, runs PowerShell and changes DeployR and StifleR, so it does not start without elevation. " +
                "Right-click DeployRCompanion.exe and choose Run as administrator.");
    }

    /// <summary>
    /// Creates the folder locked, or locks an existing folder once after checking that no non-administrator could have
    /// planted anything in it. Throws <see cref="CompanionSecurityException"/> and changes nothing when the check fails.
    /// </summary>
    public static void Secure(string root)
    {
        var directory = new DirectoryInfo(Path.GetFullPath(root));
        if (!directory.Exists)
        {
            Directory.CreateDirectory(directory.Parent!.FullName);
            // Created with the final ACL so there is no moment when ordinary users can add files.
            directory.Create(Permissions());
            directory.Refresh();
        }
        if ((directory.Attributes & FileAttributes.ReparsePoint) != 0)
            throw new CompanionSecurityException($"DeployR Companion stopped because its data folder is a link: {directory.FullName}\n\n" +
                "An administrator should remove the link. The app creates a protected folder there on its next start.");
        if (IsLocked(directory.GetAccessControl())) return;

        // One-time migration of a folder created by earlier versions, which inherited write access for Users from ProgramData.
        var problems = new List<string>();
        var rootOwner = directory.GetAccessControl(AccessControlSections.Owner).GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier;
        if (!IsTrustedAccount(rootOwner)) problems.Add($"{directory.FullName}: owned by {AccountName(rootOwner)}");
        else Inspect(directory, problems);
        if (problems.Count > 0) throw new CompanionSecurityException(Describe(directory.FullName, problems));

        // Replacing the root DACL also replaces the inherited entries of every child; children with their own protected ACLs keep them.
        directory.SetAccessControl(Permissions());
        if (!IsLocked(new DirectoryInfo(directory.FullName).GetAccessControl()))
            throw new CompanionSecurityException($"DeployR Companion could not restrict write access to its data folder: {directory.FullName}");
    }

    /// <summary>SYSTEM, administrators, service accounts, the signed-in administrator and other members of Administrators.</summary>
    public static bool IsTrustedAccount(SecurityIdentifier? sid)
    {
        if (sid is null) return false;
        var value = sid.Value;
        if (value is "S-1-5-18" or "S-1-5-19" or "S-1-5-20" or "S-1-5-32-544" || value.StartsWith("S-1-5-80-", StringComparison.Ordinal))
            return true;
        using (var identity = WindowsIdentity.GetCurrent())
            if (sid == identity.User) return true;
        return AdministratorAccounts.GetOrAdd(value, _ => IsAdministratorAccount(sid));
    }

    public static string AccountName(SecurityIdentifier? sid)
    {
        if (sid is null) return "an unknown account";
        try { return $"{sid.Translate(typeof(NTAccount)).Value} ({sid.Value})"; }
        catch (SystemException) { return sid.Value; }
    }

    private static DirectorySecurity Permissions()
    {
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        var inheritance = InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit;
        foreach (var sid in new[] { LocalSystem, Administrators })
            security.AddAccessRule(new FileSystemAccessRule(sid, FileSystemRights.FullControl, inheritance,
                PropagationFlags.None, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(WellKnownSidType.BuiltinUsersSid, null),
            FileSystemRights.ReadAndExecute, inheritance, PropagationFlags.None, AccessControlType.Allow));
        security.SetOwner(Administrators);
        return security;
    }

    private static bool IsLocked(FileSystemSecurity security) =>
        security.AreAccessRulesProtected &&
        security.GetOwner(typeof(SecurityIdentifier)) is SecurityIdentifier owner && (owner == Administrators || owner == LocalSystem) &&
        !security.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>().Any(rule =>
            rule.AccessControlType == AccessControlType.Allow && (rule.PropagationFlags & PropagationFlags.InheritOnly) == 0 &&
            rule.IdentityReference.Value is not ("S-1-5-18" or "S-1-5-32-544" or TrustedInstaller) && GrantsWrite(rule));

    private static bool GrantsWrite(FileSystemAccessRule rule) =>
        (rule.FileSystemRights & WriteRights) != 0 || ((int)rule.FileSystemRights & GenericWriteOrAll) != 0;

    private static bool GrantsBroadWrite(FileSystemSecurity security, bool explicitOnly) =>
        security.GetAccessRules(true, !explicitOnly, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>().Any(rule =>
            rule.AccessControlType == AccessControlType.Allow && BroadSids.Contains(rule.IdentityReference.Value) && GrantsWrite(rule));

    private static void Inspect(DirectoryInfo root, List<string> problems)
    {
        var options = new EnumerationOptions
        {
            AttributesToSkip = 0, IgnoreInaccessible = false, RecurseSubdirectories = false, ReturnSpecialDirectories = false
        };
        var pending = new Stack<DirectoryInfo>();
        pending.Push(root);
        while (pending.Count > 0)
        {
            var current = pending.Pop();
            FileSystemInfo[] entries;
            try { entries = current.GetFileSystemInfos("*", options); }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
            {
                problems.Add($"{current.FullName}: could not be listed ({exception.Message})");
                continue;
            }
            foreach (var entry in entries)
            {
                // Links are never followed: a junction or symbolic link could point the elevated app at another folder.
                if ((entry is DirectoryInfo && (entry.Attributes & FileAttributes.ReparsePoint) != 0) || entry.LinkTarget is not null)
                {
                    problems.Add($"{entry.FullName}: is a link");
                    continue;
                }
                FileSystemSecurity security;
                try
                {
                    security = entry is DirectoryInfo folder
                        ? folder.GetAccessControl(AccessControlSections.Owner | AccessControlSections.Access)
                        : ((FileInfo)entry).GetAccessControl(AccessControlSections.Owner | AccessControlSections.Access);
                }
                catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
                {
                    problems.Add($"{entry.FullName}: could not be checked ({exception.Message})");
                    continue;
                }
                // An owner can always change an item's permissions, so items owned by ordinary users stay unsafe after the lock.
                var owner = security.GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier;
                if (!IsTrustedAccount(owner)) problems.Add($"{entry.FullName}: owned by {AccountName(owner)}");
                else if (GrantsBroadWrite(security, explicitOnly: true))
                    problems.Add($"{entry.FullName}: has its own permission that lets ordinary users change it");
                else if (entry is FileInfo && IsHardLinked(entry.FullName, problems))
                    problems.Add($"{entry.FullName}: is a hard link to another file");
                else if (entry is DirectoryInfo directory && !IsManaged(security)) pending.Push(directory);
            }
        }
    }

    // A protected folder owned by an administrator that ordinary users cannot write to (Automation, backup and transfer
    // staging) can only contain items the owner allowed, so its contents are not inspected one by one.
    private static bool IsManaged(FileSystemSecurity security) =>
        security.AreAccessRulesProtected && !GrantsBroadWrite(security, explicitOnly: false);

    private static string Describe(string root, List<string> problems)
    {
        var listed = string.Join("\n", problems.Take(MaxReported).Select(problem => " - " + problem));
        var more = problems.Count > MaxReported ? $"\n - ...and {problems.Count - MaxReported} more" : "";
        return "DeployR Companion stopped because its data folder may have been changed by someone who is not an administrator. " +
            "The app runs and publishes files from this folder as administrator, so it must be protected first.\n\n" +
            $"Folder: {root}\n\nItems that need attention:\n{listed}{more}\n\n" +
            "An administrator should check these items and delete anything they do not recognize. To keep an item you trust, " +
            "take ownership of it, for example: takeown /F \"<path>\" /A /R /D Y, and reset its permissions with " +
            "icacls \"<path>\" /reset /T. Remove links and hard links.\n\n" +
            "Then start DeployR Companion again. It will lock the folder so only administrators and SYSTEM can change it.";
    }

    private static bool IsAdministratorAccount(SecurityIdentifier sid)
    {
        // AuthZ resolves nested local and domain group membership without needing the account's password or a logon.
        if (!AuthzInitializeResourceManager(AuthzRmFlagNoAudit, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, null, out var manager))
            return false;
        try
        {
            var binary = new byte[sid.BinaryLength];
            sid.GetBinaryForm(binary, 0);
            if (!AuthzInitializeContextFromSid(0, binary, manager, IntPtr.Zero, default, IntPtr.Zero, out var context)) return false;
            try
            {
                AuthzGetInformationFromContext(context, AuthzContextInfoGroupsSids, 0, out var size, IntPtr.Zero);
                if (size <= 0) return false;
                var buffer = Marshal.AllocHGlobal(size);
                try
                {
                    if (!AuthzGetInformationFromContext(context, AuthzContextInfoGroupsSids, size, out _, buffer)) return false;
                    // TOKEN_GROUPS: a DWORD count padded to pointer size, then SID_AND_ATTRIBUTES { PSID, DWORD } entries.
                    var count = Marshal.ReadInt32(buffer);
                    for (var index = 0; index < count; index++)
                    {
                        var group = Marshal.ReadIntPtr(buffer, IntPtr.Size + index * IntPtr.Size * 2);
                        if (new SecurityIdentifier(group) == Administrators) return true;
                    }
                    return false;
                }
                finally { Marshal.FreeHGlobal(buffer); }
            }
            finally { AuthzFreeContext(context); }
        }
        catch (SystemException) { return false; }
        finally { AuthzFreeResourceManager(manager); }
    }

    // A hard link shares its contents with a file elsewhere, so writing it as administrator would change that other file.
    private static bool IsHardLinked(string path, List<string> problems)
    {
        using var handle = CreateFileW(path, FileReadAttributes, FileShare.ReadWrite | FileShare.Delete, IntPtr.Zero,
            FileMode.Open, FileFlagOpenReparsePoint | FileFlagBackupSemantics, IntPtr.Zero);
        if (handle.IsInvalid || !GetFileInformationByHandle(handle, out var information))
        {
            problems.Add($"{path}: could not be checked (Windows error {Marshal.GetLastPInvokeError()})");
            return false;
        }
        return information.Links > 1;
    }

    private const int AuthzRmFlagNoAudit = 1;
    private const int AuthzContextInfoGroupsSids = 2;
    private const uint FileReadAttributes = 0x80;
    private const uint FileFlagOpenReparsePoint = 0x00200000;
    private const uint FileFlagBackupSemantics = 0x02000000;

    [StructLayout(LayoutKind.Sequential)]
    private struct Luid { public uint LowPart; public int HighPart; }

    [StructLayout(LayoutKind.Sequential)]
    private struct ByHandleFileInformation
    {
        public uint Attributes, CreatedLow, CreatedHigh, AccessedLow, AccessedHigh, WrittenLow, WrittenHigh;
        public uint VolumeSerial, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }

    [DllImport("authz.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool AuthzInitializeResourceManager(int flags, IntPtr accessCheck, IntPtr computeDynamicGroups,
        IntPtr freeDynamicGroups, string? name, out IntPtr resourceManager);

    [DllImport("authz.dll", SetLastError = true)]
    private static extern bool AuthzInitializeContextFromSid(int flags, byte[] sid, IntPtr resourceManager, IntPtr expiration,
        Luid identifier, IntPtr dynamicGroupArgs, out IntPtr context);

    [DllImport("authz.dll", SetLastError = true)]
    private static extern bool AuthzGetInformationFromContext(IntPtr context, int infoClass, int bufferSize, out int sizeRequired, IntPtr buffer);

    [DllImport("authz.dll")]
    private static extern bool AuthzFreeContext(IntPtr context);

    [DllImport("authz.dll")]
    private static extern bool AuthzFreeResourceManager(IntPtr resourceManager);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string name, uint access, FileShare share, IntPtr security, FileMode mode,
        uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out ByHandleFileInformation information);
}
