using YS.OfficeMigrator.Core.Models;

namespace YS.OfficeMigrator.Core.Tests;

public class ProfileStoreTests
{
    [Fact]
    public void Round_trip_keeps_every_choice()
    {
        var p = Sample.Valid(x =>
        {
            x.Removal.Families.Set("visio", false);
            x.Install.Languages.Set("de-de", true);
            x.User.Deadline = new DateTime(2027, 1, 14, 17, 0, 0);
            x.User.WindowDays = WeekDays.Saturday | WeekDays.Sunday;
        });
        var json = ProfileStore.Serialize(p);
        var copy = ProfileStore.Deserialize(json);
        Assert.Equal(json, ProfileStore.Serialize(copy));
        Assert.Contains("Jansen & Zoön B.V.", json);
        Assert.Equal(["nl-nl", "de-de"], copy.Install.Languages);
        Assert.DoesNotContain("visio", copy.Removal.Families);
    }

    [Fact]
    public void Clone_is_independent()
    {
        var p = Sample.Valid();
        var copy = ProfileStore.Clone(p);
        copy.Removal.Releases.Clear();
        Assert.NotEmpty(p.Removal.Releases);
    }

    [Theory]
    [InlineData("")]
    [InlineData("null")]
    [InlineData("[]")]
    [InlineData("{\"schemaVersion\":0}")]
    [InlineData("{\"schemaVersion\":99}")]
    [InlineData("{\"schemaVersion\":1,\"project\":null}")]
    [InlineData("{\"schemaVersion\":1,\"removal\":{\"releases\":null}}")]
    [InlineData("{\"project\":{\"mode\":\"vernietigen\"}}")]
    public void Broken_files_give_a_readable_error(string json) =>
        Assert.Throws<ProfileFormatException>(() => ProfileStore.Deserialize(json));

    [Fact]
    public void Save_replaces_atomically_and_loads_again()
    {
        var path = Path.Combine(Path.GetTempPath(), Guid.NewGuid() + ProfileStore.Extension);
        try
        {
            ProfileStore.Save(new MigrationProfile(), path);
            ProfileStore.Save(Sample.Valid(), path);
            Assert.Equal("Jansen & Zoön B.V.", ProfileStore.Load(path).Project.CustomerName);
            Assert.False(File.Exists(path + ".tmp"));
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public void Profile_has_no_place_for_a_password()
    {
        var json = ProfileStore.Serialize(Sample.Valid());
        Assert.DoesNotContain("password", json, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("wachtwoord", json, StringComparison.OrdinalIgnoreCase);
    }
}
