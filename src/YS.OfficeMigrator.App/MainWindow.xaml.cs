using System.Windows;
using YS.OfficeMigrator.Core;

namespace YS.OfficeMigrator.App;

public partial class MainWindow : Window
{
    public MainWindow()
    {
        InitializeComponent();
        Title = Branding.ProductName;
    }
}
