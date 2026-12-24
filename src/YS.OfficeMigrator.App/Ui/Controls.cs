using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using YS.OfficeMigrator.App.ViewModels;

namespace YS.OfficeMigrator.App.Ui;

/// <summary>A line icon. The attached Glyph property puts one inside a button.</summary>
public sealed class Icon : Control
{
    public static readonly DependencyProperty DataProperty = DependencyProperty.Register(nameof(Data), typeof(Geometry), typeof(Icon));
    public static readonly DependencyProperty ThicknessProperty = DependencyProperty.Register(nameof(Thickness), typeof(double), typeof(Icon), new PropertyMetadata(1.9));
    public static readonly DependencyProperty GlyphProperty = DependencyProperty.RegisterAttached("Glyph", typeof(Geometry), typeof(Icon));

    public Geometry? Data { get => (Geometry?)GetValue(DataProperty); set => SetValue(DataProperty, value); }

    public double Thickness { get => (double)GetValue(ThicknessProperty); set => SetValue(ThicknessProperty, value); }

    public static Geometry? GetGlyph(DependencyObject o) => (Geometry?)o.GetValue(GlyphProperty);

    public static void SetGlyph(DependencyObject o, Geometry? value) => o.SetValue(GlyphProperty, value);
}

/// <summary>A page with a title, an introduction and content that scrolls.</summary>
public sealed class PageFrame : ContentControl
{
    public static readonly DependencyProperty TitleProperty = DependencyProperty.Register(nameof(Title), typeof(string), typeof(PageFrame));
    public static readonly DependencyProperty IntroProperty = DependencyProperty.Register(nameof(Intro), typeof(string), typeof(PageFrame));

    public string? Title { get => (string?)GetValue(TitleProperty); set => SetValue(TitleProperty, value); }

    public string? Intro { get => (string?)GetValue(IntroProperty); set => SetValue(IntroProperty, value); }
}

/// <summary>
/// An input with its label, hint and the validation message that belongs to it. Codes lists the validation codes, the
/// issues themselves are inherited from the window, so no view has to pass them on.
/// </summary>
public sealed class Field : ContentControl
{
    public static readonly DependencyProperty LabelProperty = DependencyProperty.Register(nameof(Label), typeof(string), typeof(Field));
    public static readonly DependencyProperty HintTextProperty = DependencyProperty.Register(nameof(HintText), typeof(string), typeof(Field));
    public static readonly DependencyProperty CodesProperty = DependencyProperty.Register(nameof(Codes), typeof(string), typeof(Field), new PropertyMetadata("", (d, _) => ((Field)d).Update()));
    public static readonly DependencyProperty ProblemProperty = DependencyProperty.Register(nameof(Problem), typeof(IssueItem), typeof(Field));
    public static readonly DependencyProperty HintProperty = DependencyProperty.RegisterAttached("Hint", typeof(string), typeof(Field));
    public static readonly DependencyProperty PlaceholderProperty = DependencyProperty.RegisterAttached("Placeholder", typeof(string), typeof(Field));

    public static readonly DependencyProperty IssuesProperty = DependencyProperty.RegisterAttached("Issues", typeof(IReadOnlyList<IssueItem>), typeof(Field),
        new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.Inherits, (d, _) => (d as Field)?.Update()));

    public string? Label { get => (string?)GetValue(LabelProperty); set => SetValue(LabelProperty, value); }

    public string? HintText { get => (string?)GetValue(HintTextProperty); set => SetValue(HintTextProperty, value); }

    /// <summary>Validation codes separated by spaces. A code that ends in * matches everything that starts like it.</summary>
    public string Codes { get => (string)GetValue(CodesProperty); set => SetValue(CodesProperty, value); }

    public IssueItem? Problem { get => (IssueItem?)GetValue(ProblemProperty); set => SetValue(ProblemProperty, value); }

    public static string? GetHint(DependencyObject o) => (string?)o.GetValue(HintProperty);

    public static void SetHint(DependencyObject o, string? value) => o.SetValue(HintProperty, value);

    public static string? GetPlaceholder(DependencyObject o) => (string?)o.GetValue(PlaceholderProperty);

    public static void SetPlaceholder(DependencyObject o, string? value) => o.SetValue(PlaceholderProperty, value);

    public static IReadOnlyList<IssueItem>? GetIssues(DependencyObject o) => (IReadOnlyList<IssueItem>?)o.GetValue(IssuesProperty);

    public static void SetIssues(DependencyObject o, IReadOnlyList<IssueItem>? value) => o.SetValue(IssuesProperty, value);

    protected override void OnContentChanged(object oldContent, object newContent)
    {
        base.OnContentChanged(oldContent, newContent);
        // Screen readers announce the label together with the input.
        if (newContent is DependencyObject input && Label is not null)
        {
            System.Windows.Automation.AutomationProperties.SetName(input, Label);
        }
    }

    private void Update()
    {
        var codes = Codes.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        Problem = GetIssues(this)?.FirstOrDefault(i => i.ShowInline && codes.Any(c =>
            c.EndsWith('*') ? i.Code.StartsWith(c[..^1], StringComparison.Ordinal) : i.Code == c));
    }
}

/// <summary>A whole number with buttons. Text that is not a number goes back to the last valid value.</summary>
[TemplatePart(Name = "PART_Text", Type = typeof(TextBox))]
[TemplatePart(Name = "PART_Less", Type = typeof(RepeatButton))]
[TemplatePart(Name = "PART_More", Type = typeof(RepeatButton))]
public sealed class NumberBox : Control
{
    public static readonly DependencyProperty ValueProperty = DependencyProperty.Register(nameof(Value), typeof(int), typeof(NumberBox),
        new FrameworkPropertyMetadata(0, FrameworkPropertyMetadataOptions.BindsTwoWayByDefault, (d, _) => ((NumberBox)d).Show()));

    private TextBox? _text;

    public int Value { get => (int)GetValue(ValueProperty); set => SetValue(ValueProperty, value); }

    public int Minimum { get; set; }

    public int Maximum { get; set; } = 1000;

    public int Step { get; set; } = 1;

    public override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        _text = (TextBox)GetTemplateChild("PART_Text");
        ((RepeatButton)GetTemplateChild("PART_Less")).Click += (_, _) => Move(-Step);
        ((RepeatButton)GetTemplateChild("PART_More")).Click += (_, _) => Move(Step);
        _text.LostKeyboardFocus += (_, _) => Commit();
        _text.PreviewKeyDown += (_, e) =>
        {
            if (e.Key is Key.Up or Key.Down)
            {
                Commit();
                Move(e.Key == Key.Up ? Step : -Step);
                e.Handled = true;
            }
            else if (e.Key == Key.Enter)
            {
                Commit();
            }
        };
        _text.TextChanged += (_, _) =>
        {
            // Valid numbers count at once, so the summary follows while typing.
            if (int.TryParse(_text.Text, NumberStyles.None, CultureInfo.CurrentCulture, out var number) && number >= Minimum && number <= Maximum)
            {
                SetCurrentValue(ValueProperty, number);
            }
        };
        System.Windows.Automation.AutomationProperties.SetName(_text, System.Windows.Automation.AutomationProperties.GetName(this));
        Show();
    }

    private void Move(int difference) => SetCurrentValue(ValueProperty, Math.Clamp(Value + difference, Minimum, Maximum));

    private void Commit()
    {
        if (int.TryParse(_text!.Text, NumberStyles.Integer, CultureInfo.CurrentCulture, out var number))
        {
            SetCurrentValue(ValueProperty, Math.Clamp(number, Minimum, Maximum));
        }

        Show();
    }

    private void Show()
    {
        var text = Value.ToString(CultureInfo.CurrentCulture);
        if (_text is not null && _text.Text != text)
        {
            _text.Text = text;
        }
    }
}

/// <summary>Divides its width over its children by weight, with a gap in between. A small part stays visible.</summary>
public sealed class ShareBar : Panel
{
    private const double Gap = 2;
    private const double Smallest = 6;

    public static readonly DependencyProperty WeightProperty = DependencyProperty.RegisterAttached("Weight", typeof(double), typeof(ShareBar),
        new FrameworkPropertyMetadata(0.0, FrameworkPropertyMetadataOptions.AffectsParentArrange));

    public static double GetWeight(UIElement e) => (double)e.GetValue(WeightProperty);

    public static void SetWeight(UIElement e, double value) => e.SetValue(WeightProperty, value);

    protected override Size MeasureOverride(Size availableSize)
    {
        foreach (UIElement child in InternalChildren)
        {
            child.Measure(availableSize);
        }

        return new Size(0, 0);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var children = InternalChildren.Cast<UIElement>().ToList();
        var total = children.Sum(GetWeight);
        var used = children.Count(c => GetWeight(c) > 0);
        var room = finalSize.Width - (Math.Max(0, used - 1) * Gap) - (used * Smallest);
        double x = 0;
        foreach (var child in children)
        {
            var width = GetWeight(child) > 0 && room > 0 ? Smallest + (room * GetWeight(child) / total) : 0;
            child.Arrange(new Rect(x, 0, width, width > 0 ? finalSize.Height : 0));
            x += width > 0 ? width + Gap : 0;
        }

        return finalSize;
    }
}

/// <summary>Converters, used as {x:Static ui:Convert.X} so no view needs its own resources.</summary>
public static class Convert
{
    public static IValueConverter Visible { get; } = new Function(v => IsSet(v) ? Visibility.Visible : Visibility.Collapsed);

    public static IValueConverter Hidden { get; } = new Function(v => IsSet(v) ? Visibility.Collapsed : Visibility.Visible);

    public static IValueConverter IsPresent { get; } = new Function(v => IsSet(v));

    public static IValueConverter Not { get; } = new Function(v => v is not true, v => v is not true);

    /// <summary>Checked when the value equals the parameter; selecting it writes the parameter back.</summary>
    public static IValueConverter Is { get; } = new Match();

    /// <summary>Visible when the value equals the parameter.</summary>
    public static IValueConverter VisibleWhen { get; } = new MatchVisible();

    public static IValueConverter Brush { get; } = new Function(v => v is string color ? new SolidColorBrush((Color)ColorConverter.ConvertFromString(color)) : Brushes.Transparent);

    private static bool IsSet(object? value) => value switch
    {
        null => false,
        bool b => b,
        int i => i != 0,
        string s => s.Length > 0,
        System.Collections.ICollection c => c.Count > 0,
        _ => true,
    };

    private sealed class Function(Func<object?, object?> convert, Func<object?, object?>? back = null) : IValueConverter
    {
        public object? Convert(object? value, Type targetType, object? parameter, CultureInfo culture) => convert(value);

        public object? ConvertBack(object? value, Type targetType, object? parameter, CultureInfo culture) =>
            back is null ? throw new NotSupportedException() : back(value);
    }

    private sealed class Match : IValueConverter
    {
        public object Convert(object? value, Type targetType, object? parameter, CultureInfo culture) => Same(value, parameter);

        public object? ConvertBack(object? value, Type targetType, object? parameter, CultureInfo culture) =>
            value is true ? System.Convert.ChangeType(parameter, Nullable.GetUnderlyingType(targetType) ?? (targetType.IsEnum ? parameter!.GetType() : targetType), CultureInfo.InvariantCulture) : Binding.DoNothing;
    }

    private sealed class MatchVisible : IValueConverter
    {
        public object Convert(object? value, Type targetType, object? parameter, CultureInfo culture) =>
            Same(value, parameter) ? Visibility.Visible : Visibility.Collapsed;

        public object ConvertBack(object? value, Type targetType, object? parameter, CultureInfo culture) => throw new NotSupportedException();
    }

    private static bool Same(object? value, object? parameter) =>
        Equals(value, parameter) || value is not null && parameter is string text && text.Split('|').Contains(value.ToString());
}
