using System.Xml;
using System.Xml.Linq;

namespace YS.OfficeMigrator.Core.Generators;

/// <summary>XML from outside is read without DTDs and external entities.</summary>
public static class SafeXml
{
    public static XDocument Parse(string xml)
    {
        using var text = new StringReader(xml.TrimStart('\uFEFF'));
        using var reader = XmlReader.Create(text, new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null });
        return XDocument.Load(reader);
    }
}
