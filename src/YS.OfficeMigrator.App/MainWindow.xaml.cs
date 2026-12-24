using System.ComponentModel;
using System.Windows;
using System.Windows.Media.Imaging;
using YS.OfficeMigrator.App.ViewModels;

namespace YS.OfficeMigrator.App;

public partial class MainWindow : Window
{
    public MainWindow()
    {
        InitializeComponent();
        ShowLogo();
        // On a small screen the window must not open larger than the desktop.
        Width = Math.Min(Width, SystemParameters.WorkArea.Width);
        Height = Math.Min(Height, SystemParameters.WorkArea.Height);
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        base.OnClosing(e);
        if (DataContext is MainViewModel main)
        {
            var busy = main.Page is GenerateStep { Work.IsRunning: true } || main.Packages.Work.IsRunning;
            e.Cancel = busy && main.Services.Desktop.Ask("Er wordt nog gewerkt", "Het pakket is nog niet klaar. Als u nu sluit, blijft er een onvolledige map achter.", "Doorgaan met werken", "Toch sluiten") != 1
                || !main.ConfirmLosingChanges();
        }
    }

    /// <summary>The logo is optional at build time; without it the name is shown as text.</summary>
    private void ShowLogo()
    {
        try
        {
            if (Application.GetResourceStream(new Uri("pack://application:,,,/Assets/logo.png")) is { } resource)
            {
                using var stream = resource.Stream;
                Logo.Source = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                Logo.Visibility = Visibility.Visible;
                Wordmark.Visibility = Visibility.Collapsed;
            }
        }
        catch (System.IO.IOException)
        {
            // Not part of this build.
        }
    }
}
