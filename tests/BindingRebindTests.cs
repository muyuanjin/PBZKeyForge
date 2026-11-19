using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Windows.Forms;
using PBZKeyForge;

class BindingRebindTests
{
    const BindingFlags Hidden = BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public;
    const string Dragon = "move:Weapon.YanYueDao.AzureDragon";
    const string GhostFire = "move:Accessory.RandomDrink.GhostFire.Launch";
    static int checks;
    static void Check(bool value, string message) { checks++; if (!value) throw new Exception(message); }
    static T Field<T>(object owner, string name) { return (T)owner.GetType().GetField(name, Hidden).GetValue(owner); }
    static object Call(object owner, string name, params object[] args)
    { return owner.GetType().GetMethods(Hidden).Single(method => method.Name == name && method.GetParameters().Length == args.Length).Invoke(owner, args); }
    static BindingWorkspace Workspace(out KeyEnhancementConfiguration config, bool pad = false)
    {
        config = new KeyEnhancementConfiguration { Enabled = true };
        return new BindingWorkspace(EditorSession.CreateOffline(), config, config.Clone(), pad, pad ? 0 : -1);
    }
    static BindingEntry Settings(string key, string trigger = "pulse")
    {
        return new BindingEntry { Keys = new[] { key }, Trigger = trigger, Interval = .15, Seconds = .42, Threshold = .7, Count = 3, Priority = 7,
            BypassResources = true, BypassRestrictions = true, RestrictionBypasses = new[] { "equipment", "cooldown" },
            DamageMultiplier = 2.5, StartupSpeed = 1.7, RecoverySpeed = .6, SuperArmor = true, Invincible = true };
    }
    [STAThread]
    static int Main(string[] args)
    {
        try
        {
            I18n.Current = "zh-Hans";
            foreach (bool pad in new[] { false, true }) Parameters(pad);
            MultipleOutputs(); NativeBindings(); Rollback(); Scope(); Values(); InputConditions(); MenuEditing(); MenuRebinding();
            Ui(args.FirstOrDefault() ?? "dist/rebind/check");
            Console.WriteLine("BindingRebindTests PASS " + checks); return 0;
        }
        catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
    }
    static void Parameters(bool pad)
    {
        KeyEnhancementConfiguration config;
        var workspace = Workspace(out config, pad);
        byte[] saved = workspace.Session.ExportCurrentScheme();
        string key = pad ? "Gamepad_DPad_Down" : "F9";
        var abilities = workspace.Functions.Where(item => item.Targets.Any(target => target.Kind == "ability") && workspace.ResourceKinds(item.Id).Length > 0).Take(2).ToArray();
        var entry = workspace.Add(abilities[0].Id, Settings(key));
        entry = workspace.Rebind(entry, abilities[1].Id);
        Check(!workspace.Entries(abilities[0].Id).Any(item => !item.IsNative), "Rebind retained the previous action.");
        Check(entry.DamageMultiplier == 2.5 && entry.StartupSpeed == 1.7 && entry.RecoverySpeed == .6 && entry.BypassResources,
            "Compatible combat settings were lost.");
        Check(entry.SuperArmor && entry.Invincible && entry.BypassRestrictions && entry.RestrictionBypasses.SequenceEqual(new[] { "equipment", "cooldown" }), "Combat flags were lost.");
        Check(entry.Keys.SequenceEqual(new[] { key }) && entry.Trigger == "pulse" && entry.Interval == .15 && entry.Seconds == .42
            && entry.Threshold == .7 && entry.Count == 3 && entry.Priority == 7, "Input parameters changed.");
        entry = workspace.Rebind(entry, GhostFire);
        Check(entry.DamageMultiplier == 2.5 && entry.SuperArmor && entry.Invincible && entry.BypassRestrictions,
            "A move without phase speed lost unrelated combat settings.");
        Check(entry.StartupSpeed == 1 && entry.RecoverySpeed == 1, "Unsupported phase speeds were retained.");
        entry = workspace.Rebind(entry, Dragon);
        Check(!entry.BypassResources && entry.DamageMultiplier == 2.5, "The free buff cast inherited resource bypass or lost combat settings.");
        var nextTab = workspace.Functions.Single(item => item.TechnicalName != null && item.TechnicalName.EndsWith("/IA_NextTab", StringComparison.Ordinal));
        entry = workspace.Rebind(entry, nextTab.Id);
        Check(entry.DamageMultiplier == 1 && entry.StartupSpeed == 1 && entry.RecoverySpeed == 1 && !entry.BypassResources
            && !entry.BypassRestrictions && !entry.SuperArmor && !entry.Invincible, "Noncombat action retained unsupported settings.");
        Check(entry.Trigger == "pulse" && entry.Interval == .15 && entry.Priority == 7, "Noncombat rebind lost supported input settings.");
        string json = config.ToJson();
        workspace.Rebind(entry, nextTab.Id);
        Check(config.ToJson() == json, "Choosing the same action changed the binding.");
        workspace.Remove(entry);
        var defaultEntry = workspace.Add(abilities[0].Id, new BindingEntry { Keys = new[] { key }, Trigger = "default", StartupSpeed = 2, RecoverySpeed = .5 });
        entry = workspace.Rebind(defaultEntry, Dragon);
        Check(entry.Trigger == "default" && entry.Rule.DefaultTrigger && entry.Rule.Trigger == "down", "Default trigger did not follow the new move.");
        Check(entry.StartupSpeed == 2 && entry.RecoverySpeed == .5, "The buff cast lost supported phase rates.");
        string lua = config.CompileLua();
        Check(lua.Contains("[\"startup_speed\"]=2") && lua.Contains("[\"recovery_speed\"]=0.5") && lua.Contains(Dragon), "Rebound parameters did not compile.");
        var shared = UserPresetStore.ParseShare(UserPresetStore.Share(UserPresetStore.Capture(workspace.Session, "换绑", config))).KeyEnhancement;
        var restored = new BindingWorkspace(workspace.Session, shared, shared.Clone(), pad, pad ? 0 : -1).Entries(Dragon).Single(item => !item.IsNative);
        Check(restored.Trigger == "default" && restored.Keys.SequenceEqual(entry.Keys) && restored.StartupSpeed == 2 && restored.RecoverySpeed == .5,
            "Sharing lost the rebound action or settings.");
        Check(saved.SequenceEqual(workspace.Session.ExportCurrentScheme()), "Enhanced rebind edited the native save.");
    }
    static void MultipleOutputs()
    {
        KeyEnhancementConfiguration config;
        var workspace = Workspace(out config);
        var settings = Settings("F9");
        settings.Rule = new KeyEnhancementRule { Consume = true };
        var entries = workspace.AddFunctions(new[] { Dragon, "IA_LightAttack" }, settings);
        Check(config.Rules.Count == 1 && entries.Length == 2, "Mixed-output fixture was not shared.");
        var original = entries.Single(item => item.FunctionId == "IA_LightAttack");
        string nextTab = workspace.Functions.Single(item => item.TechnicalName != null && item.TechnicalName.EndsWith("/IA_NextTab", StringComparison.Ordinal)).Id;
        var changed = workspace.Rebind(entries.Single(item => item.FunctionId == Dragon), nextTab);
        var remaining = workspace.Entries("IA_LightAttack").Single(item => !item.IsNative);
        Check(remaining.RuleId == original.RuleId && remaining.DamageMultiplier == 2.5 && remaining.StartupSpeed == 1.7
            && remaining.RecoverySpeed == .6 && remaining.Interval == .15, "Another output changed during rebind.");
        Check(changed.RuleId != remaining.RuleId && changed.DamageMultiplier == 1 && changed.Interval == .15, "Detached output has incompatible settings.");
        Check(remaining.Rule.InputGroup == original.RuleId && changed.Rule.InputGroup == original.RuleId
            && remaining.Rule.Consume && changed.Rule.Consume, "Splitting consume-all did not retain the original input owner.");
        workspace.SetEnabled(changed, false);
        changed = workspace.Rebind(workspace.Entries(nextTab).Single(item => !item.IsNative), Dragon);
        Check(!changed.Enabled && !changed.Active, "Rebind enabled a disabled binding.");

        foreach (string group in new[] { null, "linked-input" })
        {
            workspace = Workspace(out config);
            settings = Settings("F9", "tap");
            settings.Rule = new KeyEnhancementRule { InputGroup = group };
            settings.Rule.ConsumeKeys.Add("F9");
            entries = workspace.AddFunctions(new[] { Dragon, "IA_LightAttack" }, settings);
            changed = workspace.Rebind(entries.Single(item => item.FunctionId == Dragon), GhostFire);
            remaining = workspace.Entries("IA_LightAttack").Single(item => !item.IsNative);
            string expectedOwner = group ?? entries[0].RuleId;
            Check(changed.Rule.InputGroup == expectedOwner && remaining.Rule.InputGroup == expectedOwner
                && changed.Rule.ConsumeKeys.SequenceEqual(settings.Rule.ConsumeKeys)
                && remaining.Rule.ConsumeKeys.SequenceEqual(settings.Rule.ConsumeKeys), "Splitting selected-key consumption changed its owner or keys.");
        }
    }
    static void NativeBindings()
    {
        KeyEnhancementConfiguration config;
        var workspace = Workspace(out config);
        var jump = workspace.Entries("IA_Jump").First(item => item.IsNative && !item.ReadOnly);
        var originalKeys = workspace.Session.Relations("IA_Jump", false, -1).Keys;
        var result = workspace.Rebind(jump, Dragon);
        Check(result.Keys.SequenceEqual(jump.Keys) && result.Trigger == "default", "Native rebind lost its input.");
        Check(!workspace.Session.Relations("IA_Jump", false, -1).Keys.Contains(jump.Keys[0]), "Native source still executes after rebind.");
        Check(workspace.Session.Relations("IA_Jump", false, -1).Keys.SequenceEqual(originalKeys.Except(jump.Keys)), "Native rebind removed another key.");
        workspace = Workspace(out config);
        var guard = workspace.Entries("IA_Guard").First(item => item.IsNative);
        var replaced = workspace.Replace(guard, Settings("F9", "tap"));
        result = workspace.Rebind(replaced, Dragon);
        Check(workspace.Entries("IA_Guard").Any(item => item.IsNative && item.Keys.SequenceEqual(guard.Keys) && item.Suppressed), "Rebind revived a replaced native guard.");
        Check(result.Rule.Suppressions.Count == replaced.Rule.Suppressions.Count, "Native replacement suppression count changed.");
        workspace.Remove(result);
        Check(workspace.Entries("IA_Guard").All(item => !item.Suppressed), "Removing the replacement failed to restore native guard.");
        replaced = workspace.Replace(workspace.Entries("IA_Guard").First(item => item.IsNative), Settings("F9", "tap"));
        config.Rules.Single().Outputs.Add(new KeyEnhancementOutput { Kind = "move", Tag = Dragon });
        replaced = workspace.Entries("IA_Guard").Single(item => !item.IsNative);
        result = workspace.Rebind(replaced, "IA_LightAttack");
        Check(result.Rule.Suppressions.Count == 2 && workspace.Entries("IA_Guard").Any(item => item.IsNative && item.Suppressed)
            && workspace.Entries(Dragon).Single(item => !item.IsNative).Rule.Suppressions.Count == 0, "Detaching a replacement lost or reassigned native suppression.");
        workspace = Workspace(out config); workspace.LiveEditing = true;
        jump = workspace.Entries("IA_Jump").First(item => item.IsNative);
        byte[] save = workspace.Session.ExportCurrentScheme();
        workspace.Rebind(jump, Dragon);
        Check(save.SequenceEqual(workspace.Session.ExportCurrentScheme()), "Live rebind edited the save draft.");
        Check(!workspace.Entries("IA_Jump").Any(item => item.Keys.SequenceEqual(jump.Keys)), "Live native source still executes after rebind.");
    }
    static void Rollback()
    {
        KeyEnhancementConfiguration config;
        var workspace = Workspace(out config);
        var source = workspace.Entries("IA_Jump").First(item => item.IsNative && !item.ReadOnly);
        config.CustomFunctions.Add(new KeyEnhancementOutput { Id = "invalid-property", Kind = "property" });
        string json = config.ToJson(); byte[] save = workspace.Session.ExportCurrentScheme();
        bool failed = false;
        try { workspace.Rebind(source, "custom:invalid-property"); } catch (InvalidDataException) { failed = true; }
        Check(failed, "Invalid target unexpectedly compiled.");
        Check(json == config.ToJson() && save.SequenceEqual(workspace.Session.ExportCurrentScheme()), "Failed rebind lost the original configuration or save.");
        Check(workspace.Entries(source.FunctionId).Any(item => item.Id == source.Id && !item.Suppressed), "Failed rebind lost the original binding.");
        config.CustomFunctions.Clear(); config.EnsureSchemes(workspace.Session);
        source = workspace.Add(Dragon, Settings("F9")); config.SetEnabled(false);
        source = workspace.Entries(Dragon).Single(item => !item.IsNative);
        config.CustomFunctions.Add(new KeyEnhancementOutput { Id = "invalid-property", Kind = "property" });
        json = config.ToJson(); failed = false;
        try { workspace.Rebind(source, "custom:invalid-property"); } catch (InvalidDataException) { failed = true; }
        Check(failed && json == config.ToJson(), "Disabled-scheme failure did not retain the original binding.");
    }
    static void Scope()
    {
        KeyEnhancementConfiguration config;
        var workspace = Workspace(out config);
        config.EnsureSchemes(workspace.Session);
        var source = workspace.Add(Dragon, Settings("F9"));
        config.StoreSelectedScheme();
        string other = config.Schemes.First(item => item.Id != config.SelectedSchemeId).Id;
        var untouched = config.Clone().Schemes.First(item => item.Id == other);
        string before = new System.Web.Script.Serialization.JavaScriptSerializer().Serialize(untouched);
        workspace.Rebind(source, GhostFire);
        config.StoreSelectedScheme();
        Check(new System.Web.Script.Serialization.JavaScriptSerializer().Serialize(config.Schemes.First(item => item.Id == other)) == before, "Rebind changed another scheme.");
        config.SetEnabled(false);
        source = workspace.Entries(GhostFire).Single(item => !item.IsNative);
        var rebound = workspace.Rebind(source, Dragon);
        Check(!config.Enabled && !rebound.Active && workspace.Entries(Dragon).Any(item => item.Id == rebound.Id), "Disabled-scheme rebind activated enhancement or lost its output.");
    }
    static void Values()
    {
        KeyEnhancementConfiguration config;
        var workspace = Workspace(out config);
        var source = workspace.Add("movement:forward", new BindingEntry { Keys = new[] { "F9" }, Trigger = "pulse" });
        var entry = workspace.Rebind(source, "movement:backward");
        Check(Convert.ToDouble(((Dictionary<string, object>)entry.OutputValue)["x"]) == -1, "Changing direction retained the old action's vector.");
        source = workspace.Add("IA_LightAttack", new BindingEntry { Keys = new[] { "F10" }, Trigger = "pulse", OutputValue = false });
        entry = workspace.Rebind(source, "IA_HeavyAttack");
        Check(object.Equals(entry.OutputValue, false), "Compatible Boolean output value was lost.");
        entry = workspace.Rebind(entry, "movement:forward");
        Check(Convert.ToDouble(((Dictionary<string, object>)entry.OutputValue)["x"]) == 1, "Incompatible Boolean value replaced the target vector.");
    }
    static IEnumerable<Control> All(Control root)
    { foreach (Control child in root.Controls) { yield return child; foreach (var item in All(child)) yield return item; } }
    static void InputConditions()
    {
        KeyEnhancementConfiguration config;
        var workspace = Workspace(out config);
        var settings = new BindingEntry { Keys = new string[0], Trigger = "sequence", Rule = new KeyEnhancementRule { Trigger = "sequence",
            Consume = true, WhenLua = "function(context) return context.gameplay end", InputGroup = "sequence-group" } };
        settings.Rule.Steps.Add(new[] { "F8" }); settings.Rule.Steps.Add(new[] { "F9", "F10" });
        settings.Rule.ConsumeKeys.Add("F8");
        var entry = workspace.Rebind(workspace.Add(Dragon, settings), "IA_LightAttack");
        Check(entry.Trigger == "sequence" && entry.Rule.Steps.Count == 2 && entry.Rule.Steps[1].SequenceEqual(new[] { "F9", "F10" })
            && entry.Rule.Consume && entry.Rule.ConsumeKeys.SequenceEqual(new[] { "F8" })
            && entry.Rule.InputGroup == "sequence-group" && entry.Rule.WhenLua == settings.Rule.WhenLua, "Rebind lost sequence, condition or consumption settings.");
        settings = new BindingEntry { Keys = new string[0], Trigger = "custom", Rule = new KeyEnhancementRule { Trigger = "custom", EvaluateLua = "function(context) return false end" } };
        settings.Rule.Watch.Add("F11"); settings.Rule.ConsumeKeys.Add("F11");
        entry = workspace.Rebind(workspace.Add("IA_LightAttack", settings), Dragon);
        Check(entry.Rule.Watch.SequenceEqual(new[] { "F11" }) && entry.Rule.EvaluateLua == settings.Rule.EvaluateLua
            && entry.Rule.ConsumeKeys.SequenceEqual(new[] { "F11" }), "Rebind lost custom trigger evaluation or watched inputs.");
    }
    static void Prepare(Form form)
    {
        form.CreateControl();
        typeof(Control).GetMethod("SetState", Hidden).Invoke(form, new object[] { 2, true });
        foreach (var child in All(form)) child.CreateControl();
        form.PerformLayout();
    }
    static void MenuEditing()
    {
        foreach (bool pad in new[] { false, true })
        foreach (bool enhanced in new[] { false, true })
        foreach (string id in new[] { "IA_OpenCharacterMenu", "IA_OpenMapMenu" })
        {
            KeyEnhancementConfiguration config;
            var workspace = Workspace(out config, pad); config.Enabled = enhanced;
            var source = workspace.Entries(id).First(item => item.IsNative && !item.ReadOnly);
            Check(!(bool)Call(workspace, "SupportsCombatTuning", id) && !(bool)Call(workspace, "SupportsPhaseSpeed", id),
                "Menu metadata must exclude combat tuning without validating runtime mapping support.");
            using (var dialog = new UnifiedBindingEditDialog(workspace, id, source, null, null))
            {
                Prepare(dialog);
                Check(!Field<CheckBox>(dialog, "superArmor").Visible && !Field<CheckBox>(dialog, "invincible").Visible,
                    "Menu editing must hide combat-only options.");
                string key = pad ? "Gamepad_DPad_Down" : "F9";
                Call(dialog, "SetKey", key); Call(dialog, "Save");
                Check(dialog.DialogResult == DialogResult.OK && dialog.Result.Keys.SequenceEqual(new[] { key }),
                    "Menu binding editor must accept an ordinary key change.");
                workspace.Replace(source, dialog.Result);
                Check(workspace.Entries(id).Any(item => item.IsNative && item.Keys.Contains(key)),
                    "Menu editing must retain the native save-binding path.");
            }
        }
    }
    static void MenuRebinding()
    {
        foreach (bool pad in new[] { false, true })
        foreach (bool enhanced in new[] { false, true })
        foreach (string menu in new[] { "IA_OpenCharacterMenu", "IA_OpenMapMenu" })
        foreach (bool fromMenu in new[] { false, true })
        {
            KeyEnhancementConfiguration config;
            var workspace = Workspace(out config, pad); config.Enabled = enhanced;
            string from = fromMenu ? menu : "IA_Jump", to = fromMenu ? "IA_Jump" : menu;
            foreach (var occupied in workspace.Entries(to).Where(item => item.IsNative && !item.ReadOnly).ToArray()) workspace.Remove(occupied);
            var source = workspace.Entries(from).First(item => item.IsNative && !item.ReadOnly);
            var otherKeys = workspace.Session.Relations(from, pad, pad ? 0 : -1).Keys.Except(source.Keys).ToArray();
            Check(BindingWorkspace.IsPlainBinding(source), "Menu rebind fixture must use an ordinary binding: " + from);
            BindingEntry rebound;
            try { rebound = workspace.Rebind(source, to); }
            catch (Exception ex) { throw new Exception("Menu rebind failed: " + from + " -> " + to + "; pad=" + pad + "; enhancement=" + enhanced, ex); }
            Check(rebound.IsNative && !rebound.IsRuntimeBinding && rebound.FunctionId == to && rebound.Keys.SequenceEqual(source.Keys),
                "Ordinary menu rebind must use the native save path in either direction.");
            Check(workspace.Session.Relations(from, pad, pad ? 0 : -1).Keys.SequenceEqual(otherKeys),
                "Menu rebind must remove only its source key.");
            Check(config.Rules.Count == 0 && config.NativeBindings.Count == 0 && config.Enabled == enhanced,
                "Ordinary menu rebind must not create runtime configuration or enable enhancement.");
            rebound = workspace.Rebind(rebound, from);
            Check(rebound.IsNative && rebound.Keys.SequenceEqual(source.Keys), "Menu rebind must also support switching back.");
        }

        foreach (bool pad in new[] { false, true })
        foreach (string menu in new[] { "IA_OpenCharacterMenu", "IA_OpenMapMenu" })
        {
            KeyEnhancementConfiguration config;
            var workspace = Workspace(out config, pad);
            foreach (var occupied in workspace.Entries(menu).Where(item => item.IsNative && !item.ReadOnly).ToArray()) workspace.Remove(occupied);
            var keys = new[] { pad ? "Gamepad_DPad_Down" : "F9" };
            var source = workspace.Add(Dragon, new BindingEntry { Keys = keys });
            var rebound = workspace.Rebind(source, menu);
            Check(rebound.IsNative && !rebound.IsRuntimeBinding && rebound.Keys.SequenceEqual(keys)
                && workspace.Session.Relations(menu, pad, pad ? 0 : -1).Keys.Contains(keys[0]) && config.Rules.Count == 0,
                "An ordinary enhanced binding did not move into the native menu slot.");
            workspace.Remove(rebound);

            source = workspace.Add(Dragon, new BindingEntry { Keys = keys, Trigger = "tap" });
            string before = config.ToJson();
            byte[] save = workspace.Session.ExportCurrentScheme();
            bool rejected = false;
            try { workspace.Rebind(source, menu); } catch (InvalidDataException) { rejected = true; }
            Check(rejected && config.ToJson() == before && save.SequenceEqual(workspace.Session.ExportCurrentScheme()),
                "Rebinding an advanced trigger to a native menu must preserve the original binding and save.");
        }
    }
    static void Shot(Form form, string path)
    { using (var image = new Bitmap(form.Width, form.Height)) { form.DrawToBitmap(image, new Rectangle(Point.Empty, image.Size)); image.Save(path); } }
    static void Ui(string output)
    {
        Directory.CreateDirectory(output);
        KeyEnhancementConfiguration config;
        var workspace = Workspace(out config);
        var source = workspace.Add(Dragon, Settings("F9"));
        string before = config.ToJson();
        using (var picker = new UnifiedActionChoiceDialog(workspace, "F9", null, null, source, true))
        {
            Prepare(picker);
            Check(!Field<BindingFunctionList>(picker, "functions").MultiSelect, "Rebind picker permits multiple targets.");
            Check(((BindingFunction)Field<BindingFunctionList>(picker, "functions").SelectedItem).Id == Dragon, "Rebind picker did not select the current action.");
            Check(!All(picker).Single(item => item.Name == "configureBinding").Visible && !All(picker).Single(item => item.Name == "addCustomFunction").Visible,
                "Rebind picker exposes add-only operations.");
            Check(!Field<CheckBox>(picker, "nativeAbilityTrigger").Visible, "Rebind picker changes global native-trigger preferences.");
            Shot(picker, Path.Combine(output, "picker.png"));
        }
        Check(before == config.ToJson(), "Cancelling rebind changed the workspace.");
        using (var dialog = new UnifiedActionBindingsDialog(workspace, Dragon, null, null))
        {
            Prepare(dialog);
            Check(All(dialog).Any(item => item.Name == "rebindBinding" && item.Visible && item.Enabled), "Action list has no rebind button.");
            Shot(dialog, Path.Combine(output, "action-bindings.png"));
        }
        using (var picker = new UnifiedActionChoiceDialog(workspace, "F9", null, null, source, true))
        {
            Field<TextBox>(picker, "search").Text = GhostFire;
            Call(picker, "FlushSearch"); Call(picker, "AddSelected");
            Check(picker.DialogResult == DialogResult.OK && workspace.Entries(GhostFire).Any(item => item.Interval == .15 && item.DamageMultiplier == 2.5 && item.StartupSpeed == 1),
                "Picker did not replace the action with compatible parameters.");
        }
        using (var picker = new UnifiedActionChoiceDialog(workspace, "F10", null))
            Check(Field<BindingFunctionList>(picker, "functions").MultiSelect, "Adding actions lost multiple selection.");
        using (var host = new Form { ClientSize = new Size(1260, 650), Font = new Font("Microsoft YaHei UI", 10f) })
        {
            var type = typeof(MainForm).Assembly.GetType("PBZKeyForge.KeyBindingView");
            var view = (Control)Activator.CreateInstance(type, true); view.Dock = DockStyle.Fill; host.Controls.Add(view);
            type.GetField("Workspace").SetValue(view, workspace);
            type.GetField("selectedKey", Hidden).SetValue(view, "F9");
            var snapshot = Call(workspace, "Snapshot");
            type.GetMethods(Hidden).Single(method => method.Name == "Render" && method.GetParameters().Length == 2).Invoke(view, new[] { workspace.Session, snapshot });
            Prepare(host);
            var rebind = All(view).Single(item => item.Name == "rebindBinding");
            Check(rebind.Visible && rebind.Enabled && rebind.Text == "换绑", "Key view has no usable rebind button.");
            var edit = All(view).Single(item => item.Name == "editBinding");
            Check(edit.Right <= rebind.Left && edit.Width > 0 && rebind.Parent.Top >= 40, "Key-view buttons overlap the action details.");
            Shot(host, Path.Combine(output, "key-bindings.png"));
        }
    }
}
