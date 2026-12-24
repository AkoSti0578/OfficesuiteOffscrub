namespace YS.OfficeMigrator.Core.Reporting;

/// <param name="Color">Checked for colour blindness; always shown together with the name.</param>
public sealed record StateStyle(MachineState State, string Name, string Explanation, string Color);

public static class StatePresentation
{
    /// <summary>In the order in which they are shown everywhere.</summary>
    public static IReadOnlyList<StateStyle> All { get; } =
    [
        new(MachineState.Completed, "Klaar", "Microsoft 365 staat er goed op", "#1E8A5A"),
        new(MachineState.Running, "Bezig", "De migratie loopt", "#6F2C91"),
        new(MachineState.Waiting, "Wacht", "Op de gebruiker, het netwerk of een nieuwe poging", "#B884D2"),
        new(MachineState.Inventoried, "Inventaris", "Alleen gerapporteerd, niets veranderd", "#6B6B6B"),
        new(MachineState.Attention, "Aandacht", "Vraagt om een beslissing; de gebruiker heeft Office", "#D9A400"),
        new(MachineState.Failed, "Mislukt", "Gestopt voordat er iets verwijderd is", "#D4601A"),
        new(MachineState.Critical, "Kritiek", "Oude Office is weg en Microsoft 365 staat er nog niet op", "#A3182B"),
    ];

    public static StateStyle Of(MachineState state) => All.First(s => s.State == state);

    public static string Phase(MachinePhase? phase) => phase switch
    {
        MachinePhase.Precheck => "Voorcontrole",
        MachinePhase.Inventory => "Inventarisatie",
        MachinePhase.Stage => "Klaarzetten",
        MachinePhase.User => "Gebruiker",
        MachinePhase.Remove => "Verwijderen",
        MachinePhase.Reboot => "Herstart",
        MachinePhase.Install => "Installeren",
        MachinePhase.Verify => "Controleren",
        MachinePhase.Report => "Rapporteren",
        _ => "",
    };
}
