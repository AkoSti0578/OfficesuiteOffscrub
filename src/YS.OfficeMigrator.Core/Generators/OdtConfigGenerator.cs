using System.Globalization;
using System.Text;
using System.Xml;
using System.Xml.Linq;
using YS.OfficeMigrator.Core.Catalog;
using YS.OfficeMigrator.Core.Models;

namespace YS.OfficeMigrator.Core.Generators;

/// <summary>
/// Builds the Office Deployment Tool configurations. install.xml is a template: the client replaces languages,
/// adds Visio and Project where they were installed, and points SourcePath to its own verified copy.
/// </summary>
public static class OdtConfigGenerator
{
    private static readonly ProductCatalog Catalog = ProductCatalog.Default;

    private static readonly string[] MsiReleasesCoveredByRemoveMsi = ["msi-2007", "msi-2010", "msi-2013", "msi-2016"];

    // Product IDs from "Remove existing MSI versions of Office"; the R suffix is the retail edition.
    private static readonly Dictionary<string, string[]> IgnoreIds = new()
    {
        [FamilyKeys.Visio] = ["VisPro", "VisProR", "VisStd", "VisStdR"],
        [FamilyKeys.Project] = ["PrjPro", "PrjProR", "PrjStd", "PrjStdR"],
        [FamilyKeys.SharePointDesigner] = ["SharePointDesigner"],
        [FamilyKeys.InfoPath] = ["InfoPath", "InfoPathR"],
        [FamilyKeys.AccessRuntime] = ["AccessRT"],
        [FamilyKeys.AccessDatabaseEngine] = ["AceRedist"],
    };

    /// <summary>Visio and Project do not exist in every language of the suite.</summary>
    public static string VisioProjectLanguage(string language) =>
        Catalog.FindLanguage(language)?.VisioProject ?? language;

    public static XDocument BuildInstall(MigrationProfile profile)
    {
        var o = profile.Install;
        var languages = LanguageElements(o).ToList();
        var add = AddElement(o);

        add.Add(ProductElement(o.ProductId, languages, o.ExcludedApps));
        if (o.Visio == OptionalProductMode.Always)
        {
            add.Add(ProductElement(o.VisioProductId, languages.Select(ForVisioProject), o.ExcludedApps));
        }

        if (o.ProjectApp == OptionalProductMode.Always)
        {
            add.Add(ProductElement(o.ProjectProductId, languages.Select(ForVisioProject), o.ExcludedApps));
        }

        var root = new XElement("Configuration", add,
            Property("SharedComputerLicensing", o.SharedComputerLicensing ? "1" : "0"),
            Property("FORCEAPPSHUTDOWN", "TRUE"));

        if (!string.IsNullOrWhiteSpace(o.TenantAssociationKey))
        {
            root.Add(Property("TenantAssociationKey", o.TenantAssociationKey.Trim()));
        }

        root.Add(o.UpdatesEnabled
            ? new XElement("Updates", new XAttribute("Enabled", "TRUE"), new XAttribute("Channel", o.Channel))
            : new XElement("Updates", new XAttribute("Enabled", "FALSE")));

        if (RemoveMsiElement(profile.Removal) is { } removeMsi)
        {
            root.Add(removeMsi);
        }

        MergePreserved(root, add, o.PreservedXml);
        root.Add(new XElement("Display", new XAttribute("Level", "None"), new XAttribute("AcceptEULA", "TRUE")));
        return new XDocument(root);
    }

    /// <summary>Configuration for downloading the Office source to the share. All languages are concrete here.</summary>
    public static XDocument BuildDownload(MigrationProfile profile, string sourcePath)
    {
        var o = profile.Install;
        var languages = SourceLanguages(o).Select(LanguageElement).ToList();
        var add = AddElement(o);
        add.SetAttributeValue("SourcePath", sourcePath);
        add.SetAttributeValue("AllowCdnFallback", null);
        add.Add(ProductElement(o.ProductId, languages, []));
        if (o.Visio != OptionalProductMode.Never)
        {
            add.Add(ProductElement(o.VisioProductId, languages.Select(ForVisioProject), []));
        }

        if (o.ProjectApp != OptionalProductMode.Never)
        {
            add.Add(ProductElement(o.ProjectProductId, languages.Select(ForVisioProject), []));
        }

        return new XDocument(new XElement("Configuration", add));
    }

    public static IReadOnlyList<string> SourceLanguages(InstallOptions o) =>
        [.. o.Languages.Concat(o.SourceLanguages).Select(l => l.ToLowerInvariant()).Distinct()];

    /// <summary>
    /// RemoveMSI removes every MSI version from 2007 to 2016 at once. It is therefore only allowed when all of them were
    /// selected, and products to keep are excluded by name.
    /// </summary>
    public static XElement? RemoveMsiElement(RemovalOptions o)
    {
        if (!o.Enabled || !o.UseRemoveMsiSafetyNet || !MsiReleasesCoveredByRemoveMsi.All(o.Releases.Contains))
        {
            return null;
        }

        var kept = Catalog.Families.Where(f => !o.Families.Contains(f.Key)).Select(f => f.Key).ToList();
        if (kept.Any(k => !IgnoreIds.ContainsKey(k)))
        {
            return null;
        }

        return new XElement("RemoveMSI",
            kept.SelectMany(k => IgnoreIds[k]).Select(id => new XElement("IgnoreProduct", new XAttribute("ID", id))));
    }

    public static string ToText(XDocument document)
    {
        var builder = new StringBuilder();
        var settings = new XmlWriterSettings { Indent = true, IndentChars = "  ", OmitXmlDeclaration = true, NewLineChars = "\r\n" };
        using (var writer = XmlWriter.Create(builder, settings))
        {
            document.Save(writer);
        }

        return builder.Append("\r\n").ToString();
    }

    private static XElement AddElement(InstallOptions o)
    {
        var add = new XElement("Add",
            new XAttribute("OfficeClientEdition", o.Architecture.ToString(CultureInfo.InvariantCulture)),
            new XAttribute("Channel", o.Channel));
        if (!string.IsNullOrWhiteSpace(o.Version))
        {
            add.Add(new XAttribute("Version", o.Version.Trim()));
        }

        if (o.Source != OfficeSource.Share)
        {
            add.Add(new XAttribute("AllowCdnFallback", "TRUE"));
        }

        return add;
    }

    private static IEnumerable<XElement> LanguageElements(InstallOptions o)
    {
        if (o.LanguageMode == LanguageMode.MatchOs && o.Languages.Count > 0)
        {
            yield return new XElement("Language", new XAttribute("ID", "MatchOS"), new XAttribute("Fallback", o.Languages[0]));
            foreach (var extra in o.Languages.Skip(1))
            {
                yield return LanguageElement(extra);
            }

            yield break;
        }

        foreach (var language in o.Languages)
        {
            yield return LanguageElement(language);
        }
    }

    private static XElement LanguageElement(string id) => new("Language", new XAttribute("ID", id.ToLowerInvariant()));

    private static XElement ForVisioProject(XElement language)
    {
        var copy = new XElement(language);
        foreach (var attribute in copy.Attributes().Where(a => a.Value != "MatchOS"))
        {
            attribute.Value = VisioProjectLanguage(attribute.Value);
        }

        return copy;
    }

    private static XElement ProductElement(string id, IEnumerable<XElement> languages, IEnumerable<string> excludedApps) =>
        new("Product", new XAttribute("ID", id),
            // Two suite languages can map to the same Visio language.
            languages.Select(l => new XElement(l)).DistinctBy(l => l.Attribute("ID")!.Value),
            excludedApps.Order(StringComparer.Ordinal).Select(app => new XElement("ExcludeApp", new XAttribute("ID", app))));

    private static XElement Property(string name, string value) =>
        new("Property", new XAttribute("Name", name), new XAttribute("Value", value));

    private static void MergePreserved(XElement root, XElement add, string? preservedXml)
    {
        if (string.IsNullOrWhiteSpace(preservedXml))
        {
            return;
        }

        foreach (var element in SafeXml.Parse(preservedXml).Root!.Elements())
        {
            (element.Name.LocalName == "Product" ? add : root).Add(new XElement(element));
        }
    }
}
