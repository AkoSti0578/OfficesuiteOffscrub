using System.Xml;
using System.Xml.Linq;
using YS.OfficeMigrator.Core.Catalog;
using YS.OfficeMigrator.Core.Models;

namespace YS.OfficeMigrator.Core.Generators;

public sealed class OdtImportException(string message, Exception? inner = null) : Exception(message, inner);

/// <param name="Applied">What was taken over.</param>
/// <param name="Attention">What was changed or left out, and why.</param>
public sealed record OdtImportResult(IReadOnlyList<string> Applied, IReadOnlyList<string> Attention);

/// <summary>Takes over a configuration made on config.office.com.</summary>
public static class OdtConfigImporter
{
    private static readonly ProductCatalog Catalog = ProductCatalog.Default;

    private static readonly string[] ManagedProperties =
        ["SharedComputerLicensing", "FORCEAPPSHUTDOWN", "TenantAssociationKey"];

    public static OdtImportResult Import(string xml, InstallOptions target, RemovalOptions removal)
    {
        XElement root;
        try
        {
            root = SafeXml.Parse(xml).Root!;
        }
        catch (XmlException ex)
        {
            throw new OdtImportException("Dit bestand is geen geldige XML.", ex);
        }

        var add = root.Name.LocalName == "Configuration" ? root.Element("Add") : null;
        var products = add?.Elements("Product").ToList();
        if (add is null || products is null || products.Count == 0)
        {
            throw new OdtImportException("Dit is geen Office-configuratie: het onderdeel Add met een Product ontbreekt.");
        }

        var suite = products.FirstOrDefault(p => Catalog.FindSuite(Attribute(p, "ID")) is not null)
            ?? throw new OdtImportException(
                "In dit bestand staat geen Microsoft 365 Apps for enterprise of business. Andere pakketten rolt deze app niet uit.");

        List<string> applied = [];
        List<string> attention = [];
        var preserved = new XElement("Preserved");

        target.Enabled = true;
        target.ProductId = Catalog.FindSuite(Attribute(suite, "ID"))!.Id;
        applied.Add($"Product: {Catalog.FindSuite(target.ProductId)!.Name}");

        ImportOptionalProducts(products, suite, target, preserved, applied, attention);
        ImportAddAttributes(add, target, applied, attention);
        ImportLanguages(suite, target, applied, attention);

        target.ExcludedApps.ReplaceWith(suite.Elements("ExcludeApp").Select(e => Attribute(e, "ID"))
            .Select(id => Catalog.FindApp(id)?.Id ?? id).Where(id => id.Length > 0));
        applied.Add(target.ExcludedApps.Count == 0
            ? "Geen programma's uitgesloten"
            : $"Uitgesloten: {string.Join(", ", target.ExcludedApps.Select(a => Catalog.FindApp(a)?.Name ?? a))}");

        ImportProperties(root, target, preserved, applied, attention);

        if (root.Element("Updates") is { } updates)
        {
            target.UpdatesEnabled = !Attribute(updates, "Enabled").Equals("FALSE", StringComparison.OrdinalIgnoreCase);
            if (updates.Attribute("UpdatePath") is not null)
            {
                attention.Add("Een eigen updatelocatie (UpdatePath) is niet overgenomen; Office werkt bij via het gekozen kanaal.");
            }
        }

        removal.UseRemoveMsiSafetyNet = root.Element("RemoveMSI") is not null;
        foreach (var element in root.Elements())
        {
            switch (element.Name.LocalName)
            {
                case "Add" or "Property" or "Updates" or "RemoveMSI" or "Info":
                    break;
                case "Display":
                    attention.Add("De weergave-instelling is niet overgenomen; de installatie loopt altijd stil op de achtergrond.");
                    break;
                case "Logging":
                    attention.Add("De loglocatie is niet overgenomen; de client bepaalt die zelf.");
                    break;
                case "Remove":
                    attention.Add("Het onderdeel Remove is niet overgenomen. Kies in stap 2 wat er verwijderd moet worden.");
                    break;
                default:
                    preserved.Add(new XElement(element));
                    applied.Add($"Ongewijzigd overgenomen: {element.Name.LocalName}");
                    break;
            }
        }

        target.PreservedXml = preserved.HasElements ? preserved.ToString() : null;
        return new OdtImportResult(applied, attention);
    }

    private static void ImportOptionalProducts(List<XElement> products, XElement suite, InstallOptions target, XElement preserved,
        List<string> applied, List<string> attention)
    {
        target.Visio = OptionalProductMode.Never;
        target.ProjectApp = OptionalProductMode.Never;
        foreach (var product in products)
        {
            if (product.Attribute("PIDKEY") is not null)
            {
                attention.Add($"De productsleutel van {Attribute(product, "ID")} is niet overgenomen: sleutels horen niet in een profiel of op een share.");
            }

            if (product == suite)
            {
                continue;
            }

            var id = Attribute(product, "ID");
            if (id.StartsWith("Visio", StringComparison.OrdinalIgnoreCase))
            {
                target.Visio = OptionalProductMode.Always;
                target.VisioProductId = id;
                applied.Add($"Visio: altijd installeren ({id})");
            }
            else if (id.StartsWith("Project", StringComparison.OrdinalIgnoreCase))
            {
                target.ProjectApp = OptionalProductMode.Always;
                target.ProjectProductId = id;
                applied.Add($"Project: altijd installeren ({id})");
            }
            else
            {
                var copy = new XElement(product);
                copy.SetAttributeValue("PIDKEY", null);
                preserved.Add(copy);
                applied.Add($"Extra product ongewijzigd overgenomen: {id}");
            }
        }
    }

    private static void ImportAddAttributes(XElement add, InstallOptions target, List<string> applied, List<string> attention)
    {
        target.Architecture = Attribute(add, "OfficeClientEdition") == "32" ? 32 : 64;
        applied.Add($"{target.Architecture}-bit");

        var channel = Attribute(add, "Channel");
        var known = Catalog.FindChannel(channel);
        if (known is { Offered: true })
        {
            target.Channel = known.Key;
            applied.Add($"Kanaal: {known.Name}");
        }
        else
        {
            target.Channel = "MonthlyEnterprise";
            attention.Add(channel.Length == 0
                ? "Er stond geen updatekanaal in het bestand; gekozen is Monthly Enterprise Channel."
                : $"Kanaal {known?.Name ?? channel} wordt niet meer aangeboden; gekozen is Monthly Enterprise Channel.");
        }

        var version = Attribute(add, "Version");
        target.Version = version.Length == 0 || version.Equals("MatchInstalled", StringComparison.OrdinalIgnoreCase) ? null : version;
        if (target.Version is not null)
        {
            applied.Add($"Vaste versie: {target.Version}");
        }

        if (add.Attribute("SourcePath") is not null)
        {
            attention.Add("Het bronpad is niet overgenomen; de app plaatst de bronbestanden zelf op de share.");
        }

        if (add.Attribute("OfficeMgmtCOM") is not null)
        {
            attention.Add("OfficeMgmtCOM (updates via Configuration Manager) is niet overgenomen.");
        }
    }

    private static void ImportLanguages(XElement suite, InstallOptions target, List<string> applied, List<string> attention)
    {
        List<string> languages = [];
        target.LanguageMode = LanguageMode.Fixed;
        foreach (var element in suite.Elements("Language"))
        {
            var id = Attribute(element, "ID");
            if (id.Equals("MatchOS", StringComparison.OrdinalIgnoreCase) || id.Equals("MatchPreviousMSI", StringComparison.OrdinalIgnoreCase) ||
                id.Equals("MatchInstalled", StringComparison.OrdinalIgnoreCase))
            {
                target.LanguageMode = id.Equals("MatchOS", StringComparison.OrdinalIgnoreCase) ? LanguageMode.MatchOs : LanguageMode.MatchPrevious;
                var fallback = Attribute(element, "Fallback");
                if (Catalog.FindLanguage(fallback) is { } language)
                {
                    languages.Insert(0, language.Id);
                }
            }
            else if (Catalog.FindLanguage(id) is { } language)
            {
                languages.Add(language.Id);
            }
            else
            {
                attention.Add($"Taal {id} is niet bekend en is overgeslagen.");
            }
        }

        if (languages.Count == 0)
        {
            languages.Add("nl-nl");
            attention.Add("Er stond geen vaste taal of terugvaltaal in het bestand; gekozen is Nederlands.");
        }

        target.Languages.ReplaceWith(languages);
        applied.Add(target.LanguageMode switch
        {
            LanguageMode.MatchOs => $"Taal van Windows, met terugval op {string.Join(", ", languages)}",
            LanguageMode.MatchPrevious => $"Zelfde talen als voorheen, met terugval op {string.Join(", ", languages)}",
            _ => $"Talen: {string.Join(", ", languages)}",
        });
    }

    private static void ImportProperties(XElement root, InstallOptions target, XElement preserved, List<string> applied, List<string> attention)
    {
        target.SharedComputerLicensing = false;
        target.TenantAssociationKey = null;
        foreach (var property in root.Elements("Property"))
        {
            var name = Attribute(property, "Name");
            var value = Attribute(property, "Value");
            if (name.Equals("SharedComputerLicensing", StringComparison.OrdinalIgnoreCase))
            {
                target.SharedComputerLicensing = value == "1";
                if (target.SharedComputerLicensing)
                {
                    applied.Add("Gedeelde activering aan");
                }
            }
            else if (name.Equals("TenantAssociationKey", StringComparison.OrdinalIgnoreCase))
            {
                target.TenantAssociationKey = value;
                applied.Add("Tenant Association Key overgenomen");
            }
            else if (name.Equals("DeviceBasedLicensing", StringComparison.OrdinalIgnoreCase) && value == "0" ||
                     name.Equals("SCLCacheOverride", StringComparison.OrdinalIgnoreCase) && value == "0" ||
                     name.Equals("AUTOACTIVATE", StringComparison.OrdinalIgnoreCase) && value == "0")
            {
                // These are the documented defaults that config.office.com always writes.
            }
            else if (!ManagedProperties.Contains(name, StringComparer.OrdinalIgnoreCase))
            {
                preserved.Add(new XElement(property));
                applied.Add($"Ongewijzigd overgenomen: {name} = {value}");
            }
        }
    }

    private static string Attribute(XElement element, string name) =>
        element.Attributes().FirstOrDefault(a => a.Name.LocalName.Equals(name, StringComparison.OrdinalIgnoreCase))?.Value.Trim() ?? "";
}
