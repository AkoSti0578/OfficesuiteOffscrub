using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;

namespace YS.OfficeMigrator.App.Services;

/// <summary>Checks a signature with the same Windows function that Explorer uses, and reads who signed.</summary>
public static class Authenticode
{
    private static readonly Guid VerifyV2 = new("00AAC56B-CD44-11D0-8CC2-00C04FC295EE");

    public sealed record Signature(string Subject, string RootSubject, DateTime? SignedUtc);

    /// <summary>Null when the file is not signed, was changed afterwards, or the chain is not trusted.</summary>
    public static Signature? Verify(string path)
    {
        var file = new FileInfoNative { Size = (uint)Marshal.SizeOf<FileInfoNative>(), Path = Marshal.StringToHGlobalUni(path) };
        var fileMemory = Marshal.AllocHGlobal(Marshal.SizeOf<FileInfoNative>());
        Marshal.StructureToPtr(file, fileMemory, false);
        var data = new TrustData
        {
            Size = (uint)Marshal.SizeOf<TrustData>(),
            UiChoice = 2, // none
            RevocationChecks = 0,
            UnionChoice = 1, // file
            File = fileMemory,
            StateAction = 1, // verify and keep the state for reading the signer
            ProviderFlags = 0x00000100 | 0x00001000, // no user interface for a missing revocation server, only cached revocation lists
        };
        var action = VerifyV2;
        try
        {
            if (WinVerifyTrust(new IntPtr(-1), ref action, ref data) != 0)
            {
                return null;
            }

            var provider = WTHelperProvDataFromStateData(data.State);
            var signer = provider == IntPtr.Zero ? IntPtr.Zero : WTHelperGetProvSignerFromChain(provider, 0, false, 0);
            if (signer == IntPtr.Zero)
            {
                return null;
            }

            var info = Marshal.PtrToStructure<ProviderSigner>(signer);
            var chain = Enumerable.Range(0, (int)info.ChainLength)
                .Select(i => Marshal.PtrToStructure<ProviderCertificate>(info.Chain + (i * Marshal.SizeOf<ProviderCertificate>())).Certificate)
                .Select(context => new X509Certificate2(context)).ToList();
            DateTime? signed = info.CounterSigners > 0 && info.VerifyAsOf.dwHighDateTime != 0
                ? DateTime.FromFileTimeUtc(((long)info.VerifyAsOf.dwHighDateTime << 32) | (uint)info.VerifyAsOf.dwLowDateTime) : null;
            return chain.Count == 0 ? null : new Signature(chain[0].Subject, chain[^1].Subject, signed);
        }
        finally
        {
            data.StateAction = 2; // close
            _ = WinVerifyTrust(new IntPtr(-1), ref action, ref data);
            Marshal.FreeHGlobal(fileMemory);
            Marshal.FreeHGlobal(file.Path);
        }
    }

    /// <summary>Valid, signed by Microsoft Corporation, and rooted in Microsoft's own certificate.</summary>
    public static bool IsMicrosoft(Signature? signature) => signature is not null &&
        signature.Subject.Contains("O=Microsoft Corporation", StringComparison.Ordinal) &&
        signature.RootSubject.Contains("Microsoft Root", StringComparison.Ordinal);

    [DllImport("wintrust.dll")]
    private static extern int WinVerifyTrust(IntPtr window, ref Guid action, ref TrustData data);

    [DllImport("wintrust.dll")]
    private static extern IntPtr WTHelperProvDataFromStateData(IntPtr state);

    [DllImport("wintrust.dll")]
    private static extern IntPtr WTHelperGetProvSignerFromChain(IntPtr provider, uint index, [MarshalAs(UnmanagedType.Bool)] bool counterSigner, uint counterIndex);

    [StructLayout(LayoutKind.Sequential)]
    private struct FileInfoNative
    {
        public uint Size;
        public IntPtr Path;
        public IntPtr Handle;
        public IntPtr KnownSubject;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct TrustData
    {
        public uint Size;
        public IntPtr PolicyCallback;
        public IntPtr SipClient;
        public uint UiChoice;
        public uint RevocationChecks;
        public uint UnionChoice;
        public IntPtr File;
        public uint StateAction;
        public IntPtr State;
        public IntPtr UrlReference;
        public uint ProviderFlags;
        public uint UiContext;
        public IntPtr SignatureSettings;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProviderSigner
    {
        public uint Size;
        public System.Runtime.InteropServices.ComTypes.FILETIME VerifyAsOf;
        public uint ChainLength;
        public IntPtr Chain;
        public uint SignerType;
        public IntPtr Signer;
        public uint Error;
        public uint CounterSigners;
        public IntPtr CounterSignerList;
        public IntPtr ChainContext;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProviderCertificate
    {
        public uint Size;
        public IntPtr Certificate;
        public int Commercial;
        public int TrustedRoot;
        public int SelfSigned;
        public int TestCertificate;
        public uint RevokedReason;
        public uint Confidence;
        public uint Error;
        public IntPtr TrustListContext;
        public int TrustListSignerCertificate;
        public IntPtr CtlContext;
        public uint CtlError;
        public int IsCyclic;
        public IntPtr ChainElement;
    }
}
