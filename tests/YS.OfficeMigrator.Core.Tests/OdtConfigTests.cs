using System.Xml.Linq;
using YS.OfficeMigrator.Core.Generators;
using YS.OfficeMigrator.Core.Models;

namespace YS.OfficeMigrator.Core.Tests;

public class OdtConfigTests
{
    [Fact]
    public void Default_install_configuration() =>
        Sample.AssertGolden("odt-install-default.golden.xml", OdtConfigGenerator.ToText(OdtConfigGenerator.BuildInstall(Sample.Valid())));

    [Fact]
    public void Full_install_configuration() =>
        Sample.AssertGolden("odt-install-full.golden.xml", OdtConfigGenerator.ToText(OdtConfigGenerator.BuildInstall(Full())));

    [Fact]
    public void Download_configuration_has_concrete_languages() =>
        Sample.AssertGolden("odt-download.golden.xml",
            OdtConfigGenerator.ToText(OdtConfigGenerator.BuildDownload(Full(), @"D:\Uitvoer\Jansen & Zoön\1_Share\ODT")));

    private static MigrationProfile Full() => Sample.Valid(p =>
    {
        p.Install.ProductId = "O365BusinessRetail";
        p.Install.Architecture = 32;
        p.Install.Channel = "Current";
        p.Install.Version = "16.0.19426.20218";
        p.Install.LanguageMode = LanguageMode.MatchOs;
        p.Install.Languages.Set("en-gb", true);
        p.Install.SourceLanguages.Set("de-de", true);
        p.Install.Visio = OptionalProductMode.Always;
        p.Install.ProjectApp = OptionalProductMode.WhereInstalled;
        p.Install.SharedComputerLicensing = true;
        p.Install.TenantAssociationKey = "abc123==";
        p.Install.UpdatesEnabled = false;
        p.Install.Source = OfficeSource.Share;
        p.Install.PreservedXml = "<Preserved><Property Name=\"PinIconsToTaskbar\" Value=\"TRUE\" /><AppSettings><Setup Name=\"Company\" Value=\"Jansen &amp; Zoön\" /></AppSettings></Preserved>";
        p.Removal.Families.Set("accessdatabaseengine", true);
        p.Removal.Families.Set("infopath", false);
    });

    [Fact]
    public void Remove_msi_only_when_every_msi_version_is_selected()
    {
        var p = Sample.Valid();
        Assert.NotNull(OdtConfigGenerator.RemoveMsiElement(p.Removal));

        // Office 2010 has to stay, and RemoveMSI cannot make that exception.
        p.Removal.Releases.Set("msi-2010", false);
        Assert.Null(OdtConfigGenerator.RemoveMsiElement(p.Removal));
    }

    [Theory]
    [InlineData("suite")]
    [InlineData("lync")]
    [InlineData("languagepack")]
    public void Remove_msi_is_dropped_when_a_kept_product_has_no_ignore_id(string family)
    {
        var p = Sample.Valid(x => x.Removal.Families.Set(family, false));
        Assert.Null(OdtConfigGenerator.RemoveMsiElement(p.Removal));
    }

    [Fact]
    public void Remove_msi_ignores_kept_products()
    {
        var ids = OdtConfigGenerator.RemoveMsiElement(Sample.Valid().Removal)!.Elements().Select(e => e.Attribute("ID")!.Value);
        Assert.Equal(["AccessRT", "AceRedist"], ids);
    }

    [Fact]
    public void Import_from_config_office_com()
    {
        const string xml = """
            <Configuration ID="5cf809c5-8f36-4fea-a837-69c7185cca8a">
              <Info Description="Klant" />
              <Add OfficeClientEdition="64" Channel="SemiAnnual" SourcePath="\\oud\pad" MigrateArch="TRUE">
                <Product ID="O365BusinessRetail">
                  <Language ID="MatchOS" Fallback="nl-nl" />
                  <Language ID="en-us" />
                  <ExcludeApp ID="Groove" />
                  <ExcludeApp ID="OutlookForWindows" />
                </Product>
                <Product ID="VisioPro2024Volume" PIDKEY="AAAAA-BBBBB-CCCCC-DDDDD-EEEEE"><Language ID="nl-nl" /></Product>
                <Product ID="AccessRuntimeRetail"><Language ID="nl-nl" /></Product>
              </Add>
              <Property Name="SharedComputerLicensing" Value="1" />
              <Property Name="FORCEAPPSHUTDOWN" Value="FALSE" />
              <Property Name="DeviceBasedLicensing" Value="0" />
              <Property Name="PinIconsToTaskbar" Value="TRUE" />
              <Updates Enabled="FALSE" />
              <RemoveMSI />
              <AppSettings><User Key="software\microsoft\office\16.0\excel\options" Name="defaultformat" Value="51" Type="REG_DWORD" App="excel16" Id="L_SaveExcelfilesas" /></AppSettings>
              <Display Level="Full" AcceptEULA="TRUE" />
              <NieuwOnderdeel Waarde="1" />
            </Configuration>
            """;
        var p = Sample.Valid();
        var result = OdtConfigImporter.Import(xml, p.Install, p.Removal);

        Assert.Equal("O365BusinessRetail", p.Install.ProductId);
        Assert.Equal("MonthlyEnterprise", p.Install.Channel);
        Assert.Equal(LanguageMode.MatchOs, p.Install.LanguageMode);
        Assert.Equal(["nl-nl", "en-us"], p.Install.Languages);
        Assert.Equal(["Groove", "OutlookForWindows"], p.Install.ExcludedApps);
        Assert.Equal(OptionalProductMode.Always, p.Install.Visio);
        Assert.Equal("VisioPro2024Volume", p.Install.VisioProductId);
        Assert.True(p.Install.SharedComputerLicensing);
        Assert.False(p.Install.UpdatesEnabled);
        Assert.Contains(result.Attention, a => a.Contains("Semi-Annual"));
        Assert.Contains(result.Attention, a => a.Contains("productsleutel"));

        var output = OdtConfigGenerator.ToText(OdtConfigGenerator.BuildInstall(p));
        Assert.Contains("NieuwOnderdeel", output);
        Assert.Contains("L_SaveExcelfilesas", output);
        Assert.Contains("PinIconsToTaskbar", output);
        Assert.Contains("AccessRuntimeRetail", output);
        Assert.DoesNotContain("AAAAA-BBBBB", output);
        Assert.DoesNotContain("AAAAA-BBBBB", ProfileStore.Serialize(p));
        Assert.DoesNotContain("oud", output);
        Assert.Single(XDocument.Parse(output).Descendants("Display"));
        Assert.Equal("None", XDocument.Parse(output).Descendants("Display").Single().Attribute("Level")!.Value);
    }

    [Theory]
    [InlineData("geen xml")]
    [InlineData("<Iets />")]
    [InlineData("<Configuration><Add /></Configuration>")]
    [InlineData("<Configuration><Add><Product ID=\"ProPlus2024Volume\" /></Add></Configuration>")]
    [InlineData("<!DOCTYPE a [<!ENTITY x SYSTEM \"file:///c:/windows/win.ini\">]><Configuration>&x;</Configuration>")]
    public void Unusable_file_is_refused_with_a_readable_message(string xml)
    {
        var p = Sample.Valid();
        Assert.Throws<OdtImportException>(() => OdtConfigImporter.Import(xml, p.Install, p.Removal));
    }

    [Fact]
    public void Generated_configuration_survives_an_import()
    {
        var p = Full();
        var text = OdtConfigGenerator.ToText(OdtConfigGenerator.BuildInstall(p));
        var copy = Sample.Valid(x => x.Install.Source = OfficeSource.Share);
        copy.Removal.Families.Set("accessdatabaseengine", true);
        copy.Removal.Families.Set("infopath", false);
        OdtConfigImporter.Import(text, copy.Install, copy.Removal);
        Assert.Equal(text, OdtConfigGenerator.ToText(OdtConfigGenerator.BuildInstall(copy)));
    }
}
