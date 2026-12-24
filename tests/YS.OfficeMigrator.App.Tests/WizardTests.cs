using YS.OfficeMigrator.App.ViewModels;
using YS.OfficeMigrator.Core.Catalog;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Packaging;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.App.Tests;

public sealed class WizardTests : IDisposable
{
    private readonly TestApp _app = new();

    private MainViewModel Main => _app.Main;

    public void Dispose() => _app.Dispose();

    [Fact]
    public void New_profile_has_work_to_do_but_shows_no_red_text_yet()
    {
        Assert.False(Main.IsDirty);
        Assert.True(Main.ErrorCount > 0);
        Assert.DoesNotContain(Main.Issues, i => i.ShowInline);

        Main.GoTo(WizardStep.Removal);
        Assert.Contains(Main.Issues, i => i is { ShowInline: true, Step: WizardStep.Project });
        Assert.Equal("error", Main.Steps[0].Look);
    }

    [Fact]
    public void Typing_updates_errors_summary_xml_and_title()
    {
        _app.FillIn();
        Assert.Equal(0, Main.ErrorCount);
        Assert.True(Main.IsDirty);
        Assert.StartsWith("● ", Main.WindowTitle);
        Assert.Contains(Main.Summary.SelectMany(g => g.Lines), l => l.Value.Contains("Jansen & Zoön"));

        Main.Profile.Install.Channel = "Current";
        Assert.Contains("Channel=\"Current\"", Main.Xml);
    }

    [Fact]
    public void Save_open_and_copy_a_profile()
    {
        _app.FillIn();
        _app.Desktop.File = Path.Combine(_app.Root, "Jansen");
        Main.SaveCommand.Execute(null);
        var saved = _app.Desktop.File + ProfileStore.Extension;
        Assert.True(File.Exists(saved));
        Assert.False(Main.IsDirty);
        Assert.Equal("Jansen", Main.ProfileName);

        Main.DuplicateCommand.Execute(null);
        Assert.Equal("", Main.Profile.Project.CustomerName);
        Assert.Equal(MigrationMode.Inventory, Main.Profile.Project.Mode);
        Assert.Null(Main.ProfilePath);
        Assert.True(Main.OffersRecent);

        Main.OpenCommand.Execute(saved);
        Assert.Equal("Jansen & Zoön B.V.", Main.Profile.Project.CustomerName);
        Assert.False(Main.IsDirty);
    }

    [Theory]
    [InlineData(-1, true)]
    [InlineData(1, false)]
    [InlineData(2, true)]
    public void Unsaved_changes_are_never_lost_silently(int answer, bool kept)
    {
        _app.FillIn();
        _app.Desktop.Answer = answer;
        Main.NewCommand.Execute(null);
        Assert.Single(_app.Desktop.Questions);
        Assert.Equal(kept, Main.Profile.Project.CustomerName.Length > 0);
    }

    [Fact]
    public void Damaged_profile_gives_a_message_and_keeps_the_open_one()
    {
        var path = Path.Combine(_app.Root, "kapot" + ProfileStore.Extension);
        File.WriteAllText(path, "{ kapot");
        var before = Main.Profile;
        Main.OpenCommand.Execute(path);
        Assert.Single(_app.Desktop.Questions);
        Assert.Same(before, Main.Profile);
    }

    [Fact]
    public void Old_profile_no_longer_drives_the_screen_after_opening_another()
    {
        _app.FillIn();
        var old = Main.Profile;
        _app.Desktop.Answer = 1;
        Main.NewCommand.Execute(null);
        old.Project.CustomerName = "";
        Assert.False(Main.IsDirty);
    }

    [Fact]
    public void Matrix_selects_per_column_and_filter()
    {
        Main.GoTo(WizardStep.Removal);
        var step = (RemovalStep)Main.Page;
        Assert.True(step.AllMsi);
        step.AllMsi = false;
        Assert.DoesNotContain(Main.Profile.Removal.Releases, r => r.StartsWith("msi", StringComparison.OrdinalIgnoreCase));
        Assert.True(step.AllClickToRun);

        step.Rows.First(r => r.Msi is not null).Msi!.IsSelected = true;
        Assert.Null(step.AllMsi);

        step.Filter = "MSI";
        Assert.All(step.Rows, r => Assert.NotNull(r.Msi));
        step.SelectNoneCommand.Execute(null);
        Assert.False(step.AllMsi);
        Assert.True(step.AllClickToRun);
    }

    [Fact]
    public void Every_quick_fix_removes_the_issue_it_belongs_to()
    {
        _app.FillIn();
        var p = Main.Profile;
        p.Removal.Releases.Set(ReleaseKeys.Msi2016, false);
        p.Removal.Families.Set(FamilyKeys.Visio, false);
        p.Removal.CleanReinstall = true;
        for (var round = 0; round < 20 && Main.Issues.FirstOrDefault(i => i.HasFix) is { } issue; round++)
        {
            issue.ApplyFix.Execute(null);
            Assert.DoesNotContain(Main.Issues, i => i.Code == issue.Code && i.Title == issue.Title);
        }

        Assert.DoesNotContain(Main.Issues, i => i.HasFix);
    }

    [Fact]
    public void Importing_a_configuration_shows_what_was_taken_over()
    {
        _app.FillIn();
        Main.GoTo(WizardStep.Install);
        var step = (InstallStep)Main.Page;
        _app.Desktop.File = Path.Combine(_app.Root, "config.xml");
        File.WriteAllText(_app.Desktop.File, """<Configuration><Add OfficeClientEdition="32" Channel="Current"><Product ID="O365BusinessRetail"><Language ID="de-de"/></Product></Add></Configuration>""");
        step.ImportXmlCommand.Execute(null);
        Assert.Null(step.ImportError);
        Assert.NotEmpty(step.ImportResult!.Applied);
        Assert.Equal("O365BusinessRetail", Main.Profile.Install.ProductId);
        Assert.Equal("de-de", step.Languages.Items.Single().Id);

        File.WriteAllText(_app.Desktop.File, "geen xml");
        step.ImportXmlCommand.Execute(null);
        Assert.NotNull(step.ImportError);
        Assert.Equal("O365BusinessRetail", Main.Profile.Install.ProductId);
    }

    [Fact]
    public void Languages_can_be_added_reordered_and_removed()
    {
        Main.GoTo(WizardStep.Install);
        var list = ((InstallStep)Main.Page).Languages;
        list.Added = list.Available.Single(l => (string)l.Value! == "de-de");
        Assert.Equal(["nl-nl", "de-de"], list.Items.Select(i => i.Id));
        list.MakeFirstCommand.Execute("de-de");
        Assert.Equal(["de-de", "nl-nl"], Main.Profile.Install.Languages);
        Assert.NotNull(list.Items[0].Badge);
        list.RemoveCommand.Execute("nl-nl");
        Assert.Contains(list.Available, l => (string)l.Value! == "nl-nl");
    }

    [Fact]
    public void Errors_block_and_warnings_need_a_confirmation_that_lapses()
    {
        var generate = _app.Generate;
        Assert.False(generate.GenerateCommand.CanExecute(null));

        _app.FillIn();
        Assert.Empty(generate.Errors);
        Assert.NotEmpty(generate.Warnings);
        Assert.False(generate.GenerateCommand.CanExecute(null));
        Assert.NotNull(generate.BlockedText);

        generate.WarningsConfirmed = true;
        Assert.True(generate.GenerateCommand.CanExecute(null));
        Assert.Null(generate.BlockedText);

        Main.Profile.Removal.CleanReinstall = true;
        Assert.False(generate.WarningsConfirmed);
    }

    [Fact]
    public async Task Inventory_package_is_generated_and_remembered()
    {
        _app.FillIn(MigrationMode.Inventory);
        var generate = _app.Generate;
        Assert.True(generate.GenerateCommand.CanExecute(null));
        await generate.GenerateCommand.ExecuteAsync(null);
        Assert.True(generate.Work.Error is null, $"{generate.Work.Error}");
        Assert.True(PackageLayout.IsPackage(generate.Result!.Folder));

        var item = Assert.Single(Main.Packages.Items);
        Assert.Equal("Jansen & Zoön B.V.", item.Customer);
        Assert.Equal("good", item.ExpiryState);

        generate.OpenReadmeCommand.Execute(null);
        Assert.EndsWith("LEESMIJ.html", Assert.Single(_app.Desktop.Opened));

        _app.Desktop.Answer = 1;
        Main.Packages.EditProfileCommand.Execute(item);
        Assert.Null(Main.ProfilePath);
        Assert.NotNull(Main.Notice);
    }

    [Fact]
    public async Task Failed_download_shows_the_reason_and_the_solution()
    {
        _app.FillIn();
        var generate = _app.Generate;
        generate.WarningsConfirmed = true;
        await generate.GenerateCommand.ExecuteAsync(null);
        Assert.Null(generate.Result);
        // Get Help fails as well, but only the Office Deployment Tool is indispensable.
        Assert.Equal("De Office Deployment Tool kan niet worden opgehaald.", generate.Work.Error);
        Assert.NotNull(generate.Work.Solution);
        Assert.False(generate.Work.IsRunning);
    }

    [Fact]
    public void Deadline_that_passes_while_the_wizard_is_open_blocks_generating()
    {
        _app.FillIn();
        Main.Profile.User.Deadline = TestApp.Now.AddHours(-1);
        Assert.Contains(Main.Issues, i => i is { IsError: true, Step: WizardStep.User });
    }

    [Theory]
    [InlineData(80, "good")]
    [InlineData(21, "soon")]
    [InlineData(0, "soon")]
    [InlineData(-1, "expired")]
    public void Expiry_of_get_help_is_announced_in_time(int days, string state) =>
        Assert.Equal(state, new PackageItem("", "", "", "", TestApp.Now, TestApp.Now.AddDays(days), TestApp.Now).ExpiryState);

    [Theory]
    [InlineData(true, "geen vervaldatum")]
    [InlineData(false, "Zonder Get Help")]
    public void Package_without_an_end_date_says_so(bool hasGetHelp, string text)
    {
        var item = new PackageItem("", "", "", "", TestApp.Now, null, TestApp.Now, hasGetHelp);
        Assert.Equal("good", item.ExpiryState);
        Assert.Contains(text, item.ExpiryText);
    }
}
