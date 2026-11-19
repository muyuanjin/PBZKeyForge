using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Reflection;
using System.Web.Script.Serialization;
using PBZKeyForge;

class EnhancementComparisonTests
{
    const BindingFlags Hidden = BindingFlags.Static | BindingFlags.Instance | BindingFlags.NonPublic;
    static readonly MethodInfo Same = typeof(KeyEnhancementConfiguration).GetMethod("SameContent", Hidden);
    static readonly MethodInfo Json = typeof(KeyEnhancementConfiguration).GetMethod("CanonicalJson", Hidden);
    static readonly MethodInfo Deployment = typeof(KeyEnhancementConfiguration).GetMethod("DeploymentEquals", Hidden);
    static int checks;
    static void Check(bool value, string message) { checks++; if (!value) throw new Exception(message); }
    static string Canonical(object value) { return (string)Json.Invoke(null, new[] { value }); }
    static void Equivalent(object left, object right, string name)
    { Check((bool)Same.Invoke(null, new[] { left, right }) == (Canonical(left) == Canonical(right)), name + " differs from canonical JSON equality."); }
    static object Change(Type type, object value)
    {
        if (type == typeof(string)) return (value as string ?? "") + "changed";
        if (type == typeof(bool)) return !(bool)value;
        if (type == typeof(bool?)) return value == null ? (object)true : null;
        if (type == typeof(int)) return (int)value + 1;
        if (type == typeof(double)) return (double)value + .5;
        if (type == typeof(double?)) return value == null ? (object).5 : null;
        if (type == typeof(object)) return new Dictionary<string, object> { { "value", 1 } };
        if (type.IsArray) return value == null ? Array.CreateInstance(type.GetElementType(), 1) : null;
        if (typeof(IList).IsAssignableFrom(type))
        {
            var list = (IList)Activator.CreateInstance(type);
            Type element = type.GetGenericArguments()[0];
            list.Add(element == typeof(string) ? "K" : element.IsArray ? Array.CreateInstance(element.GetElementType(), 0) : Activator.CreateInstance(element)); return list;
        }
        throw new Exception("No mutation for " + type);
    }
    static void Fields()
    {
        var serializer = new JavaScriptSerializer();
        foreach (Type type in new[] { typeof(KeyEnhancementConfiguration), typeof(KeyEnhancementScheme), typeof(KeyEnhancementRule),
            typeof(KeyEnhancementOutput), typeof(KeyEnhancementSuppression), typeof(NativeBindingOverride) })
        {
            object left = Activator.CreateInstance(type);
            object right = serializer.Deserialize(serializer.Serialize(left), type);
            Equivalent(left, right, type.Name + " copy");
            foreach (var field in type.GetFields(BindingFlags.Instance | BindingFlags.Public))
            {
                object original = field.GetValue(right); field.SetValue(right, Change(field.FieldType, original));
                Equivalent(left, right, type.Name + "." + field.Name); field.SetValue(right, original);
            }
        }
        var output = new KeyEnhancementOutput { Value = new Dictionary<string, object> { { "x", 1 }, { "y", new object[] { 2, "a" } } } };
        var reordered = new KeyEnhancementOutput { Value = new Dictionary<string, object> { { "y", new object[] { 2.0, "a" } }, { "x", 1.0 } } };
        Equivalent(output, reordered, "Dictionary order and numeric representation");
        output.Value = 1.00m; reordered.Value = 1.0m; Equivalent(output, reordered, "Decimal scale");
        output.Args = new object[] { true, new Dictionary<string, object> { { "x", 3 } } };
        reordered.Args = new object[] { true, new Dictionary<string, object> { { "x", 4 } } };
        Equivalent(output, reordered, "Nested argument mutation");
    }
    static void Schemes()
    {
        var config = new KeyEnhancementConfiguration { Enabled = true };
        config.EnsureSchemes(EditorSession.CreateOffline());
        var baseline = config.Clone();
        var content = typeof(KeyEnhancementConfiguration).GetMethod("ContentEquals", Hidden);
        Action parity = delegate {
            Check((bool)Deployment.Invoke(config, new object[] { baseline }) == (config.DeploymentJson() == baseline.DeploymentJson()), "Deployment selection differs from JSON.");
            Check((bool)content.Invoke(config, new object[] { baseline }) == (config.ToJson() == baseline.ToJson()), "Undo content differs from JSON.");
        };
        parity();
        config.SelectScheme(config.Schemes.Last().Id); parity();
        config.Rules.Add(new KeyEnhancementRule { Keys = new List<string> { "F8" }, Outputs = new List<KeyEnhancementOutput> {
            new KeyEnhancementOutput { Kind = "ability", Tag = "Ability.Action.Hun.SpecialDash", Payload = new Dictionary<string, object> { { "x", 1 } } }
        } }); parity();
        var copy = config.Clone(); Check(copy.ToJson() == config.ToJson(), "Cloning changed the serialized configuration.");
        copy.Rules.Last().Keys.Add("K");
        ((IDictionary<string, object>)copy.Rules.Last().Outputs[0].Payload)["x"] = 2;
        Check(config.Rules.Last().Keys.SequenceEqual(new[] { "F8" }) && Convert.ToInt32(((IDictionary<string, object>)config.Rules.Last().Outputs[0].Payload)["x"]) == 1,
            "Cloning shared mutable keys or payloads.");
        config.ActiveSchemeId = config.SelectedSchemeId; parity(); config.SetEnabled(false); parity();
    }
    static void Catalog()
    {
        var config = new KeyEnhancementConfiguration { Enabled = true };
        var workspace = new BindingWorkspace(EditorSession.CreateOffline(), config, config.Clone(), false, -1);
        var functions = workspace.Functions; var choices = workspace.FunctionChoices;
        var added = workspace.Add("ability:Ability.Action.Hun.SpecialDash", new BindingEntry { Keys = new[] { "F8" } });
        Check(object.ReferenceEquals(functions, workspace.Functions) && object.ReferenceEquals(choices, workspace.FunctionChoices), "Adding a catalog action rebuilt the catalog.");
        workspace.Remove(added); Check(object.ReferenceEquals(functions, workspace.Functions), "Removing a catalog binding rebuilt the catalog.");
        string custom = workspace.AddCustomDefinition(new KeyEnhancementOutput { Kind = "property", Property = "bTest", Value = true }, "custom name");
        Check(workspace.Functions.Single(item => item.Id == custom).Label == "custom name", "Custom definition did not refresh the catalog.");
        config.CustomFunctions.Single().Name = "renamed";
        Check(workspace.Functions.Single(item => item.Id == custom).Label == "renamed", "Renaming a custom definition retained the old label.");
    }
    static string SharedContent(KeyEnhancementConfiguration value)
    { return Canonical(new { value.Enabled, value.RuntimeHotkeys, value.CustomFunctions, value.Hooks, value.CustomLua, value.SchemeSwitchBindings }); }
    static string SchemeContent(KeyEnhancementScheme value)
    { return Canonical(new { value.NativeBindings, value.Rules, value.Suppressions, value.NativeAbilitySuppressions }); }
    static void TabContent()
    {
        var config = new KeyEnhancementConfiguration { Enabled = true };
        config.EnsureSchemes(EditorSession.CreateOffline()); var baseline = config.Clone();
        var shared = typeof(KeyEnhancementConfiguration).GetMethod("SharedSchemeEquals", Hidden);
        var bindings = typeof(KeyEnhancementConfiguration).GetMethod("SchemeBindingsEqual", Hidden);
        foreach (string name in new[] { "Enabled", "RuntimeHotkeys", "CustomFunctions", "Hooks", "CustomLua", "SchemeSwitchBindings" })
        {
            var copy = baseline.Clone(); var field = typeof(KeyEnhancementConfiguration).GetField(name);
            field.SetValue(copy, Change(field.FieldType, field.GetValue(copy)));
            Check((bool)shared.Invoke(copy, new object[] { baseline }) == (SharedContent(copy) == SharedContent(baseline)), "Shared tab content differs for " + name);
        }
        foreach (string name in new[] { "NativeBindings", "Rules", "Suppressions", "NativeAbilitySuppressions", "Name", "BuiltIn" })
        {
            var copy = baseline.Clone(); var scheme = copy.Schemes.Last(); var field = typeof(KeyEnhancementScheme).GetField(name);
            field.SetValue(scheme, Change(field.FieldType, field.GetValue(scheme)));
            foreach (var current in copy.Schemes)
                Check((bool)bindings.Invoke(copy, new object[] { baseline, current.Id }) == (SchemeContent(current) == SchemeContent(baseline.Schemes.Single(item => item.Id == current.Id))), "Tab binding content differs for " + name);
        }
        baseline.Schemes.RemoveAt(baseline.Schemes.Count - 1);
        Check(!(bool)bindings.Invoke(config, new object[] { baseline, config.Schemes.Last().Id }), "A new scheme was not marked changed.");
    }
    [STAThread] static int Main()
    {
        try { I18n.Current = "zh-Hans"; Fields(); Schemes(); Catalog(); TabContent(); Console.WriteLine("EnhancementComparisonTests PASS " + checks); return 0; }
        catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
    }
}
