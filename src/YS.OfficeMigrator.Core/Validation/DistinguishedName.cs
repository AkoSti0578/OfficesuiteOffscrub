namespace YS.OfficeMigrator.Core.Validation;

/// <summary>Just enough DN parsing to protect against linking a GPO to the wrong place.</summary>
public sealed class DistinguishedName
{
    private DistinguishedName(IReadOnlyList<(string Type, string Value)> parts) => Parts = parts;

    public IReadOnlyList<(string Type, string Value)> Parts { get; }

    public bool IsOrganizationalUnit => Parts[0].Type == "OU";

    public bool IsDomainRoot => Parts[0].Type == "DC";

    public string DomainFqdn => string.Join('.', Parts.Where(p => p.Type == "DC").Select(p => p.Value));

    public static DistinguishedName? TryParse(string? text)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return null;
        }

        var parts = new List<(string, string)>();
        foreach (var part in SplitUnescaped(text.Trim()))
        {
            var equals = part.IndexOf('=');
            if (equals <= 0 || equals == part.Length - 1)
            {
                return null;
            }

            var type = part[..equals].Trim().ToUpperInvariant();
            if (type is not ("OU" or "CN" or "DC"))
            {
                return null;
            }

            parts.Add((type, part[(equals + 1)..].Trim()));
        }

        // A usable DN ends in the domain components, and nothing follows them.
        var firstDc = parts.FindIndex(p => p.Item1 == "DC");
        return firstDc < 0 || parts.Skip(firstDc).Any(p => p.Item1 != "DC") ? null : new DistinguishedName(parts);
    }

    private static IEnumerable<string> SplitUnescaped(string text)
    {
        var start = 0;
        for (var i = 0; i < text.Length; i++)
        {
            if (text[i] == '\\')
            {
                i++;
            }
            else if (text[i] == ',')
            {
                yield return text[start..i];
                start = i + 1;
            }
        }

        yield return text[start..];
    }
}
