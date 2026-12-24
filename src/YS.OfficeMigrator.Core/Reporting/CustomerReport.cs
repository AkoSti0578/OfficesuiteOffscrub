using System.Globalization;
using System.Text;
using YS.OfficeMigrator.Core.Generators;
using static YS.OfficeMigrator.Core.Generators.HtmlPage;

namespace YS.OfficeMigrator.Core.Reporting;

/// <summary>One HTML file for the customer: where the migration stands and what still needs attention.</summary>
public static class CustomerReport
{
    private static readonly CultureInfo Dutch = CultureInfo.GetCultureInfo("nl-NL");

    public static string Build(string customer, StatusSnapshot snapshot, DateTime localNow, byte[]? customerLogo = null)
    {
        var machines = snapshot.Machines;
        var body = new StringBuilder();
        var states = StatePresentation.All.Select(s => (Style: s, Count: snapshot.Count(s.State))).Where(s => s.Count > 0).ToList();

        var done = snapshot.Count(MachineState.Completed);
        var critical = snapshot.Count(MachineState.Critical);
        body.Append("<div class=\"tegels\">")
            .Append(Tile(machines.Count, "machines"))
            .Append(Tile(done, "klaar"))
            .Append(Tile(snapshot.Count(MachineState.Running) + snapshot.Count(MachineState.Waiting), "bezig of wachtend"))
            .Append(Tile(snapshot.Count(MachineState.Failed) + snapshot.Count(MachineState.Attention), "vragen aandacht"));
        if (critical > 0)
        {
            body.Append(Tile(critical, "zonder Office", "rood"));
        }

        body.Append("</div>");

        if (machines.Count > 0)
        {
            body.Append("<div class=\"balk\" role=\"img\" aria-label=\"").Append(E(string.Join(", ", states.Select(s => $"{s.Style.Name}: {s.Count}")))).Append("\">");
            foreach (var (style, count) in states)
            {
                body.Append(CultureInfo.InvariantCulture, $"<span style=\"flex:{count};background:{style.Color}\" title=\"{E(style.Name)}: {count}\"></span>");
            }

            body.Append("</div><div class=\"legenda\">");
            foreach (var (style, count) in states)
            {
                body.Append(CultureInfo.InvariantCulture, $"<span><i class=\"stip\" style=\"background:{style.Color}\"></i>{E(style.Name)}: {count}</span>");
            }

            body.Append("</div>");
        }
        else
        {
            body.Append("<p>Er hebben zich nog geen machines gemeld.</p>");
        }

        foreach (var state in new[] { MachineState.Critical, MachineState.Failed, MachineState.Attention })
        {
            Section(body, state, machines);
        }

        var publisher = machines.Where(m => m.HasPublisher).Select(m => m.Computer).ToList();
        if (publisher.Count > 0)
        {
            body.Append("<h2>Publisher</h2><p>Publisher maakt sinds oktober 2026 geen deel meer uit van Microsoft 365. Op deze machines stond het programma. " +
                "Zet .pub-bestanden die nog nodig zijn om naar PDF of Word:</p><p>").Append(E(string.Join(", ", publisher))).Append("</p>");
        }

        var addIns = machines.Where(m => m.AddIns32.Count > 0).ToList();
        if (addIns.Count > 0)
        {
            body.Append("<h2>32-bits invoegtoepassingen</h2><p>Deze werken niet in 64-bit Office. Vraag de leverancier om een 64-bits versie.</p>" +
                "<table><thead><tr><th>Computer</th><th>Invoegtoepassing</th></tr></thead><tbody>");
            foreach (var m in addIns)
            {
                body.Append("<tr><td>").Append(E(m.Computer)).Append("</td><td>").Append(E(string.Join(", ", m.AddIns32))).Append("</td></tr>");
            }

            body.Append("</tbody></table>");
        }

        if (machines.Count > 0)
        {
            body.Append("<h2>Alle machines</h2><table><thead><tr><th>Computer</th><th>Status</th><th>Vooraf</th><th>Nu</th></tr></thead><tbody>");
            foreach (var m in machines)
            {
                var style = StatePresentation.Of(m.State);
                body.Append("<tr><td>").Append(E(m.Computer)).Append("</td><td><i class=\"stip\" style=\"background:").Append(style.Color).Append("\"></i>")
                    .Append(E(style.Name)).Append("</td><td>").Append(E(CsvExport.Products(m.Before))).Append("</td><td>")
                    .Append(E(CsvExport.Products(m.After))).Append("</td></tr>");
            }

            body.Append("</tbody></table>");
        }

        return HtmlPage.Build($"Office-migratie {customer.Trim()}", $"Stand van {localNow.ToString("dddd d MMMM yyyy, HH:mm", Dutch)}", body.ToString(), customerLogo);
    }

    private static void Section(StringBuilder body, MachineState state, IReadOnlyList<MachineStatus> all)
    {
        var machines = all.Where(m => m.State == state).ToList();
        if (machines.Count == 0)
        {
            return;
        }

        var style = StatePresentation.Of(state);
        body.Append("<h2>").Append(E(style.Name)).Append("</h2><p>").Append(E(style.Explanation)).Append(".</p><table><thead><tr><th>Computer</th><th>Reden</th><th>Laatst gemeld</th></tr></thead><tbody>");
        foreach (var m in machines)
        {
            body.Append("<tr><td>").Append(E(m.Computer)).Append("</td><td>").Append(E(m.LastError?.Message is { Length: > 0 } error ? error : m.Message))
                .Append("</td><td>").Append(E(m.UpdatedUtc.ToLocalTime().ToString("d MMM HH:mm", Dutch))).Append("</td></tr>");
        }

        body.Append("</tbody></table>");
    }

    private static string Tile(int value, string label, string? style = null) =>
        $"<div class=\"tegel{(style is null ? "" : " " + style)}\"><strong>{value.ToString("N0", Dutch)}</strong>{E(label)}</div>";
}
