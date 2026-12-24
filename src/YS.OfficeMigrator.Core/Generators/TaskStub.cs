using System.Text;

namespace YS.OfficeMigrator.Core.Generators;

/// <summary>Turns Gpo/TaskStub.ps1 into the single command line of the GPO task.</summary>
public static class TaskStub
{
    public const string Command = @"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe";

    private static readonly Lazy<string> Template = new(() =>
    {
        using var stream = typeof(TaskStub).Assembly.GetManifestResourceStream("TaskStub.ps1")
            ?? throw new InvalidOperationException("TaskStub.ps1 is not embedded.");
        using var reader = new StreamReader(stream);
        return Minify(reader.ReadToEnd());
    });

    public static string BuildArguments(string sharePath, string logPath, string bootstrapHash, string manifestHash)
    {
        var script = Template.Value
            .Replace("__SHARE__", Literal(sharePath), StringComparison.Ordinal)
            .Replace("__LOG__", Literal(logPath), StringComparison.Ordinal)
            .Replace("__BOOTSTRAPHASH__", Hash(bootstrapHash), StringComparison.Ordinal)
            .Replace("__MANIFESTHASH__", Hash(manifestHash), StringComparison.Ordinal);

        // Group Policy Preferences would expand %…% and a double quote would end the -Command argument.
        if (script.AsSpan().ContainsAny('"', '%'))
        {
            throw new InvalidOperationException("The task command contains a double quote or percent sign.");
        }

        return $"-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -Command \"& {{{script}}}\"";
    }

    private static string Minify(string source)
    {
        var builder = new StringBuilder();
        foreach (var line in source.Split('\n').Select(l => l.Trim()).Where(l => l.Length > 0 && l[0] != '#'))
        {
            builder.Append(line);
        }

        return builder.ToString();
    }

    private static string Literal(string path)
    {
        if (path.AsSpan().ContainsAny("\"%\r\n"))
        {
            throw new ArgumentException("The path cannot be used in a Group Policy task.", nameof(path));
        }

        // PowerShell treats typographic single quotes as string delimiters too.
        var builder = new StringBuilder();
        foreach (var c in path)
        {
            builder.Append(c);
            if (c is '\'' or '\u2018' or '\u2019' or '\u201A' or '\u201B')
            {
                builder.Append(c);
            }
        }

        return builder.ToString();
    }

    private static string Hash(string hash) =>
        hash.Length == 64 && hash.All(char.IsAsciiHexDigit)
            ? hash.ToUpperInvariant()
            : throw new ArgumentException("A SHA256 hash of 64 hexadecimal digits is expected.", nameof(hash));
}
