using System.Globalization;
using System.Text;

namespace YS.OfficeMigrator.Core.Reporting;

public static class CsvExport
{
    /// <summary>Semicolons and a BOM, so Excel with Dutch settings opens it correctly.</summary>
    public static string Build(IEnumerable<MachineStatus> machines)
    {
        var csv = new StringBuilder();
        Row(csv, "Computer", "Status", "Fase", "Melding", "Foutcode", "Bijgewerkt", "Gestart", "Klaar", "Pogingen", "Uitgesteld",
            "Windows", "Build", "Office vooraf", "Office nu", "Publisher aanwezig", "32-bits invoegtoepassingen", "Waarschuwing");
        foreach (var m in machines)
        {
            Row(csv, m.Computer, StatePresentation.Of(m.State).Name, StatePresentation.Phase(m.Phase), m.Message, m.LastError?.Code,
                Time(m.UpdatedUtc), Time(m.StartedUtc), Time(m.CompletedUtc),
                m.Attempts.ToString(CultureInfo.InvariantCulture), m.DeferralsUsed.ToString(CultureInfo.InvariantCulture),
                m.Os?.Name, m.Os?.Build, Products(m.Before), Products(m.After), m.HasPublisher ? "Ja" : "Nee",
                string.Join(", ", m.AddIns32), m.FileWarning);
        }

        return csv.ToString();
    }

    public static void Save(string path, IEnumerable<MachineStatus> machines) =>
        File.WriteAllText(path, Build(machines), new UTF8Encoding(encoderShouldEmitUTF8Identifier: true));

    public static string Products(IEnumerable<InstalledOffice> products) =>
        string.Join(", ", products.Select(p => p.Architecture is null ? p.Name : $"{p.Name} ({p.Architecture})").Distinct());

    private static string Time(DateTime? utc) =>
        utc is { } t && t > DateTime.UnixEpoch ? t.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture) : "";

    private static void Row(StringBuilder csv, params string?[] cells) =>
        csv.AppendJoin(';', cells.Select(Cell)).Append("\r\n");

    private static string Cell(string? value)
    {
        var text = value ?? "";
        // The status files come from the machines. Excel would run a cell that starts like a formula.
        if (text.Length > 0 && text[0] is '=' or '+' or '-' or '@' or '\t' or '\r')
        {
            text = "'" + text;
        }

        return text.AsSpan().ContainsAny("\";\r\n") ? $"\"{text.Replace("\"", "\"\"", StringComparison.Ordinal)}\"" : text;
    }
}
