using YS.OfficeMigrator.App.ViewModels;
using YS.OfficeMigrator.Core.Reporting;

namespace YS.OfficeMigrator.App.Tests;

public sealed class DashboardTests : IDisposable
{
    private readonly TestApp _app = new();
    private readonly string _log;

    public DashboardTests()
    {
        _log = Directory.CreateDirectory(Path.Combine(_app.Root, "log")).FullName;
        Write("PC-01", "completed", "Klaar");
        Write("PC-02", "critical", "Installatie mislukt", """, "removalStarted": true, "lastError": {"code":"x","message":"Schijf vol","phase":"install"}, "timeline":[{"utc":"2026-12-14T08:00:00Z","phase":"install","level":"error","message":"Schijf vol"}]""");
        Write("PC-03", "waiting", "Uitgesteld");
    }

    private DashboardViewModel Dashboard => _app.Main.Dashboard;

    public void Dispose() => _app.Dispose();

    internal static void Write(string folder, string computer, string state, string message, string extra = "") => File.WriteAllText(Path.Combine(folder, computer + ".json"),
        $$"""{"schemaVersion":1,"computer":"{{computer}}","state":"{{state}}","phase":"report","message":"{{message}}","updatedUtc":"{{DateTime.UtcNow.AddMinutes(-5):s}}Z","os":{"name":"Windows 11 Pro","build":"26100"}{{extra}}}""");

    private void Write(string computer, string state, string message, string extra = "") => Write(_log, computer, state, message, extra);

    private async Task LoadAsync()
    {
        Dashboard.LogFolder = _log;
        await Dashboard.RefreshCommand.ExecuteAsync(null);
    }

    [Fact]
    public async Task Counts_and_puts_the_most_urgent_machine_first()
    {
        await LoadAsync();
        Assert.Null(Dashboard.Error);
        Assert.Equal(3, Dashboard.Total);
        Assert.Equal("PC-02", Dashboard.Machines[0].Computer);
        Assert.Equal(1, Dashboard.Tiles.Single(t => t.Style.State == MachineState.Critical).Count);
        Assert.True(Assert.Single(Dashboard.Machines[0].Timeline).IsError);
    }

    [Fact]
    public async Task Filters_on_state_and_text()
    {
        await LoadAsync();
        Dashboard.ToggleCommand.Execute(Dashboard.Tiles.Single(t => t.Style.State == MachineState.Waiting));
        Assert.Equal("PC-03", Assert.Single(Dashboard.Machines).Computer);
        Dashboard.ClearFilterCommand.Execute(null);
        Dashboard.Search = "schijf VOL";
        Assert.Equal("PC-02", Assert.Single(Dashboard.Machines).Computer);
    }

    [Fact]
    public async Task Refresh_keeps_the_selection_and_reads_new_machines()
    {
        await LoadAsync();
        Dashboard.Selected = Dashboard.Machines[1];
        var name = Dashboard.Selected.Computer;
        Write("PC-04", "running", "Bezig");
        await Dashboard.RefreshCommand.ExecuteAsync(null);
        Assert.Equal(4, Dashboard.Total);
        Assert.Equal(name, Dashboard.Selected?.Computer);
    }

    [Fact]
    public async Task Unreachable_folder_keeps_the_last_known_state_and_says_so()
    {
        await LoadAsync();
        Dashboard.LogFolder = Path.Combine(_log, "weg");
        await Dashboard.RefreshCommand.ExecuteAsync(null);
        Assert.NotNull(Dashboard.Error);
        Assert.Equal(3, Dashboard.Total);
    }

    [Fact]
    public async Task Exports_the_filtered_table_and_the_customer_report()
    {
        await LoadAsync();
        Dashboard.Search = "PC-02";
        _app.Desktop.File = Path.Combine(_app.Root, "uit.csv");
        Dashboard.ExportCsvCommand.Execute(null);
        Assert.Equal(2, File.ReadAllLines(_app.Desktop.File).Length);

        _app.Main.Profile.Project.CustomerName = "Jansen";
        _app.Desktop.File = Path.Combine(_app.Root, "uit.html");
        Dashboard.ExportReportCommand.Execute(null);
        Assert.Contains("PC-02", File.ReadAllText(_app.Desktop.File));
        Assert.Contains(_app.Desktop.File, _app.Desktop.Opened);

        _app.Desktop.File = Path.Combine(_app.Root, "bestaat-niet", "uit.csv");
        Dashboard.ExportCsvCommand.Execute(null);
        Assert.NotNull(Dashboard.Error);
    }
}
