using YS.OfficeMigrator.Core;

namespace YS.OfficeMigrator.Core.Tests;

public class BrandingTests
{
    [Fact]
    public void Branding_comes_from_the_build_properties()
    {
        Assert.False(string.IsNullOrWhiteSpace(Branding.ProductName));
        Assert.Equal("Yellow Spring", Branding.Company);
        Assert.Matches(@"^\d+\.\d+\.\d+", Branding.Version);
    }
}
