using Microsoft.AspNetCore.Html;
using Microsoft.AspNetCore.Mvc.Localization;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace Maroik.Website.Extensions;

/// <summary>
/// Renders the &lt;option&gt; list for an expenditure "subclass" &lt;select&gt; from
/// <c>ExpenditureClassPolicy.SubClassesByMainClass</c> (the domain policy backing
/// <c>ExpenditureClassPolicy.Validate</c>) instead of hardcoding it, so the list can't drift
/// out of sync with what the server actually accepts. Only the default main class's (first key's)
/// subclasses start visible/selected; the page's own <c>CreateFormShow*SubClassBySelected*MainClass</c>/
/// <c>EditFormShow*SubClassBySelected*MainClass</c> (site.ts) reveal the rest when the user picks a different main class.
/// Shared by the create/edit forms in both <c>Views/AccountBook/Expenditure.cshtml</c> and
/// <c>Views/Notice/FixedExpenditure.cshtml</c>, which would otherwise repeat this identical
/// default-computation + rendering loop four times. Takes the calling view's own
/// <c>localizer</c> (rather than resolving one itself) so each page's subclass labels
/// resolve from that page's own resource file.
/// </summary>
public static class ExpenditureSubClassOptionsExtensions
{
    /// <summary>
    /// Builds one <c>&lt;option&gt;</c> per (main class, subclass) pair; options of every main class but
    /// the default one carry <c>hidden</c>, and the default main class's first subclass is <c>selected</c>.
    /// </summary>
    /// <param name="html">The view's HTML helper (extension receiver; not otherwise used).</param>
    /// <param name="localizer">The calling view's localizer, used for each option's label.</param>
    /// <param name="subClassesByMainClass">The subclasses of each main class, from <c>IFinancePolicyService.GetFinanceFormRules</c>.</param>
    /// <returns>The rendered option list, ready to place inside the subclass <c>&lt;select&gt;</c>.</returns>
    // ReSharper disable once UnusedParameter.Global -- the receiver makes it callable as Html.X(...) from a view.
    public static IHtmlContent ExpenditureSubClassOptions(this IHtmlHelper html, IViewLocalizer localizer, IReadOnlyDictionary<string, IReadOnlyList<string>> subClassesByMainClass)
    {
        string defaultMainClass = subClassesByMainClass.Keys.First();
        string defaultSubClass = subClassesByMainClass[defaultMainClass][0];

        var content = new HtmlContentBuilder();
        foreach ((string mainClass, IReadOnlyList<string> subClasses) in subClassesByMainClass)
        {
            foreach (string subClass in subClasses)
            {
                var option = new TagBuilder("option")
                {
                    Attributes =
                    {
                        ["value"] = subClass
                    }
                };
                if (mainClass != defaultMainClass)
                    option.Attributes["hidden"] = "hidden";
                if (subClass == defaultSubClass)
                    option.Attributes["selected"] = "selected";
                option.InnerHtml.Append(localizer[subClass].Value);
                content.AppendHtml(option);
            }
        }
        return content;
    }
}
