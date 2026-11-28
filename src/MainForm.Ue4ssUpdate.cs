using System;
using System.Drawing;
using System.IO;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace PBZKeyForge
{
    public partial class MainForm
    {
        async Task<bool> OfferBundledRuntimeUpdate()
        {
            var installation = keyEnhancementInstallation;
            var bundled = Ue4ssRelease.Bundled;
            var current = await Task.Run(() => installation.CurrentRuntimeRelease());
            string savedReminder = preferences.LoadUe4ssReminder();
            bool offer = bundled.IsNewerThan(current);
            if (!offer && savedReminder == null) return true;
            string reminder = await Task.Run(() => installation.RuntimeReminderKey(current, bundled));
            if (reminder == savedReminder) return true;
            if (savedReminder != null) preferences.SaveUe4ssReminder(null);
            if (!offer) return true;

            modalActive = true;
            try
            {
                using (var dialog = new Ue4ssUpdateDialog(current, bundled, true))
                {
                    var choice = dialog.ShowDialog(this);
                    if (choice == DialogResult.No)
                    {
                        if (dialog.SuppressReminder) preferences.SaveUe4ssReminder(reminder);
                        return true;
                    }
                    if (choice != DialogResult.OK) return false;
                    await Task.Run(() => installation.UpdateBundledRuntime());
                    return true;
                }
            }
            finally { EndModal(); }
        }

#if !NEXUS_RELEASE
        Func<Ue4ssRelease> ue4ssReleaseCheck = Ue4ssRelease.CheckLatest;

        async Task<bool> CheckRuntimeUpdate(bool explicitCheck)
        {
            if (keyEnhancementInstallation == null) return true;
            var installation = keyEnhancementInstallation;
            Ue4ssRelease latest = null;
            lblStatus.Text = I18n.Str("ue4ss.checking");
            try { latest = await Task.Run(() => ue4ssReleaseCheck()); }
            catch (Exception ex)
            {
                if (!explicitCheck)
                {
                    modalActive = true;
                    try
                    {
                        var result = EditorDialogs.Show(this, ex.Message + "\n\n" + I18n.Str("ue4ss.offline"),
                            I18n.Str("ue4ss.title"), MessageBoxButtons.YesNoCancel);
                        if (result == DialogResult.Yes) return true;
                        if (result != DialogResult.No) return false;
                    }
                    finally { EndModal(); }
                }
            }
            Ue4ssRelease current = await Task.Run(() => installation.CurrentRuntimeRelease());
            if (!explicitCheck && latest != null && !latest.IsNewerThan(current)) return true;
            modalActive = true;
            try
            {
                using (var dialog = new Ue4ssUpdateDialog(current, latest))
                {
                    if (dialog.ShowDialog(this) != DialogResult.OK) return true;
                    if (dialog.Manual) return await ImportLocalRuntime(installation);
                    string archive;
                    var progress = new Progress<string>(route => lblStatus.Text = I18n.Str("ue4ss.downloading", route));
                    try { archive = await Task.Run(() => latest.DownloadPackage(route => ((IProgress<string>)progress).Report(route))); }
                    catch (Exception ex)
                    {
                        EditorDialogs.Show(this, ex.Message, I18n.Str("ue4ss.title"), MessageBoxButtons.OK);
                        return false;
                    }
                    string backup = await Task.Run(() => installation.UpdateRuntime(archive, latest));
                    if (backup != null) EditorDialogs.Show(this, I18n.Str("ue4ss.updated", backup), I18n.Str("ue4ss.title"), MessageBoxButtons.OK);
                }
            }
            finally { EndModal(); }
            return true;
        }
#endif

        async Task<bool> ImportLocalRuntime(KeyEnhancementInstallation installation)
        {
            if (EditorSession.IsGameRunning) throw new InvalidOperationException(I18n.Str("mod.running"));
            using (var file = new OpenFileDialog { Title = I18n.Str("ue4ss.manual"), Filter = "UE4SS (*.zip)|*.zip", CheckFileExists = true })
            {
                if (file.ShowDialog(this) != DialogResult.OK) return false;
                string archive = file.FileName;
                string backup = await Task.Run(() => {
                    Ue4ssRelease release;
                    string cached = Ue4ssRelease.CacheLocal(archive, out release);
                    return installation.UpdateRuntime(cached, release);
                });
                if (backup != null) EditorDialogs.Show(this, I18n.Str("ue4ss.updated", backup), I18n.Str("ue4ss.title"), MessageBoxButtons.OK);
                return true;
            }
        }

        async void ManageRuntimeUpdate()
        {
            if (IsApplying || keyEnhancementInstallation == null) return;
            var disabled = new System.Collections.Generic.List<Control>();
            foreach (Control control in Controls) if (control != Caption && control.Enabled) { disabled.Add(control); control.Enabled = false; }
            IsApplying = true; gameTimer.Stop(); captionClose.Enabled = false;
            try
            {
#if NEXUS_RELEASE
                modalActive = true;
                var installation = keyEnhancementInstallation;
                var current = await Task.Run(() => installation.CurrentRuntimeRelease());
                using (var dialog = new Ue4ssUpdateDialog(current, null))
                    if (dialog.ShowDialog(this) == DialogResult.OK) await ImportLocalRuntime(installation);
#else
                await CheckRuntimeUpdate(true);
#endif
            }
            catch (Exception ex) { SetMessage("editor.failed", true, ex.Message); }
            finally
            {
#if NEXUS_RELEASE
                EndModal();
#endif
                IsApplying = false; captionClose.Enabled = true;
                foreach (Control control in disabled) control.Enabled = true;
                gameTimer.Start(); RefreshKeyEnhancement(true); RenderSession();
            }
        }
    }

    internal sealed class Ue4ssUpdateDialog : EditorWindow
    {
        readonly CheckBox suppressReminder;
        public bool Manual { get; private set; }
        public bool SuppressReminder { get { return suppressReminder != null && suppressReminder.Checked; } }

        public Ue4ssUpdateDialog(Ue4ssRelease current, Ue4ssRelease latest) : this(current, latest, false) { }

        public Ue4ssUpdateDialog(Ue4ssRelease current, Ue4ssRelease latest, bool bundledOffer)
        {
            UnifiedBindingUi.Form(this, I18n.Str("ue4ss.title"), new Size(730, 340), new Size(730, 340));
            AllowResize = false; MinimizeBox = false; MaximizeBox = false;
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(20), ColumnCount = 1, RowCount = bundledOffer ? 3 : 2 };
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            if (bundledOffer) root.RowStyles.Add(new RowStyle(SizeType.Absolute, 36));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 55));
            string currentVersion = current == null ? I18n.Str(bundledOffer ? "ue4ss.unidentified" : "ue4ss.unknown") : current.Provider + " " + current.Version;
#if NEXUS_RELEASE
            string message = I18n.Str("ue4ss.localoffer", currentVersion);
#else
            string message = I18n.Str("ue4ss.offer", currentVersion, latest == null ? I18n.Str("ue4ss.unknown") : "KintaroModding " + latest.Version);
#endif
            if (bundledOffer) message = I18n.Str("ue4ss.bundledoffer", currentVersion, latest.Version);
            var label = UnifiedBindingUi.Label(message);
            label.Dock = DockStyle.Fill; label.AutoEllipsis = false; root.Controls.Add(label, 0, 0);
            var buttons = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft, WrapContents = false };
            if (bundledOffer)
            {
                suppressReminder = new EditorCheckBox { Name = "suppressReminder", Dock = DockStyle.Fill,
                    Text = I18n.Str("ue4ss.reminder.suppress") };
                root.Controls.Add(suppressReminder, 0, 1);
                var install = UnifiedBindingUi.Button(I18n.Str("ue4ss.bundledinstall"), "installBundledRuntime");
                install.DialogResult = DialogResult.OK;
                var keep = UnifiedBindingUi.Button(I18n.Str("ue4ss.modonly"), "updateModOnly");
                keep.DialogResult = DialogResult.No;
                var cancel = UnifiedBindingUi.Button(I18n.Str("editor.cancel"), "cancelRuntimeUpdate");
                cancel.DialogResult = DialogResult.Cancel;
                buttons.Controls.Add(install);
                buttons.Controls.Add(keep);
                buttons.Controls.Add(cancel);
                root.Controls.Add(buttons, 0, 2);
                CancelButton = cancel;
                Controls.Add(root);
                ActiveControl = keep;
                return;
            }
            var skip = UnifiedBindingUi.Button(I18n.Str("ue4ss.skip"), "skipUpdate"); skip.DialogResult = DialogResult.Cancel;
            skip.Width = 155;
            buttons.Controls.Add(skip);
            var manual = UnifiedBindingUi.Button(I18n.Str("ue4ss.manual"), "manualUpdate"); manual.Click += delegate { Manual = true; DialogResult = DialogResult.OK; };
            var browser = UnifiedBindingUi.Button(I18n.Str("ue4ss.website"), "releaseWebsite");
            browser.Click += delegate { ProjectLinks.Open(latest == null ? ProjectLinks.Ue4ss + "/releases" : latest.Source); };
#if !NEXUS_RELEASE
            var automatic = UnifiedBindingUi.Button(I18n.Str("ue4ss.automatic"), "downloadUpdate"); automatic.DialogResult = DialogResult.OK; automatic.Enabled = latest != null;
            automatic.Width = 155;
            buttons.Controls.Add(automatic);
#endif
            foreach (Button button in new[] { manual, browser }) { button.Width = 155; buttons.Controls.Add(button); }
            root.Controls.Add(buttons, 0, 1); Controls.Add(root); CancelButton = skip;
        }
    }
}
