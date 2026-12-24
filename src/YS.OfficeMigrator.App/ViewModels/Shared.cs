using System.Windows.Input;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.App.ViewModels;

/// <summary>A validation issue as the views show it.</summary>
public sealed class IssueItem(ValidationIssue issue, WizardStep current, bool showInline, Action<QuickFix> apply, Action<WizardStep> goTo)
{
    public string Code => issue.Code;
    public string Title => issue.Title;

    /// <summary>An invisible joiner keeps a network path such as \\server together at the end of a line.</summary>
    public string Detail => issue.Detail.Replace(@"\\", "\\\u2060\\", StringComparison.Ordinal);

    public WizardStep Step => issue.Step;
    public IssueSeverity Severity => issue.Severity;
    public bool IsError => issue.Severity == IssueSeverity.Error;

    /// <summary>A new profile should not greet the engineer with red text next to every empty box.</summary>
    public bool ShowInline => showInline;

    public bool HasFix => issue.Fix is not null;
    public string? FixLabel => issue.Fix?.Label;
    public ICommand ApplyFix { get; } = new RelayCommand(() => apply(issue.Fix!), () => issue.Fix is not null);
    public bool IsElsewhere => issue.Step != current;
    public string GoToText => $"Naar stap {(int)issue.Step}";
    public ICommand GoTo { get; } = new RelayCommand(() => goTo(issue.Step));
}

/// <summary>One checkbox that stands for a key in a set.</summary>
public sealed partial class SetItem : ObservableObject
{
    private readonly ObservableSet _set;
    private readonly bool _inverted;

    public SetItem(ObservableSet set, string key, string name, string? note = null, bool inverted = false)
    {
        (_set, Key, Name, Note, _inverted) = (set, key, name, note, inverted);
        set.CollectionChanged += (_, _) => OnPropertyChanged(nameof(IsSelected));
    }

    public string Key { get; }
    public string Name { get; }
    public string? Note { get; }

    public bool IsSelected { get => _set.Contains(Key) != _inverted; set => _set.Set(Key, value != _inverted); }
}

/// <summary>An option in a list, with the value that goes into the profile.</summary>
public sealed record Choice(object? Value, string Name, string? Note = null)
{
    public override string ToString() => Name;
}

public sealed record SummaryGroup(string Title, WizardStep Step, IReadOnlyList<Core.Generators.SummaryLine> Lines);
