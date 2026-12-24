using YS.OfficeMigrator.Core.Catalog;
using YS.OfficeMigrator.Core.Models;
using YS.OfficeMigrator.Core.Validation;

namespace YS.OfficeMigrator.Core.Tests;

public class ValidationTests
{
    [Fact]
    public void Sample_profile_has_no_errors() => Assert.Empty(Sample.Codes(Sample.Valid(), IssueSeverity.Error));

    [Fact]
    public void New_profile_is_inventory_only_and_does_not_validate_yet()
    {
        var p = new MigrationProfile();
        Assert.Equal(MigrationMode.Inventory, p.Project.Mode);
        Assert.Contains("project.customer", Sample.Codes(p, IssueSeverity.Error));
    }

    public static TheoryData<string, Action<MigrationProfile>> Errors => new()
    {
        { "project.customer", p => p.Project.CustomerName = " " },
        { "project.customer.invalid", p => p.Project.CustomerName = "A\nB" },
        { "project.domain", p => p.Project.DomainFqdn = "KLANT" },
        { "project.share", p => p.Project.SharePath = @"D:\Share" },
        { "project.share", p => p.Project.SharePath = @"\\server\%username%" },
        { "project.share", p => p.Project.SharePath = "\\\\server\\a\"b" },
        { "project.share", p => p.Project.SharePath = @"\\server\deel\..\ander" },
        { "project.share.localhost", p => p.Project.SharePath = @"\\localhost\office$" },
        { "project.share.sysvol", p => p.Project.SharePath = @"\\ad.klant.nl\SYSVOL\office" },
        { "project.log", p => p.Project.LogPath = "" },
        { "project.log.overlap", p => p.Project.LogPath = p.Project.SharePath + @"\Log" },
        { "project.log.overlap", p => p.Project.LogPath = p.Project.SharePath.ToUpperInvariant() },
        { "removal.nothing", p => { p.Removal.Enabled = false; p.Install.Enabled = false; } },
        { "removal.empty", p => p.Removal.Releases.Clear() },
        { "removal.empty", p => p.Removal.Families.Clear() },
        { "removal.gethelp.2003", p => p.Removal.Engine = RemovalEngine.GetHelp },
        { "combo.msi2016", p => p.Removal.Releases.Set(ReleaseKeys.Msi2016, false) },
        { "combo.msi2016.visio", p => p.Removal.Families.Set(FamilyKeys.Visio, false) },
        { "combo.msi2016.project", p => p.Removal.Families.Set(FamilyKeys.Project, false) },
        { "combo.msi2016.languagepack", p => p.Removal.Families.Set(FamilyKeys.LanguagePack, false) },
        { "combo.msi2016.lync", p => p.Removal.Families.Set(FamilyKeys.Lync, false) },
        { "combo.c2r", p => p.Removal.Releases.Set("c2r-2019", false) },
        { "combo.c2r", p => p.Removal.Releases.Set("c2r-2013", false) },
        { "combo.suite", p => p.Removal.Families.Set(FamilyKeys.Suite, false) },
        { "install.product", p => p.Install.ProductId = "ProPlus2024Volume" },
        { "install.architecture", p => p.Install.Architecture = 16 },
        { "install.channel", p => p.Install.Channel = "SemiAnnual" },
        { "install.channel", p => p.Install.Channel = "BetaChannel" },
        { "install.version", p => p.Install.Version = "2608" },
        { "install.language", p => p.Install.Languages.Clear() },
        { "install.language.unknown", p => p.Install.Languages.Set("xx-yy", true) },
        { "install.apps", p => { foreach (var a in new[] { "Word", "Excel", "PowerPoint", "Outlook" }) { p.Install.ExcludedApps.Set(a, true); } } },
        { "install.tak", p => p.Install.TenantAssociationKey = "abc def" },
        { "user.message", p => p.User.MessageText = "" },
        { "user.message.length", p => p.User.MessageText = new string('x', 801) },
        { "user.deferrals", p => p.User.MaxDeferrals = -1 },
        { "user.deferralhours", p => p.User.DeferralHours = 0 },
        { "user.deadline.past", p => p.User.Deadline = Sample.Now.AddMinutes(-1) },
        { "user.deadline.missing", p => p.User.Deadline = null },
        { "user.window", p => { p.User.Behaviour = UserBehaviour.TimeWindow; p.User.WindowEnd = p.User.WindowStart; } },
        { "user.window", p => { p.User.Behaviour = UserBehaviour.TimeWindow; p.User.WindowDays = WeekDays.None; } },
        { "user.close", p => p.User.CloseAppsCountdownMinutes = 0 },
        { "user.restart.countdown", p => p.User.RestartCountdownMinutes = 0 },
        { "user.restart.gethelp", p => { p.User.Restart = RestartMode.Never; p.Removal.Engine = RemovalEngine.GetHelp; } },
        { "user.delay", p => p.User.RandomDelayMinutes = 1000 },
        { "gpo.name", p => p.Deployment.GpoName = "" },
        { "gpo.name.default", p => p.Deployment.GpoName = "Default Domain Policy" },
        { "gpo.pilot", p => p.Project.Mode = MigrationMode.Pilot },
        { "gpo.pilot.invalid", p => p.Deployment.PilotGroup = "CN=Pilot,DC=x" },
        { "gpo.admin", p => p.Deployment.AdminGroup = "" },
        { "gpo.ou.invalid", p => p.Deployment.TargetOu = "Werkplekken" },
        { "gpo.ou.root", p => p.Deployment.TargetOu = "DC=ad,DC=jansen-zoon,DC=nl" },
        { "gpo.ou.container", p => p.Deployment.TargetOu = "CN=Computers,DC=ad,DC=jansen-zoon,DC=nl" },
        { "gpo.ou.domain", p => p.Deployment.TargetOu = "OU=Werkplekken,DC=ander,DC=nl" },
        { "gpo.ou.dc", p => p.Deployment.TargetOu = "OU=Domain Controllers,DC=ad,DC=jansen-zoon,DC=nl" },
        { "gpo.multisession.sca", p => p.Deployment.AllowMultiSessionHosts = true },
        { "gpo.attempts", p => p.Deployment.MaxAttempts = 0 },
    };

    [Theory]
    [MemberData(nameof(Errors))]
    public void Invalid_choice_blocks_generating(string code, Action<MigrationProfile> change) =>
        Assert.Contains(code, Sample.Codes(Sample.Valid(change), IssueSeverity.Error));

    public static TheoryData<string, Action<MigrationProfile>> Warnings => new()
    {
        { "project.share.ip", p => p.Project.SharePath = @"\\10.0.0.5\office$" },
        { "removal.disabled", p => p.Removal.Enabled = false },
        { "removal.only", p => p.Install.Enabled = false },
        { "removal.offscrub.vbscript", p => p.Removal.Engine = RemovalEngine.OffScrub },
        { "removal.offscrub.c2r2010", p => p.Removal.Engine = RemovalEngine.OffScrub },
        { "removal.gethelp.partial", p => p.Removal.Engine = RemovalEngine.GetHelp },
        { "removal.cleanreinstall", p => p.Removal.CleanReinstall = true },
        { "removal.access", p => p.Removal.Families.Set(FamilyKeys.AccessDatabaseEngine, true) },
        { "combo.appx", p => p.Removal.Releases.Set(ReleaseKeys.Appx, false) },
        { "combo.oldmsi", p => p.Removal.Releases.Set("msi-2010", false) },
        { "combo.bitness", _ => { } },
        { "install.channel.preview", p => p.Install.Channel = "CurrentPreview" },
        { "install.sca.business", p => { p.Install.ProductId = "O365BusinessRetail"; p.Install.SharedComputerLicensing = true; } },
        { "install.updates", p => p.Install.UpdatesEnabled = false },
        { "install.os", _ => { } },
        { "install.publisher", _ => { } },
        { "install.language.source", p => { p.Install.LanguageMode = LanguageMode.MatchPrevious; p.Install.Source = OfficeSource.Share; } },
        { "user.deadline.none", p => { p.User.Behaviour = UserBehaviour.NoUser; p.User.Deadline = null; } },
        { "user.window.short", p => { p.User.Behaviour = UserBehaviour.TimeWindow; p.User.WindowEnd = p.User.WindowStart.AddHours(1); } },
        { "user.close.short", p => p.User.CloseAppsCountdownMinutes = 2 },
        { "user.restart.never", p => p.User.Restart = RestartMode.Never },
        { "user.delay.short", p => p.User.RandomDelayMinutes = 0 },
        { "gpo.dc", p => p.Deployment.AllowDomainControllers = true },
        { "gpo.servers", p => p.Deployment.AllowServers = true },
        { "gpo.multisession", p => p.Deployment.AllowMultiSessionHosts = true },
    };

    [Theory]
    [MemberData(nameof(Warnings))]
    public void Risky_choice_must_be_confirmed(string code, Action<MigrationProfile> change) =>
        Assert.Contains(code, Sample.Codes(Sample.Valid(change), IssueSeverity.Warning));

    [Fact]
    public void Every_quick_fix_removes_its_own_issue()
    {
        var changes = Errors.Concat(Warnings).Select(row => (Action<MigrationProfile>)row[1]);
        foreach (var change in changes)
        {
            foreach (var issue in ProfileValidator.Validate(Sample.Valid(change), Sample.Now).Where(i => i.Fix is not null))
            {
                var p = Sample.Valid(change);
                issue.Fix!.Apply(p);
                Assert.DoesNotContain(issue.Code, Sample.Codes(p));
            }
        }
    }

    [Fact]
    public void Issue_codes_are_unique_within_one_result()
    {
        foreach (var change in Errors.Concat(Warnings).Select(row => (Action<MigrationProfile>)row[1]))
        {
            var codes = Sample.Codes(Sample.Valid(change));
            Assert.Equal(codes.Distinct(), codes);
        }
    }

    [Fact]
    public void Inventory_mode_ignores_removal_and_install_choices()
    {
        var p = Sample.Valid(x =>
        {
            x.Project.Mode = MigrationMode.Inventory;
            x.Removal.Releases.Clear();
            x.Install.Channel = "SemiAnnual";
            x.User.Deadline = null;
        });
        Assert.Empty(Sample.Codes(p, IssueSeverity.Error));
    }

    [Fact]
    public void Keeping_the_target_product_is_not_a_conflict() =>
        Assert.DoesNotContain("combo.c2r", Sample.Codes(Sample.Valid(p => p.Removal.Releases.Set(ReleaseKeys.M365Enterprise, false))));

    [Theory]
    [InlineData(@"\\server\share", true)]
    [InlineData(@"\\server.ad.klant.nl\Office Migratie & Zoön$\sub map", true)]
    [InlineData(@"\\server\share\", true)]
    [InlineData(@"\\server\O'Brien", true)]
    [InlineData(@"\\server", false)]
    [InlineData(@"\\ser ver\share", false)]
    [InlineData(@"\\server\sha:re", false)]
    [InlineData(@"\\?\C:\x", false)]
    [InlineData("//server/share", false)]
    [InlineData("", false)]
    public void Unc_paths(string path, bool valid) => Assert.Equal(valid, PathRules.IsUnc(path));

    [Fact]
    public void Distinguished_name_with_escaped_comma()
    {
        var dn = DistinguishedName.TryParse(@"OU=Werk\, plekken,OU=NL,DC=ad,DC=klant,DC=nl");
        Assert.NotNull(dn);
        Assert.Equal(5, dn.Parts.Count);
        Assert.Equal("ad.klant.nl", dn.DomainFqdn);
        Assert.Null(DistinguishedName.TryParse("DC=nl,OU=x"));
        Assert.Null(DistinguishedName.TryParse("OU=x"));
    }

    [Fact]
    public void Suggested_deadline_is_a_working_day_after_ten_days()
    {
        for (var i = 0; i < 7; i++)
        {
            var deadline = ProfileValidator.SuggestDeadline(Sample.Now.AddDays(i));
            Assert.InRange(deadline.DayOfWeek, DayOfWeek.Monday, DayOfWeek.Thursday);
            Assert.True(deadline > Sample.Now.AddDays(i + 10));
        }
    }

    [Fact]
    public void Window_over_midnight()
    {
        var o = new UserOptions { WindowStart = new(22, 0), WindowEnd = new(5, 0) };
        Assert.Equal(TimeSpan.FromHours(7), ProfileValidator.WindowLength(o));
    }

    [Theory]
    [InlineData(RemovalEngine.Auto)]
    [InlineData(RemovalEngine.OffScrub)]
    [InlineData(RemovalEngine.GetHelp)]
    public void Every_engine_can_lead_to_a_package(RemovalEngine engine)
    {
        var profile = Sample.Valid(p => { p.Removal.Engine = engine; p.Removal.Releases.Set("msi-2003", engine != RemovalEngine.GetHelp); });
        Assert.DoesNotContain(ProfileValidator.Validate(profile, Sample.Now), i => i.Severity == IssueSeverity.Error);
    }

    [Fact]
    public void Missing_offscrub_scripts_block_only_the_engine_that_needs_them()
    {
        var profile = Sample.Valid(p => p.Removal.Engine = RemovalEngine.OffScrub);
        var issue = ProfileValidator.Validate(profile, Sample.Now, offScrubAvailable: false).Single(i => i.Code == "removal.offscrub.missing");
        Assert.Equal(IssueSeverity.Error, issue.Severity);

        issue.Fix!.Apply(profile);
        var after = ProfileValidator.Validate(profile, Sample.Now, offScrubAvailable: false);
        Assert.DoesNotContain(after, i => i.Severity == IssueSeverity.Error);
        // The engineer should know that OffScrub is missing, because it was the first choice.
        Assert.Equal(IssueSeverity.Warning, after.Single(i => i.Code == "removal.offscrub.absent").Severity);
        Assert.DoesNotContain(ProfileValidator.Validate(profile, Sample.Now), i => i.Code == "removal.offscrub.absent");
    }
}
