using System.Diagnostics;
using System.IO;
using System.Net.NetworkInformation;
using System.Text.Json;
using System.Windows;
using Microsoft.Win32;
using YS.OfficeMigrator.App.Views;
using YS.OfficeMigrator.Core;
using YS.OfficeMigrator.Core.Models;

namespace YS.OfficeMigrator.App.Services;

/// <summary>Everything a view model asks of the desktop, so the view models can be tested without windows.</summary>
public interface IDesktop
{
    string? OpenFile(string title, string filter, string? folder = null);

    string? SaveFile(string title, string filter, string name, string? folder = null);

    string? PickFolder(string title, string? folder = null);

    /// <summary>Returns the index of the chosen button, or -1 when the question was dismissed.</summary>
    int Ask(string title, string text, params string[] buttons);

    void Open(string path);

    void Copy(string text);

    string? DomainName { get; }
}

public sealed class Desktop : IDesktop
{
    public string? DomainName => IPGlobalProperties.GetIPGlobalProperties().DomainName is { Length: > 0 } name ? name : null;

    public string? OpenFile(string title, string filter, string? folder = null)
    {
        var dialog = new OpenFileDialog { Title = title, Filter = filter, InitialDirectory = Existing(folder) };
        return dialog.ShowDialog(Application.Current.MainWindow) == true ? dialog.FileName : null;
    }

    public string? SaveFile(string title, string filter, string name, string? folder = null)
    {
        var dialog = new SaveFileDialog { Title = title, Filter = filter, FileName = name, InitialDirectory = Existing(folder), AddExtension = false };
        return dialog.ShowDialog(Application.Current.MainWindow) == true ? dialog.FileName : null;
    }

    public string? PickFolder(string title, string? folder = null)
    {
        var dialog = new OpenFolderDialog { Title = title, InitialDirectory = Existing(folder) };
        return dialog.ShowDialog(Application.Current.MainWindow) == true ? dialog.FolderName : null;
    }

    public int Ask(string title, string text, params string[] buttons) => QuestionWindow.Show(title, text, buttons);

    public void Open(string path)
    {
        try
        {
            using var _ = Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or FileNotFoundException)
        {
            Ask("Openen lukt niet", $"{path}\n\n{ex.Message}", "Sluiten");
        }
    }

    public void Copy(string text) => Clipboard.SetDataObject(text, copy: true);

    private static string Existing(string? folder) => Directory.Exists(folder) ? folder : "";
}

/// <summary>What the app remembers between two starts. No customer data except paths of profiles and packages.</summary>
public sealed class AppMemory
{
    private const int MaxItems = 8;

    public List<string> Profiles { get; init; } = [];

    public List<string> Packages { get; init; } = [];

    public string? OutputFolder { get; set; }

    public string? LogFolder { get; set; }

    public static string Folder { get; } = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "YellowSpring", "OfficeMigrator");

    [System.Text.Json.Serialization.JsonIgnore]
    public string? FilePath { get; init; }

    public static AppMemory Load(string path)
    {
        try
        {
            var saved = JsonSerializer.Deserialize<AppMemory>(File.ReadAllText(path), ProfileStore.JsonOptions) ?? new AppMemory();
            return new AppMemory { FilePath = path, Profiles = saved.Profiles ?? [], Packages = saved.Packages ?? [], OutputFolder = saved.OutputFolder, LogFolder = saved.LogFolder };
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
        {
            // Convenience only; a missing or damaged file must never stop the app.
            return new AppMemory { FilePath = path };
        }
    }

    public void Remember(List<string> list, string path)
    {
        list.RemoveAll(p => p.Equals(path, StringComparison.OrdinalIgnoreCase));
        list.Insert(0, path);
        if (list.Count > MaxItems)
        {
            list.RemoveRange(MaxItems, list.Count - MaxItems);
        }

        Save();
    }

    public void Save()
    {
        if (FilePath is null)
        {
            return;
        }

        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            File.WriteAllText(FilePath, JsonSerializer.Serialize(this, ProfileStore.JsonOptions));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Debug.WriteLine(ex);
        }
    }
}
