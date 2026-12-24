using System.Net;
using System.Text;

namespace YS.OfficeMigrator.Core.Generators;

/// <summary>Self-contained page in house style: no external files, so it also opens on a server without internet.</summary>
internal static class HtmlPage
{
    private static readonly Lazy<string> Css = new(() =>
    {
        using var reader = new StreamReader(typeof(HtmlPage).Assembly.GetManifestResourceStream("style.css")!);
        return reader.ReadToEnd();
    });

    public static string E(string? text) => WebUtility.HtmlEncode(text ?? "");

    public static string Build(string title, string subtitle, string body, byte[]? customerLogo = null)
    {
        var logo = customerLogo is null ? "" : $"<img alt=\"Klantlogo\" src=\"data:image/png;base64,{Convert.ToBase64String(customerLogo)}\">";
        return $"""
            <!DOCTYPE html>
            <html lang="nl">
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>{E(title)}</title>
            <style>
            {Css.Value}
            </style>
            </head>
            <body>
            <header><div class="wrap">
            <div class="merk"><span>{E(Branding.Company)}</span>{logo}</div>
            <h1>{E(title)}</h1>
            <p>{E(subtitle)}</p>
            </div></header>
            <main><div class="wrap">
            {body}
            </div></main>
            <footer><div class="wrap"><b>{E(Branding.Company)}</b> · {E(Branding.Slogan)} · Gemaakt met {E(Branding.ProductName)} {E(Branding.Version)}</div></footer>
            </body>
            </html>

            """;
    }

    public static string KeyValues(params (string Key, string? Value)[] rows)
    {
        var html = new StringBuilder("<table class=\"kv\"><tbody>");
        foreach (var (key, value) in rows.Where(r => !string.IsNullOrWhiteSpace(r.Value)))
        {
            html.Append("<tr><th scope=\"row\">").Append(E(key)).Append("</th><td>").Append(E(value)).Append("</td></tr>");
        }

        return html.Append("</tbody></table>").ToString();
    }

    public static string Command(string command) => $"<pre>{E(command)}</pre>";
}
