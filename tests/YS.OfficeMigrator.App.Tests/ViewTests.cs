using System.Diagnostics;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Threading;
using YS.OfficeMigrator.App.ViewModels;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.App.Tests;

/// <summary>One STA thread with one application, shared by all view tests.</summary>
public sealed class UiThread : IDisposable
{
    private readonly Dispatcher _dispatcher;
    private readonly Collector _errors = new();

    public UiThread()
    {
        using var ready = new ManualResetEventSlim();
        Dispatcher? dispatcher = null;
        var thread = new Thread(() =>
        {
            dispatcher = Dispatcher.CurrentDispatcher;
            App.UseDutch();
            new App { OpensWindow = false, ShutdownMode = ShutdownMode.OnExplicitShutdown }.InitializeComponent();
            PresentationTraceSources.Refresh();
            PresentationTraceSources.DataBindingSource.Switch.Level = SourceLevels.Warning;
            PresentationTraceSources.DataBindingSource.Listeners.Add(_errors);
            PresentationTraceSources.ResourceDictionarySource.Switch.Level = SourceLevels.Warning;
            PresentationTraceSources.ResourceDictionarySource.Listeners.Add(_errors);
            ready.Set();
            Dispatcher.Run();
        })
        { IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        ready.Wait();
        _dispatcher = dispatcher!;
    }

    /// <summary>Runs on the UI thread and fails on every binding that points to something that does not exist.</summary>
    public void Run(Action action) => _dispatcher.Invoke(() =>
    {
        _errors.Lines.Clear();
        action();
        Dispatcher.CurrentDispatcher.Invoke(() => { }, DispatcherPriority.ApplicationIdle);
        Assert.True(_errors.Lines.Count == 0, string.Join(Environment.NewLine, _errors.Lines.Distinct()));
    });

    public void Dispose() => _dispatcher.InvokeShutdown();

    private sealed class Collector : TraceListener
    {
        public List<string> Lines { get; } = [];

        public override void Write(string? message) { }

        public override void WriteLine(string? message) => Lines.Add(message ?? "");
    }
}

public sealed class ViewTests(UiThread ui) : IClassFixture<UiThread>
{
    private static MainWindow Show(MainViewModel main)
    {
        var window = new MainWindow { DataContext = main, ShowInTaskbar = false, ShowActivated = false, WindowStartupLocation = WindowStartupLocation.Manual, Left = -5000, Width = 1300, Height = 900 };
        window.Show();
        window.UpdateLayout();
        return window;
    }

    private static void Settle(Window window)
    {
        window.UpdateLayout();
        Dispatcher.CurrentDispatcher.Invoke(() => { }, DispatcherPriority.ApplicationIdle);
    }

    private static IEnumerable<T> All<T>(DependencyObject root) where T : DependencyObject
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is T match)
            {
                yield return match;
            }

            foreach (var inner in All<T>(child))
            {
                yield return inner;
            }
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void Every_step_draws_without_binding_errors(bool filledIn) => ui.Run(() =>
    {
        using var app = new TestApp();
        if (filledIn)
        {
            app.FillIn(MigrationMode.Pilot);
            app.Main.Profile.Install.PreservedXml = "<AppSettings />";
            app.Main.Profile.Removal.CleanReinstall = true;
        }

        var window = Show(app.Main);
        foreach (var step in Enum.GetValues<WizardStep>())
        {
            app.Main.GoTo(step);
            Settle(window);
            var page = All<UserControl>(window).Single();
            Assert.True(All<TextBlock>(page).Count(t => t is { IsVisible: true, Text.Length: > 0 }) > 8, $"Step {step} is almost empty");

            app.Main.ShowXml = !app.Main.ShowXml;
            Settle(window);
        }

        window.DataContext = null;
        window.Close();
    });

    [Fact]
    public void Every_behaviour_mode_and_result_draws() => ui.Run(() =>
    {
        using var app = new TestApp();
        app.FillIn(MigrationMode.Inventory);
        var window = Show(app.Main);
        app.Main.GoTo(WizardStep.User);
        foreach (var behaviour in Enum.GetValues<UserBehaviour>())
        {
            app.Main.Profile.User.Behaviour = behaviour;
            Settle(window);
        }

        app.Main.GoTo(WizardStep.Deployment);
        ((DeploymentStep)app.Main.Page).CheckShareCommand.Execute(null);
        Settle(window);
        Assert.Contains(All<TextBlock>(window), t => t.Text == "Gewone gebruikers kunnen schrijven");

        window.DataContext = null;
        window.Close();
    });

    [Fact]
    public void Dashboard_and_packages_draw() => ui.Run(() =>
    {
        using var app = new TestApp();
        var log = Directory.CreateDirectory(Path.Combine(app.Root, "log")).FullName;
        DashboardTests.Write(log, "PC-01", "critical", "Mislukt", """, "removalStarted": true, "addIns32":["Oud"], "lastError": {"code":"x","message":"Schijf vol"}, "timeline":[{"utc":"2026-12-14T08:00:00Z","phase":"install","level":"error","message":"Schijf vol"}]""");
        var window = Show(app.Main);
        app.Main.ShowDashboardCommand.Execute(null);
        Settle(window);

        app.Main.Dashboard.LogFolder = log;
        var refresh = app.Main.Dashboard.RefreshCommand.ExecuteAsync(null);
        while (!refresh.IsCompleted)
        {
            Settle(window);
        }

        app.Main.Dashboard.Selected = app.Main.Dashboard.Machines.Single();
        Settle(window);
        Assert.Contains(All<TextBlock>(window), t => t is { IsVisible: true, Text: "Schijf vol" });

        app.Main.ShowPackagesCommand.Execute(null);
        app.Main.Packages.Items.Add(new PackageItem(app.Root, "Jansen", "Pilot", @"\\s\d", TestApp.Now, TestApp.Now.AddDays(-2), TestApp.Now));
        Settle(window);
        Assert.Contains(All<TextBlock>(window), t => t.Text.StartsWith("Get Help is verlopen", StringComparison.Ordinal));

        window.DataContext = null;
        window.Close();
    });

    [Fact]
    public void Every_input_has_a_name_for_screen_readers() => ui.Run(() =>
    {
        using var app = new TestApp();
        app.FillIn(MigrationMode.Pilot);
        app.Main.Profile.User.Behaviour = UserBehaviour.TimeWindow;
        var window = Show(app.Main);
        List<string> nameless = [];
        foreach (var step in Enum.GetValues<WizardStep>())
        {
            app.Main.GoTo(step);
            Settle(window);
            foreach (var control in All<Control>(window).Where(c => c is { IsVisible: true, Focusable: true, IsTabStop: true } and (TextBoxBase or ButtonBase or Selector or DatePicker)))
            {
                var peer = System.Windows.Automation.Peers.UIElementAutomationPeer.CreatePeerForElement(control);
                if (string.IsNullOrWhiteSpace(peer?.GetName()) && string.IsNullOrWhiteSpace(AutomationProperties.GetName(control)))
                {
                    nameless.Add($"{step}: {control.GetType().Name} {control.Name} in {(VisualTreeHelper.GetParent(control) as FrameworkElement)?.GetType().Name}");
                }
            }
        }

        window.DataContext = null;
        window.Close();
        Assert.True(nameless.Count == 0, string.Join(Environment.NewLine, nameless.Distinct()));
    });
}
