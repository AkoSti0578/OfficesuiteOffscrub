using System.IO;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Packaging;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.App.Services;

public interface IShareInspector
{
    Task<IReadOnlyList<CheckResult>> InspectAsync(ProjectOptions project);
}

/// <summary>Looks at the share the way the engineer's own account sees it. Changes nothing.</summary>
public sealed class ShareInspector : IShareInspector
{
    public Task<IReadOnlyList<CheckResult>> InspectAsync(ProjectOptions project) =>
        Task.Run<IReadOnlyList<CheckResult>>(() => [.. Package(PathRules.Normalize(project.SharePath)), .. Log(PathRules.Normalize(project.LogPath))]);

    private static IEnumerable<CheckResult> Package(string path)
    {
        if (!Reachable(path, "Het sharepad", out var problem))
        {
            return [problem];
        }

        List<CheckResult> results = [new(CheckLevel.Good, "De share is bereikbaar", path)];
        if (File.Exists(Path.Combine(path, "STOP")) || File.Exists(Path.Combine(path, "STOP.txt")))
        {
            results.Add(new(CheckLevel.Warning, "De noodrem staat aan", "Er staat een STOP-bestand op de share. Machines beginnen pas als het weg is."));
        }

        results.Add(File.Exists(Path.Combine(path, PackageManifest.FileName))
            ? new(CheckLevel.Info, "Er staat al een pakket op de share", "Een nieuw pakket vervangt het. Importeer daarna ook de nieuwe GPO.")
            : new(CheckLevel.Info, "De share is nog leeg", "Na het genereren zet u het pakket hier neer."));
        results.AddRange(Rights(path, ShareRights.JudgePackageFolder));
        return results;
    }

    private static IEnumerable<CheckResult> Log(string path) =>
        Reachable(path, "Het logpad", out var problem)
            ? [new(CheckLevel.Good, "De logmap is bereikbaar", path), .. Rights(path, ShareRights.JudgeLogFolder)]
            : [problem];

    private static bool Reachable(string path, string name, out CheckResult problem)
    {
        problem = null!;
        if (!PathRules.IsUnc(path))
        {
            problem = new(CheckLevel.Error, $"{name} is nog niet geldig ingevuld", "Vul het in bij stap 1, bijvoorbeeld \\\\server\\share.");
            return false;
        }

        if (!Directory.Exists(path))
        {
            problem = new(CheckLevel.Warning, $"{name} is niet bereikbaar", $"{path} bestaat nog niet of is hiervandaan niet te openen. Bestaat de share nog niet, dan maakt 3_Setup\\New-YSOfficeShare.ps1 hem met de juiste rechten.");
            return false;
        }

        return true;
    }

    private static IEnumerable<CheckResult> Rights(string path, Func<IReadOnlyList<AccessEntry>, IReadOnlyList<CheckResult>> judge)
    {
        List<CheckResult> results = [];
        try
        {
            var rules = new DirectoryInfo(path).GetAccessControl(AccessControlSections.Access).GetAccessRules(true, true, typeof(SecurityIdentifier));
            results.AddRange(judge([.. rules.Cast<FileSystemAccessRule>().Select(r => new AccessEntry(r.IdentityReference.Value, NameOf(r.IdentityReference), (int)r.FileSystemRights,
                r.AccessControlType == AccessControlType.Allow, r.PropagationFlags.HasFlag(PropagationFlags.InheritOnly)))]));
        }
        catch (Exception ex) when (ex is UnauthorizedAccessException or IOException or PrivilegeNotHeldException)
        {
            results.Add(new(CheckLevel.Info, "De maprechten zijn hiervandaan niet te lezen", $"Start de app met een account dat ze mag bekijken, of controleer ze op de fileserver. Melding: {ex.Message}"));
        }

        if (ShareEntries(path) is { } share)
        {
            // Everyone: Full Control is a common choice on the share itself. It is safe as long as the folder rights are right.
            if (share.Any(e => e.Allow && ShareRights.IsBroad(e.Sid) && (e.Rights & ShareRights.CreateFiles) != 0) && results.Any(r => r.Level == CheckLevel.Error))
            {
                results.Add(new(CheckLevel.Info, "Ook de sharerechten zijn ruim", "Iedereen mag via de share schrijven. De maprechten bepalen dus alles."));
            }
        }

        return results;
    }

    private static string NameOf(IdentityReference identity)
    {
        try
        {
            return identity.Translate(typeof(NTAccount)).Value;
        }
        catch (Exception ex) when (ex is IdentityNotMappedException or SystemException)
        {
            return identity.Value;
        }
    }

    /// <summary>The rights on the share itself; only administrators of the server can read them.</summary>
    private static List<AccessEntry>? ShareEntries(string path)
    {
        if (NetShareGetInfo(PathRules.Server(path)!, PathRules.ShareName(path)!, 502, out var buffer) != 0)
        {
            return null;
        }

        try
        {
            var info = Marshal.PtrToStructure<ShareInfo502>(buffer);
            if (info.SecurityDescriptor == IntPtr.Zero)
            {
                return null;
            }

            var bytes = new byte[GetSecurityDescriptorLength(info.SecurityDescriptor)];
            Marshal.Copy(info.SecurityDescriptor, bytes, 0, bytes.Length);
            var descriptor = new RawSecurityDescriptor(bytes, 0);
            return [.. (descriptor.DiscretionaryAcl?.OfType<CommonAce>() ?? []).Select(a =>
                new AccessEntry(a.SecurityIdentifier.Value, NameOf(a.SecurityIdentifier), a.AccessMask, a.AceQualifier == AceQualifier.AccessAllowed))];
        }
        finally
        {
            _ = NetApiBufferFree(buffer);
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct ShareInfo502
    {
        public string Name;
        public uint Type;
        public string Remark;
        public uint Permissions;
        public uint MaxUses;
        public uint CurrentUses;
        public string Path;
        public string Password;
        public uint Reserved;
        public IntPtr SecurityDescriptor;
    }

    [DllImport("netapi32.dll", CharSet = CharSet.Unicode)]
    private static extern int NetShareGetInfo(string server, string share, int level, out IntPtr buffer);

    [DllImport("netapi32.dll")]
    private static extern int NetApiBufferFree(IntPtr buffer);

    [DllImport("advapi32.dll")]
    private static extern int GetSecurityDescriptorLength(IntPtr descriptor);
}

/// <summary>Status files are written by the computer account. Anybody else pretending to be a machine stands out.</summary>
public static class StatusFileOwner
{
    public static string? Check(string path, string computer)
    {
        if (!PathRules.IsUnc(path))
        {
            // A copied folder has the engineer as owner; that says nothing.
            return null;
        }

        try
        {
            var owner = new FileInfo(path).GetAccessControl(AccessControlSections.Owner).GetOwner(typeof(NTAccount))?.Value;
            return owner is null || owner.EndsWith($@"\{computer}$", StringComparison.OrdinalIgnoreCase) ? null
                : $"Dit bestand is gemaakt door {owner} en niet door de computer zelf.";
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or IdentityNotMappedException or PrivilegeNotHeldException)
        {
            return null;
        }
    }
}
