using System.Windows.Controls;
using System.Windows.Threading;
using YS.OfficeMigrator.App.ViewModels;

namespace YS.OfficeMigrator.App.Views;

public partial class DashboardView : UserControl
{
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromSeconds(30) };

    public DashboardView()
    {
        InitializeComponent();
        _timer.Tick += (_, _) =>
        {
            if (DataContext is DashboardViewModel { AutoRefresh: true, IsLoaded: true } dashboard && !dashboard.RefreshCommand.IsRunning)
            {
                dashboard.RefreshCommand.Execute(null);
            }
        };
        Loaded += (_, _) => _timer.Start();
        Unloaded += (_, _) => _timer.Stop();
    }
}
