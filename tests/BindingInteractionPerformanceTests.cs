using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Windows.Forms;
using PBZKeyForge;

class BindingInteractionPerformanceTests
{
    const BindingFlags Hidden = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
    const string Dash = "ability:Ability.Action.Hun.SpecialDash";
    const string Dragon = "move:Weapon.YanYueDao.AzureDragon";
    static int checks;
    static string output;
    static TimeSpan screenshotTime;
    static T Field<T>(object owner, string name) { return (T)owner.GetType().GetField(name, Hidden).GetValue(owner); }
    static object Call(object owner, string name, params object[] args)
    { return owner.GetType().GetMethods(Hidden).Single(method => method.Name == name && method.GetParameters().Length == args.Length).Invoke(owner, args); }
    static void Check(bool value, string message) { checks++; if (!value) throw new Exception(message); }
    static IEnumerable<Control> All(Control owner)
    { foreach (Control child in owner.Controls) { yield return child; foreach (Control descendant in All(child)) yield return descendant; } }
    static Button Button(Control owner, string name) { return All(owner).OfType<Button>().Single(item => item.Name == name); }
    static void Measure(string name, Action action)
    {
        TimeSpan capturesBefore = screenshotTime;
        var timer = Stopwatch.StartNew(); action();
        Console.WriteLine("{0}: {1:F2} ms", name, (timer.Elapsed - (screenshotTime - capturesBefore)).TotalMilliseconds);
    }
    static void Shot(Form form, string name)
    {
        var timer = Stopwatch.StartNew();
        using (var bitmap = new Bitmap(form.Width, form.Height))
        { form.DrawToBitmap(bitmap, new Rectangle(Point.Empty, bitmap.Size)); bitmap.Save(Path.Combine(output, name + ".png")); }
        screenshotTime += timer.Elapsed;
    }
    static void Dialog<T>(string name, Action open, Action<T> operate) where T : Form
    {
        Exception failure = null; bool opened = false;
        var watch = Stopwatch.StartNew();
        using (var timer = new Timer { Interval = 1 })
        {
            timer.Tick += delegate {
                var dialog = Application.OpenForms.OfType<T>().FirstOrDefault(item => item.Visible);
                if (dialog == null) return;
                timer.Stop(); opened = true;
                try
                {
                    dialog.Refresh();
                    Console.WriteLine("{0} first frame: {1:F2} ms", name, watch.Elapsed.TotalMilliseconds);
                    operate(dialog);
                }
                catch (Exception ex) { failure = ex; }
                finally { if (!dialog.IsDisposed && dialog.Visible) dialog.Close(); }
            };
            timer.Start(); open(); timer.Stop();
        }
        if (failure != null) throw failure;
        Check(opened, name + " did not open its dialog.");
    }
    static void Select(UnifiedActionChoiceDialog dialog, string id)
    {
        var groups = Field<ComboBox>(dialog, "groups"); groups.SelectedIndex = 0;
        var list = Field<BindingFunctionList>(dialog, "functions"); list.ClearSelected();
        list.SelectedIndex = Enumerable.Range(0, list.Items.Count).First(index => ((BindingFunction)list.Items[index]).Id == id);
    }
    static object Row(Control view, string functionId)
    {
        return Field<IList>(view, "actionRows").Cast<object>()
            .Single(row => Field<BindingEntry>(row, "Entry").FunctionId == functionId);
    }
    static void DeferredHandles(BindingWorkspace workspace)
    {
        var type = typeof(MainForm).Assembly.GetType("PBZKeyForge.EditorComboBox");
        using (var combo = (ComboBox)Activator.CreateInstance(type, true))
        {
            combo.DropDownStyle = ComboBoxStyle.DropDownList;
            combo.Items.AddRange(new object[] { "one", "two" }); combo.SelectedIndex = 1;
            Check(!combo.IsHandleCreated, "Configuring a dropdown created its native window before attachment.");
        }
        using (var editor = new UnifiedBindingEditDialog(workspace, Dash, null, "F8", null))
        {
            foreach (string name in new[] { "mainKey", "trigger", "axis", "axisDirection", "condition", "outputMode", "recoveryMode" })
                Check(!Field<ComboBox>(editor, name).IsHandleCreated, name + " created a native window during editor construction.");
            editor.Show(); Application.DoEvents();
            var combo = Field<ComboBox>(editor, "mainKey");
            Check(combo.IsHandleCreated && combo.ItemHeight >= combo.Font.Height + 6, "Visible dropdown lost its scaled item height.");
        }
    }
    static void VirtualList(BindingWorkspace workspace)
    {
        using (var picker = new UnifiedActionChoiceDialog(workspace, "F8", null))
        {
            var list = Field<BindingFunctionList>(picker, "functions");
            int painted = 0; list.DrawItem += delegate { painted++; };
            picker.Show(); Application.DoEvents();
            Check(list.VirtualMode && list.Items.Count > 1000, "The full action catalog is not virtualized.");
            painted = 0; list.Refresh();
            Check(painted > 0 && painted < 100, "Painting the picker traversed off-screen action rows.");
            var keyboard = typeof(DataGridView).GetMethod("ProcessDataGridViewKey", Hidden);
            list.Focus(); list.SelectedIndex = 0;
            keyboard.Invoke(list, new object[] { new KeyEventArgs(Keys.Down) });
            Check(list.SelectedIndex == 1, "Down arrow did not navigate the action catalog.");
            keyboard.Invoke(list, new object[] { new KeyEventArgs(Keys.Shift | Keys.Down) });
            Check(list.SelectedItems.Count == 2, "Shift selection did not extend the selected actions.");
            keyboard.Invoke(list, new object[] { new KeyEventArgs(Keys.Control | Keys.End) });
            Check(list.SelectedIndex == list.Items.Count - 1 && list.Rows[list.SelectedIndex].Displayed,
                "End navigation did not reveal the last action.");
            keyboard.Invoke(list, new object[] { new KeyEventArgs(Keys.Control | Keys.Home) });
            Check(list.SelectedIndex == 0 && list.Rows[0].Displayed, "Home navigation did not reveal the first action.");
            Field<TextBox>(picker, "search").Text = "no-such-action-271828";
            Call(picker, "FlushSearch"); Application.DoEvents();
            Check(list.Items.Count == 0 && list.SelectedItem == null && list.SelectedItems.Count == 0,
                "Empty search retained a selected action.");
            Field<TextBox>(picker, "search").Text = ""; Call(picker, "FlushSearch"); Application.DoEvents();
            Check(list.Items.Count > 1000 && list.SelectedIndex == 0, "Clearing search did not restore the catalog selection.");
        }
    }
    static void History(MainForm form, KeyEnhancementConfiguration config)
    {
        var history = Field<ICollection>(form, "bindingHistory");
        Call(form, "RememberBindingEdit"); Call(form, "RememberBindingEdit");
        Check(history.Count == 1, "Unchanged edits created duplicate undo checkpoints.");
        Call(form, "DiscardUnchangedBindingEdit");
        Check(history.Count == 0, "An unchanged edit retained an undo checkpoint.");
        Call(form, "TryAction", new Action(delegate { }), false);
        Check(history.Count == 0, "A no-op action changed undo history.");
        bool hotkeys = config.RuntimeHotkeys;
        Call(form, "TryAction", new Action(delegate { config.RuntimeHotkeys = !hotkeys; }), false);
        Check(history.Count == 1, "A configuration edit lost its undo checkpoint.");
        Call(form, "RememberBindingEdit");
        typeof(MainForm).GetField("resourceModDraft", Hidden).SetValue(form, true);
        Call(form, "DiscardUnchangedBindingEdit");
        Check(history.Count == 2, "A resource change was mistaken for an unchanged edit.");
        Call(form, "UndoBindingEdit");
        Check(config.RuntimeHotkeys != hotkeys && Field<bool?>(form, "resourceModDraft") == null, "Undo lost the earlier configuration or resource state.");
        Call(form, "UndoBindingEdit");
        Check(config.RuntimeHotkeys == hotkeys && history.Count == 0, "Undo did not restore the original configuration.");
        Call(form, "RememberBindingEdit");
        typeof(MainForm).GetField("keyEnhancementUninstall", Hidden).SetValue(form, true);
        Call(form, "DiscardUnchangedBindingEdit");
        Check(history.Count == 1, "An uninstall change was mistaken for an unchanged edit.");
        Call(form, "UndoBindingEdit");
        Check(!Field<bool>(form, "keyEnhancementUninstall"), "Undo did not restore installation intent.");
        byte[] save = form.Session.ExportCurrentScheme(); Call(form, "RememberBindingEdit");
        form.Session.SetKeyboard("IA_Jump", 0, "J"); Call(form, "DiscardUnchangedBindingEdit");
        Check(history.Count == 1, "A native draft edit lost its undo checkpoint.");
        Call(form, "UndoBindingEdit");
        Check(save.SequenceEqual(form.Session.ExportCurrentScheme()), "Undo did not restore the native draft bytes.");
    }
    static void AcceptedHistory()
    {
        using (var form = new MainForm(new EditorPreferences(Path.Combine(output, "history-preferences.txt"))))
        {
            form.UiOffline(); var session = form.Session; byte[] original = session.ExportCurrentScheme();
            typeof(EditorSession).GetProperty("ActiveProfile").SetValue(session, session.SelectedProfile, null);
            typeof(EditorSession).GetProperty("SchemeError").SetValue(session, null, null);
            var config = new KeyEnhancementConfiguration { Enabled = true };
            typeof(MainForm).GetField("keyEnhancement", Hidden).SetValue(form, config);
            typeof(MainForm).GetField("keyEnhancementBaseline", Hidden).SetValue(form, config.Clone());
            foreach (string key in new[] { "K", "L" })
            {
                string next = key;
                Call(form, "TryAction", new Action(delegate { session.SetKeyboard("IA_Jump", 0, next); }), false);
            }
            int family = session.ControllerFamilies.First().Index;
            var candidate = BindingLivePlan.Create(session, config, family);
            Call(form, "AcceptLiveBindings", candidate, true, family);
            foreach (string expected in new[] { "K", "SpaceBar" })
            {
                Call(form, "UndoBindingEdit");
                var workspace = new BindingWorkspace(session, config, config.Clone(), false, -1);
                Check(workspace.Entries("IA_Jump").Where(item => item.Active).SelectMany(item => item.Keys).SequenceEqual(new[] { expected }),
                    "Accepted edits lost an earlier runtime undo checkpoint.");
                Check(!session.HasAnyDrafts && original.SequenceEqual(session.ExportCurrentScheme()), "Undo reintroduced an accepted native save draft.");
            }
        }
    }
    static void Flow(bool pad, int ruleCount)
    {
        var session = EditorSession.CreateOffline();
        var config = new KeyEnhancementConfiguration { Enabled = true };
        for (int i = 0; i < ruleCount; i++)
        {
            var rule = new KeyEnhancementRule { Keys = new List<string> { "F" + (i % 12 + 1) }, Trigger = "hold" };
            rule.Outputs.Add(new KeyEnhancementOutput { Kind = "ability", Tag = "Ability.Action.Hun.SpecialDash" });
            config.Rules.Add(rule);
        }
        var baseline = config.Clone();
        if (!pad && ruleCount == 0)
        {
            var workspace = new BindingWorkspace(session, config, baseline, false, -1);
            DeferredHandles(workspace); VirtualList(workspace);
        }
        using (var form = new MainForm(new EditorPreferences(Path.Combine(output, "preferences.txt"))))
        {
            typeof(MainForm).GetProperty("Session", Hidden).GetSetMethod(true).Invoke(form, new object[] { session });
            form.RenderSession();
            config.EnsureSchemes(session); baseline = config.Clone();
            typeof(MainForm).GetField("keyEnhancement", Hidden).SetValue(form, config);
            typeof(MainForm).GetField("keyEnhancementBaseline", Hidden).SetValue(form, baseline);
            form.RenderSession(); form.Show(); Application.DoEvents(); form.ShowGamepad(pad);
            if (!pad && ruleCount == 0) History(form, config);
            var view = Field<Control>(form, "keyBindings");
            string key = pad ? "Gamepad_DPad_Down" : "F8";
            view.GetType().GetField("selectedKey", Hidden).SetValue(view, key); form.RenderSession();
            var workspace = Field<BindingWorkspace>(form, "currentBindings");
            string prefix = (pad ? "controller" : "keyboard") + "/" + ruleCount;
            Measure(prefix + " add total", delegate {
                Dialog<UnifiedActionChoiceDialog>(prefix + " picker", delegate { Call(form, "AddFunctionToKey", key); }, delegate(UnifiedActionChoiceDialog picker) {
                    Measure(prefix + " select", delegate { Select(picker, Dragon); });
                    if (!pad && ruleCount == 80) Shot(picker, "picker");
                    Measure(prefix + " add commit", delegate { Button(picker, "addSelectedAction").PerformClick(); });
                });
            });
            Check(workspace.Entries(Dragon).Single().Keys.SequenceEqual(new[] { key }), "Quick addition lost its key.");
            Field<Button>(Row(view, Dragon), "Edit").PerformClick();
            Measure(prefix + " edit total", delegate {
                Dialog<UnifiedBindingEditDialog>(prefix + " editor", delegate { Field<Button>(Row(view, Dragon), "Settings").PerformClick(); }, delegate(UnifiedBindingEditDialog editor) {
                    Measure(prefix + " parameter edit", delegate { Field<NumericUpDown>(editor, "damageMultiplier").Value = 2; });
                    if (!pad && ruleCount == 80) Shot(editor, "editor");
                    Button(editor, "saveBinding").PerformClick();
                });
            });
            Check(workspace.Entries(Dragon).Single().DamageMultiplier == 2, "Editing lost the damage multiplier.");
            Measure(prefix + " rebind total", delegate {
                Dialog<UnifiedActionChoiceDialog>(prefix + " rebind", delegate { Field<Button>(Row(view, Dragon), "Rebind").PerformClick(); }, delegate(UnifiedActionChoiceDialog picker) {
                    Select(picker, Dash); Button(picker, "rebindSelectedAction").PerformClick();
                });
            });
            Check(!workspace.Entries(Dragon).Any() && workspace.Entries(Dash).Any(entry => entry.DamageMultiplier == 2 && entry.Keys.Contains(key)),
                "Rebinding lost the key or compatible parameters.");
            var row = Field<IList>(view, "actionRows").Cast<object>().Single(item => Field<BindingEntry>(item, "Entry").DamageMultiplier == 2);
            Measure(prefix + " unbind total", delegate { Field<Button>(row, "Operation").PerformClick(); form.Refresh(); });
            Check(!workspace.Entries(Dash).Any(entry => entry.DamageMultiplier == 2), "Unbinding retained the selected binding.");
            Call(form, "UndoBindingEdit"); form.RenderSession();
            Check(workspace.Entries(Dash).Any(entry => entry.DamageMultiplier == 2 && entry.Keys.Contains(key)), "Undo did not restore the unbound action.");
            if (!pad && ruleCount == 80) Shot(form, "key-view");
        }
    }
    [STAThread] static int Main(string[] args)
    {
        try
        {
            Application.EnableVisualStyles(); I18n.Current = "zh-Hans";
            output = Path.GetFullPath(args.FirstOrDefault() ?? "dist/binding-interaction-performance"); Directory.CreateDirectory(output);
            bool timingsOnly = args.Contains("--timings-only");
            if (timingsOnly) Flow(false, 80);
            else
            {
                AcceptedHistory();
                foreach (int rules in new[] { 0, 80 }) foreach (bool pad in new[] { false, true }) Flow(pad, rules);
            }
            Console.WriteLine("BindingInteractionPerformanceTests PASS " + checks); return 0;
        }
        catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
    }
}
