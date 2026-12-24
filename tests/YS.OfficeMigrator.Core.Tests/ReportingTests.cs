using System.Text.Json;
using System.Text.Json.Serialization;
using YS.OfficeMigrator.Core.Reporting;

namespace YS.OfficeMigrator.Core.Tests;

public sealed class ReportingTests : IDisposable
{
    private readonly string _folder = Directory.CreateTempSubdirectory("yslog").FullName;

    public void Dispose() => Directory.Delete(_folder, recursive: true);

    private void Write(string name, string json) => File.WriteAllText(Path.Combine(_folder, name), json);

    private const string Critical = """
        {"schemaVersion":1,"computer":"PC-01","state":"critical","phase":"install","message":"Installatie mislukt","removalStarted":true,
         "updatedUtc":"2026-12-14T09:00:00Z","attempts":2,"os":{"name":"Windows 11 Pro","build":"26100"},
         "lastError":{"code":"install.exitcode","message":"Office kon niet worden gedownload","phase":"install"},
         "before":[{"name":"Office 2010 <Pro>","technology":"MSI","architecture":"x86","languages":["nl-nl"]}],
         "timeline":[{"utc":"2026-12-14T08:00:00Z","phase":"remove","level":"info","message":"Klaar"}],
         "addIns32":["OudePlugin"],"hasPublisher":true}
        """;

    [Fact]
    public void Reads_all_machines_and_reports_broken_files()
    {
        Write("PC-01.json", Critical);
        Write("PC-02.json", """{"schemaVersion":1,"computer":"PC-02","state":"completed","updatedUtc":"2026-12-14T09:00:00Z"}""");
        Write("PC-03.json", "{ half geschreven");
        Write("PC-04.json", "");
        Write("PC-05.json", """{"schemaVersion":1,"computer":"PC-99","state":"completed","before":null,"timeline":null}""");
        var snapshot = new StatusReader().Read(_folder);

        Assert.Equal(["PC-01", "PC-02", "PC-05"], snapshot.Machines.Select(m => m.Computer));
        Assert.Equal(1, snapshot.Count(MachineState.Critical));
        Assert.Equal(2, snapshot.Problems.Count);
        Assert.Contains("PC-99", snapshot.Machines[2].FileWarning);
        Assert.Empty(snapshot.Machines[2].Before);
        Assert.Equal(MachinePhase.Install, snapshot.Machines[0].LastError!.Phase);
    }

    /// <summary>The client scripts wrote this file on a simulated machine; their tests check that it is still the same format.</summary>
    [Fact]
    public void Reads_everything_the_client_reports()
    {
        var text = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Golden", "status.client.json"));
        var strict = new JsonSerializerOptions(MachineStatus.JsonOptions) { UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow };
        Assert.NotNull(JsonSerializer.Deserialize<MachineStatus>(text, strict));

        Write("PC-TEST01.json", text);
        var machine = new StatusReader().Read(_folder).Machines.Single();
        Assert.Null(machine.FileWarning);
        Assert.Equal((MachineState.Critical, true), (machine.State, machine.RemovalStarted));
        Assert.NotNull(machine.LastError!.Phase);
        Assert.NotEmpty(machine.LastError.Message);
        Assert.Equal(("Microsoft Office Professional Plus 2010", "MSI", "x86"), (machine.Before[0].Name, machine.Before[0].Technology, machine.Before[0].Architecture));
        Assert.NotEmpty(machine.Before[0].Languages);
        Assert.NotEmpty(machine.Os!.Name);
        Assert.All(machine.Timeline, e => Assert.True(e.Utc.Year > 2020 && e.Message.Length > 0 && e.Phase is not null));
        Assert.NotNull(machine.StartedUtc);
        Assert.NotNull(machine.NextAttemptUtc);
        Assert.Equal(MachinePhase.Stage, machine.Timeline.Single(e => e.Message.Contains("staat klaar", StringComparison.Ordinal)).Phase);
    }

    [Fact]
    public void Reinstalled_machine_with_a_second_file_counts_once()
    {
        Write("PC-01.json", Critical);
        Write("PC-01.2.json", """{"schemaVersion":1,"computer":"PC-01","state":"completed","updatedUtc":"2026-12-20T09:00:00Z"}""");
        var machine = new StatusReader().Read(_folder).Machines.Single();
        Assert.Equal(("PC-01", MachineState.Completed, null), (machine.Computer, machine.State, machine.FileWarning));
    }

    [Fact]
    public void Refused_start_is_visible_but_never_hides_a_critical_machine()
    {
        Write("PC-01.json", Critical);
        Write("PC-01.start.json", """{"schemaVersion":1,"message":"Hash klopt niet"}""");
        Write("PC-02.start.json", """{"schemaVersion":1,"message":"Hash klopt niet"}""");
        var snapshot = new StatusReader().Read(_folder);
        Assert.Equal(MachineState.Critical, snapshot.Machines.Single(m => m.Computer == "PC-01").State);
        var refused = snapshot.Machines.Single(m => m.Computer == "PC-02");
        Assert.Equal(MachineState.Attention, refused.State);
        Assert.Equal("Hash klopt niet", refused.Message);
    }

    [Theory]
    [InlineData("running", true, 5, MachineState.Critical)]
    [InlineData("waiting", true, 5, MachineState.Critical)]
    [InlineData("running", true, 3, MachineState.Running)]
    [InlineData("running", false, 50, MachineState.Running)]
    [InlineData("completed", true, 50, MachineState.Completed)]
    public void Machine_that_falls_silent_after_removal_turns_red(string state, bool removalStarted, int hours, MachineState expected)
    {
        var now = new DateTime(2026, 12, 14, 12, 0, 0, DateTimeKind.Utc);
        Write("PC-01.json", $$"""{"schemaVersion":1,"computer":"PC-01","state":"{{state}}","removalStarted":{{(removalStarted ? "true" : "false")}},"updatedUtc":"{{now.AddHours(-hours):s}}Z"}""");
        Assert.Equal(expected, new StatusReader { UtcNow = () => now }.Read(_folder).Machines.Single().State);
    }

    [Fact]
    public void Changed_file_is_read_again()
    {
        var reader = new StatusReader();
        Write("PC-01.json", Critical);
        reader.Read(_folder);
        Write("PC-01.json", """{"schemaVersion":1,"computer":"PC-01","state":"completed"}""");
        Assert.Equal(MachineState.Completed, reader.Read(_folder).Machines.Single().State);
    }

    [Fact]
    public void Csv_is_safe_to_open_in_excel()
    {
        var csv = CsvExport.Build([new MachineStatus { Computer = "PC;1", State = MachineState.Failed, Message = "=cmd|' /C calc'!A0" }]);
        var line = csv.Split("\r\n")[1];
        Assert.StartsWith("\"PC;1\";Mislukt;", line);
        Assert.Contains(";'=cmd|", line);
    }

    [Fact]
    public void Customer_report_encodes_input_and_shows_what_needs_attention()
    {
        Write("PC-01.json", Critical);
        var html = CustomerReport.Build("Jansen & Zoön", new StatusReader().Read(_folder), Sample.Now);
        Assert.Contains("Jansen &amp; Zo&#246;n", html);
        Assert.Contains("Office 2010 &lt;Pro&gt; (x86)", html);
        Assert.Contains("Office kon niet worden gedownload", html);
        Assert.Contains("OudePlugin", html);
        Assert.Contains("zonder Office", html);
        Assert.DoesNotContain("<Pro>", html);
    }

    [Fact]
    public void Empty_folder_gives_an_empty_report() =>
        Assert.Contains("nog geen machines", CustomerReport.Build("X", new StatusReader().Read(_folder), Sample.Now));

    [Fact]
    public void Unreachable_folder_is_an_error_not_an_empty_dashboard() =>
        Assert.Throws<DirectoryNotFoundException>(() => new StatusReader().Read(Path.Combine(_folder, "weg")));
}
