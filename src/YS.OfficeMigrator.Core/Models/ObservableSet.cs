using System.Collections.ObjectModel;

namespace YS.OfficeMigrator.Core.Models;

/// <summary>Ordered collection of unique keys that raises change events, for checkbox matrices.</summary>
public sealed class ObservableSet : ObservableCollection<string>
{
    public ObservableSet()
    {
    }

    public ObservableSet(IEnumerable<string> items)
    {
        foreach (var item in items)
        {
            Set(item, true);
        }
    }

    public bool Set(string key, bool selected)
    {
        var index = IndexOf(key);
        if (selected == index >= 0)
        {
            return false;
        }

        if (selected)
        {
            Add(key);
        }
        else
        {
            RemoveAt(index);
        }

        return true;
    }

    public void ReplaceWith(IEnumerable<string> items)
    {
        var target = items.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        if (this.SequenceEqual(target))
        {
            return;
        }

        Clear();
        foreach (var item in target)
        {
            Add(item);
        }
    }

    protected override void InsertItem(int index, string item)
    {
        // A hand-edited profile may contain duplicates; ignore them instead of failing to load.
        if (!Contains(item))
        {
            base.InsertItem(index, item);
        }
    }
}
