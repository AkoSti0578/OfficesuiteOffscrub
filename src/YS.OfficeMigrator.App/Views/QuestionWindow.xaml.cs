using System.Windows;
using System.Windows.Controls;

namespace YS.OfficeMigrator.App.Views;

/// <summary>A question or message in the house style. The first button is the default, the last one also answers Escape.</summary>
public partial class QuestionWindow : Window
{
    private int _answer = -1;

    private QuestionWindow(string title, string text, string[] buttons)
    {
        InitializeComponent();
        Title = title;
        Heading.Text = title;
        Body.Text = text;
        for (var i = 0; i < buttons.Length; i++)
        {
            var index = i;
            var button = new Button { Content = buttons[i], Margin = new Thickness(10, 0, 0, 0), MinWidth = 96, IsDefault = i == 0, IsCancel = i == buttons.Length - 1 };
            if (i == 0)
            {
                button.SetResourceReference(StyleProperty, "Primary");
            }

            button.Click += (_, _) =>
            {
                _answer = index;
                DialogResult = true;
            };
            Buttons.Children.Add(button);
        }

        Loaded += (_, _) => ((Button)Buttons.Children[0]).Focus();
    }

    public static int Show(string title, string text, params string[] buttons)
    {
        var window = new QuestionWindow(title, text, buttons);
        if (Application.Current.MainWindow is { IsLoaded: true } owner)
        {
            window.Owner = owner;
        }
        else
        {
            window.WindowStartupLocation = WindowStartupLocation.CenterScreen;
        }

        window.ShowDialog();
        return window._answer;
    }
}
