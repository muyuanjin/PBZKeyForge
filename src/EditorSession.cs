using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

namespace PBZKeyForge
{
    public sealed class EditorConflict
    {
        public string Id, ProfileId, Action, LocalValue, DiskValue;
        public int SlotIndex, FamilyIndex;
        public bool IsGamepad;
    }

    public sealed class EditorApplyResult
    {
        public bool BindingsSaved, ActivationSaved, Success;
        public string Error, InputBackup, ActivationBackup;
        public bool PartialSuccess { get { return !Success && (BindingsSaved || ActivationSaved); } }
    }

    /// <summary>Owns disk snapshots, binding drafts and transactional application scope.</summary>
    public sealed partial class EditorSession
    {
        sealed class Cell
        {
            public string Id, Profile, Action, Key, DefaultKey, Slot, Family, FamilyName;
            public int SlotIndex, FamilyIndex;
            public bool IsGamepad, VirtualBinding;
            public BlobRecord Record;
            public BlobEntry Entry;
            public Node Keys;
            public List<Node> Item;
        }

        sealed class Draft
        {
            public Dictionary<string, string> Edits = new Dictionary<string, string>();
            public Dictionary<string, EditorConflict> Conflicts = new Dictionary<string, EditorConflict>();
            public HashSet<string> PresetOverrideEdits = new HashSet<string>();
            public Draft Copy()
            {
                var copy = new Draft();
                foreach (var pair in Edits) copy.Edits.Add(pair.Key, pair.Value);
                foreach (var pair in Conflicts) copy.Conflicts.Add(pair.Key, CopyConflict(pair.Value));
                copy.PresetOverrideEdits.UnionWith(PresetOverrideEdits);
                return copy;
            }
        }

        bool allowSchemeDiscovery = true, selectDiscoveredProfile;
        internal SchemeDiscoveryRequiredException SchemeDiscoveryRequest { get; private set; }
        internal bool SchemeDiscoveryRequired { get { return SchemeDiscoveryRequest != null; } }
        byte[] diskBytes;
        SaveFile disk;
        Dictionary<string, Cell> cells;
        // Addresses survive missing overrides and provide metadata for pending additions.
        readonly Dictionary<string, Cell> addresses = new Dictionary<string, Cell>();
        readonly Dictionary<string, int> familyIndices = new Dictionary<string, int>();
        Draft draft = new Draft(), previewCheckpoint, resetCheckpoint;
        readonly HashSet<string> resetExcluded = new HashSet<string>();
        string previewProfile;
        string resetActivationProfile;
        bool resetActivation;
        public InputDefaultSet Defaults { get { return disk.Defaults; } }
        public string InputPath { get; private set; }
        public bool IsOffline { get { return InputPath == null; } }
        public string SelectedProfile { get; private set; }
        public string ActiveProfile { get; private set; }
        public string SchemeError { get; private set; }
        public string PresetId { get; private set; }
        public PresetApplyMode PresetMode { get; private set; }
        public bool ActivationPending { get; private set; }
        public bool IsResetPending { get { return resetCheckpoint != null; } }
        public string[] Profiles { get { return disk.Records.Select(r => r.ProfileId).ToArray(); } }
        public bool HasChanges { get { return ScopeChangeCount > 0 || ActivationPending || IsResetPending; } }
        public bool HasAnyDrafts { get { return draft.Edits.Count > 0 || ActivationPending || IsResetPending; } }
        public int KeyboardChangeCount { get { return draft.Edits.Keys.Count(id => !Address(id).IsGamepad && Address(id).Profile == SelectedProfile); } }
        public int GamepadChangeCount { get { return draft.Edits.Keys.Count(id => Address(id).IsGamepad && Address(id).Profile == SelectedProfile); } }
        public int ScopeChangeCount { get { return draft.Edits.Keys.Count(InScope); } }
        public EditorConflict[] Conflicts { get { return draft.Conflicts.Values.Where(c => InScope(c.Id)).Select(CopyConflict).ToArray(); } }

        // Standalone source-level integration tests inject a race at the last safe boundary.
        internal Action BeforeInputReplace = null;
        internal Action BeforeActivation = null;

        public static bool IsGameRunning
        {
            get
            {
                var processes = Process.GetProcessesByName("PBZ");
                try { return processes.Length > 0; }
                finally { foreach (var process in processes) process.Dispose(); }
            }
        }

        EditorSession() { }

        public static EditorSession CreateOffline()
        {
            var session = new EditorSession();
            session.disk = ControllerProfiles.FactorySave();
            session.diskBytes = session.disk.ToBytes();
            session.cells = session.Extract(session.disk);
            session.Remember(session.cells);
            session.SelectedProfile = session.Profiles.First();
            return session;
        }

        public static EditorSession ImportOffline(byte[] bytes, InputDefaultSet defaults, string profile)
        {
            var session = new EditorSession();
            session.disk = SaveFile.FromBytes(bytes, defaults);
            session.diskBytes = (byte[])bytes.Clone();
            session.cells = session.Extract(session.disk); session.Remember(session.cells);
            session.SelectedProfile = session.Profiles.Contains(profile) ? profile : session.disk.ActiveProfile;
            if (!session.Profiles.Contains(session.SelectedProfile)) throw new InvalidDataException("The input save has no selected scheme.");
            return session;
        }

        public static EditorSession Open(string inputPath)
        { return Open(inputPath, true); }

        internal static EditorSession Open(string inputPath, bool allowDiscovery)
        {
            var session = new EditorSession { InputPath = Path.GetFullPath(inputPath), allowSchemeDiscovery = allowDiscovery };
            session.diskBytes = File.ReadAllBytes(session.InputPath);
            session.disk = SaveFile.FromBytes(session.diskBytes, GameSchemeSettings.InputDefaultsForSave(session.InputPath));
            session.cells = session.Extract(session.disk);
            session.Remember(session.cells);
            session.ReadScheme();
            session.selectDiscoveredProfile = session.SchemeDiscoveryRequired;
            session.SelectedProfile = session.disk.RecordFor(session.ActiveProfile) != null ? session.ActiveProfile : session.disk.ActiveProfile;
            if (session.disk.RecordFor(session.SelectedProfile) == null)
                session.SelectedProfile = session.Profiles.FirstOrDefault();
            if (session.SelectedProfile == null) throw new InvalidDataException("The input save has no keyboard schemes.");
            return session;
        }

        void ReadScheme()
        {
            SchemeDiscoveryRequest = null;
            if (IsOffline) { ActiveProfile = null; SchemeError = null; ActivationPending = false; return; }
            try { ActiveProfile = GameSchemeSettings.LoadForInputSave(InputPath, allowSchemeDiscovery).ProfileId; SchemeError = null; }
            catch (SchemeDiscoveryRequiredException ex) { ActiveProfile = null; SchemeError = ex.Message; SchemeDiscoveryRequest = ex; }
            catch (Exception ex) { ActiveProfile = null; SchemeError = ex.Message; }
            if (ActiveProfile == SelectedProfile) ActivationPending = false;
        }

        public void SwitchProfile(string profile)
        {
            if (disk.RecordFor(profile) == null) throw new ArgumentException("Unknown keyboard scheme.", "profile");
            selectDiscoveredProfile = false;
            EndPreview();
            Refresh();
            SelectedProfile = profile;
            ActivationPending = false;
        }

        public void Refresh()
        { RefreshIfChanged(); }

        internal bool RefreshIfChanged()
        {
            if (IsOffline) return false;
            string previousProfile = ActiveProfile, previousError = SchemeError;
            bool discoveryRequired = SchemeDiscoveryRequired;
            InputDefaultSet incomingDefaults = GameSchemeSettings.InputDefaultsForSave(InputPath);
            bool defaultsChanged = incomingDefaults != Defaults;
            var pendingIds = draft.Edits.Keys.Concat(previewCheckpoint == null ? Enumerable.Empty<string>() : previewCheckpoint.Edits.Keys)
                .Concat(resetCheckpoint == null ? Enumerable.Empty<string>() : resetCheckpoint.Edits.Keys);
            if (defaultsChanged && pendingIds.Any(id => incomingDefaults.IsMirroredSlot(Address(id).Action,
                Address(id).IsGamepad ? InputDefaults.RawSlot(Address(id).Slot) : int.Parse(Address(id).Slot))))
                throw new IOException(I18n.Str("editor.inputruleschanged"));
            byte[] latest = File.ReadAllBytes(InputPath);
            bool changed = defaultsChanged || !Same(latest, diskBytes);
            if (changed)
            {
                SaveFile incoming = SaveFile.FromBytes(latest, incomingDefaults);
                var incomingCells = Extract(incoming);
                Remember(incomingCells);
                Merge(draft, cells, incomingCells);
                if (previewCheckpoint != null) Merge(previewCheckpoint, cells, incomingCells);
                if (resetCheckpoint != null) Merge(resetCheckpoint, cells, incomingCells);
                disk = incoming;
                diskBytes = latest;
                cells = incomingCells;
                // A global reset also owns overrides that arrived after it was staged.
                if (IsResetPending)
                    foreach (var cell in cells.Values)
                        if (!IsDependentCell(cell) && !draft.Edits.ContainsKey(cell.Id) && !resetExcluded.Contains(cell.Id) && cell.Key != ResetValue(cell))
                        {
                            draft.Edits[cell.Id] = ResetValue(cell);
                            draft.Conflicts[cell.Id] = Conflict(cell, ResetValue(cell), cell.Key);
                        }
            }
            ReadScheme();
            return changed || ActiveProfile != previousProfile || SchemeError != previousError || SchemeDiscoveryRequired != discoveryRequired;
        }

        internal void RefreshSchemeAfterDiscovery(Exception failure)
        {
            Refresh();
            if (SchemeDiscoveryRequired && failure != null) SchemeError = failure.Message;
            if (ActiveProfile != null && selectDiscoveredProfile)
            {
                if (!HasAnyDrafts && disk.RecordFor(ActiveProfile) != null) SelectedProfile = ActiveProfile;
                selectDiscoveredProfile = false;
            }
        }

        static string Value(Dictionary<string, Cell> map, string id)
        {
            Cell cell;
            return map.TryGetValue(id, out cell) ? cell.Key : null;
        }

        void Merge(Draft state, Dictionary<string, Cell> oldCells, Dictionary<string, Cell> incoming)
        {
            foreach (string id in state.Edits.Keys.ToArray())
            {
                string local = state.Edits[id], old = Value(oldCells, id), next = Value(incoming, id);
                if (local == next)
                {
                    state.Edits.Remove(id);
                    state.Conflicts.Remove(id);
                    state.PresetOverrideEdits.Remove(id);
                }
                else if (state.Conflicts.ContainsKey(id) || old != next)
                    state.Conflicts[id] = Conflict(Address(id), local, next);
            }
        }

        void Remember(Dictionary<string, Cell> map)
        {
            foreach (var pair in map) addresses[pair.Key] = pair.Value;
        }

        Cell Address(string id) { return addresses[id]; }
        bool InScope(string id) { return IsResetPending || Address(id).Profile == SelectedProfile; }
        string Current(Cell cell)
        {
            string value;
            return draft.Edits.TryGetValue(cell.Id, out value) ? value : Value(cells, cell.Id);
        }

        public string GetKeyboard(string action, int slotIndex)
        {
            CheckSlot(slotIndex);
            return HasKeyboardSlot(action, slotIndex) ? Current(KeyboardAddress(action, slotIndex)) : null;
        }

        public string GetGamepad(string action, int slotIndex)
        {
            CheckSlot(slotIndex);
            Cell cell = PadAddresses(action, slotIndex, false).FirstOrDefault();
            return cell == null ? null : Current(cell);
        }

        public string GetGamepadDefault(string action, int slotIndex)
        {
            Cell cell = PadAddresses(action, slotIndex, false).FirstOrDefault();
            int rawSlot = GetGamepadRawSlot(action, slotIndex);
            return rawSlot < 0 ? null : Defaults.ForRawSlot(action, true, rawSlot);
        }

        public string GetGamepadDefault(string action, int slotIndex, int familyIndex)
        {
            CheckSlot(slotIndex);
            Cell owner = cells.Values.FirstOrDefault(c => c.IsGamepad && c.Profile == SelectedProfile && c.FamilyIndex == familyIndex);
            if (owner == null) return null;
            int[] slots = PadRawSlots(SelectedProfile, owner.Family, action);
            if (slotIndex >= slots.Length) return null;
            return Defaults.ForRawSlot(action, true, slots[slotIndex]);
        }

        public bool IsGamepadDefault(string action, int slotIndex)
        {
            CheckSlot(slotIndex);
            return PadAddresses(action, slotIndex, false).All(cell => Current(cell) == cell.DefaultKey);
        }

        public bool GamepadValuesDiffer(string action, int slotIndex)
        {
            return PadAddresses(action, slotIndex, false).Select(Current).Distinct().Skip(1).Any();
        }

        public bool HasKeyboardDraft(string profile)
        {
            return draft.Edits.Keys.Any(id => !Address(id).IsGamepad && Address(id).Profile == profile);
        }

        public bool HasGamepadDraft(string profile)
        { return draft.Edits.Keys.Any(id => Address(id).IsGamepad && Address(id).Profile == profile); }

        public bool HasProfileDraft(string profile)
        { return draft.Edits.Keys.Any(id => Address(id).Profile == profile); }

        public bool IsKeyboardChanged(string action, int slotIndex)
        {
            return draft.Edits.Keys.Any(id => !Address(id).IsGamepad && Address(id).Profile == SelectedProfile && Address(id).Action == action && Address(id).SlotIndex == slotIndex);
        }

        public bool IsGamepadChanged(string action, int slotIndex)
        {
            return draft.Edits.Keys.Any(id => Address(id).IsGamepad && Address(id).Profile == SelectedProfile && Address(id).Action == action && Address(id).SlotIndex == slotIndex);
        }

        static void CheckSlot(int slotIndex)
        {
            if (slotIndex < 0 || slotIndex > 2) throw new ArgumentOutOfRangeException("slotIndex");
        }

        Cell KeyboardAddress(string action, int slotIndex)
        {
            int[] slots = KeyboardRawSlots(SelectedProfile, action);
            if (slotIndex >= slots.Length) throw new InvalidOperationException(I18n.Str("preset.capacity", I18n.Str("tab.kb")));
            string slot = slots[slotIndex].ToString();
            string id = KeyboardId(SelectedProfile, action, slot, 0);
            Cell cell;
            if (!addresses.TryGetValue(id, out cell))
            {
                cell = new Cell { Id = id, Profile = SelectedProfile, Action = action, Slot = slot, SlotIndex = slotIndex, FamilyIndex = -1,
                    DefaultKey = Defaults.ForRawSlot(action, false, int.Parse(slot)) };
                addresses[id] = cell;
            }
            return cell;
        }

        IEnumerable<Cell> PadAddresses(string action, int slotIndex, bool create)
        {
            var result = new List<Cell>();
            foreach (var group in cells.Values.Where(c => c.IsGamepad && c.Family != null && c.Profile == SelectedProfile).GroupBy(c => c.Family))
            {
                Cell template = group.FirstOrDefault(c => c.Action == action) ?? group.First();
                int[] slots = PadRawSlots(SelectedProfile, group.Key, action);
                if (slotIndex >= slots.Length) continue;
                string slot = InputDefaults.SlotName(slots[slotIndex]);
                string defaultKey = Defaults.ForRawSlot(action, true, slots[slotIndex]);
                Cell cell = addresses.Values.FirstOrDefault(candidate => candidate.Family == group.Key && candidate.Action == action && candidate.Slot == slot && candidate.DefaultKey == defaultKey);
                if (cell == null)
                {
                    if (!create) continue;
                    int ordinal = addresses.Values.Count(candidate => candidate.Family == group.Key && candidate.Action == action && candidate.Slot == slot);
                    string id = PadId(group.Key, action, slot, ordinal);
                    cell = new Cell { Id = id, Profile = SelectedProfile, IsGamepad = true, Action = action, Slot = slot, SlotIndex = slotIndex, FamilyIndex = template.FamilyIndex,
                        Family = group.Key, FamilyName = template.FamilyName, VirtualBinding = true,
                        DefaultKey = defaultKey, Keys = template.Keys, Item = template.Item };
                    addresses[id] = cell;
                }
                result.Add(cell);
            }
            return result;
        }

        int[] KeyboardRawSlots(string profile, string action)
        {
            return Defaults.Slots(action, false,
                cells.Values.Where(cell => cell.Profile == profile && cell.Action == action && !cell.IsGamepad).Select(cell => int.Parse(cell.Slot)),
                cells.Values.Where(cell => cell.Profile == profile && cell.Action == action && cell.IsGamepad).Select(cell => InputDefaults.RawSlot(cell.Slot)));
        }

        int[] PadRawSlots(string profile, string family, string action)
        { return Defaults.RegisteredSlots(action, true); }

        public bool HasKeyboardSlot(string action, int slotIndex)
        { CheckSlot(slotIndex); return slotIndex < KeyboardRawSlots(SelectedProfile, action).Length; }

        public bool HasGamepadSlot(string action, int slotIndex)
        { return GetGamepadRawSlot(action, slotIndex) >= 0; }

        public bool HasGamepadSlot(string action, int slotIndex, int familyIndex)
        {
            CheckSlot(slotIndex);
            Cell owner = cells.Values.FirstOrDefault(cell => cell.IsGamepad && cell.Profile == SelectedProfile && cell.FamilyIndex == familyIndex);
            return owner != null && slotIndex < PadRawSlots(SelectedProfile, owner.Family, action).Length;
        }

        public int GetKeyboardRawSlot(string action, int slotIndex)
        { CheckSlot(slotIndex); int[] slots = KeyboardRawSlots(SelectedProfile, action); return slotIndex < slots.Length ? slots[slotIndex] : -1; }

        public int GetGamepadRawSlot(string action, int slotIndex)
        {
            CheckSlot(slotIndex);
            Cell template = cells.Values.FirstOrDefault(cell => cell.Profile == SelectedProfile && cell.Action == action && cell.IsGamepad && cell.Family != null);
            int[] slots = template == null ? Defaults.RegisteredSlots(action, true) : PadRawSlots(SelectedProfile, template.Family, action);
            return slotIndex < slots.Length ? slots[slotIndex] : -1;
        }

        public string GetKeyboardDefault(string action, int slotIndex)
        { CheckSlot(slotIndex); return HasKeyboardSlot(action, slotIndex) ? KeyboardAddress(action, slotIndex).DefaultKey : null; }

        void EnsureEditable()
        {
            if (IsResetPending) throw new InvalidOperationException("Apply or undo the pending global reset first.");
        }

        public void SetKeyboard(string action, int slotIndex, string key)
        {
            EnsureEditable(); CheckSlot(slotIndex);
            if (!HasKeyboardSlot(action, slotIndex)) throw new InvalidOperationException(I18n.Str("preset.capacity", I18n.Str("tab.kb")));
            EndPreview();
            Cell primary = KeyboardAddress(action, slotIndex);
            var targets = cells.Values.Where(c => !c.IsGamepad && c.Profile == SelectedProfile && c.Action == action && c.Slot == primary.Slot).ToArray();
            if (targets.Length == 0) targets = new[] { primary };
            foreach (Cell cell in targets) Edit(cell, Normalize(key));
        }

        public void SetGamepad(string action, int slotIndex, string key)
        {
            EnsureEditable(); CheckSlot(slotIndex);
            if (!HasGamepadSlot(action, slotIndex)) throw new InvalidOperationException(I18n.Str("preset.capacity", I18n.Str("tab.pad")));
            EndPreview();
            foreach (Cell cell in PadAddresses(action, slotIndex, key != null))
                Edit(cell, string.IsNullOrWhiteSpace(key) ? (cell.DefaultKey ?? Current(cell)) : key.Trim());
        }

        static string Normalize(string key) { return string.IsNullOrWhiteSpace(key) ? null : key.Trim(); }

        public EditorSession PreviewPreset(string id)
        {
            Preset preset = Presets.ById(id);
            if (preset == null) throw new ArgumentException("Unknown quick configuration.", "id");
            return PreviewPreset(preset);
        }

        public EditorSession PreviewPreset(Preset preset)
        {
            var baseline = SaveFile.FromBytes(diskBytes, Defaults);
            Presets.Apply(baseline, Presets.ById("vanilla_current"), baseline.RecordFor(SelectedProfile));
            byte[] baselineBytes = baseline.ToBytes();
            SaveFile planned = SaveFile.FromBytes(baselineBytes, Defaults);
            if (preset.IsUser) Presets.Apply(planned, preset, planned.RecordFor(SelectedProfile), PresetApplyMode.Replace);
            else Presets.Apply(planned, preset, planned.RecordFor(SelectedProfile));
            var snapshot = new EditorSession { disk = baseline, diskBytes = baselineBytes, cells = Extract(baseline),
                SelectedProfile = SelectedProfile, ActiveProfile = ActiveProfile };
            foreach (var pair in familyIndices) snapshot.familyIndices[pair.Key] = pair.Value;
            snapshot.Remember(snapshot.cells);
            var result = Extract(planned);
            snapshot.Remember(result);
            foreach (string bindingId in snapshot.cells.Keys.Union(result.Keys))
                if (Value(snapshot.cells, bindingId) != Value(result, bindingId)) snapshot.draft.Edits[bindingId] = Value(result, bindingId);
            return snapshot;
        }

        void Edit(Cell cell, string key)
        {
            draft.PresetOverrideEdits.Remove(cell.Id);
            if (key == Value(cells, cell.Id)) draft.Edits.Remove(cell.Id);
            else draft.Edits[cell.Id] = key;
            // Editing a conflicted cell explicitly chooses its new local value.
            draft.Conflicts.Remove(cell.Id);
        }

        public void SetActivation(bool enabled)
        {
            EnsureEditable();
            if (enabled && ActiveProfile == null) throw new InvalidOperationException("The game scheme selector is unavailable.");
            ActivationPending = enabled && SelectedProfile != ActiveProfile;
        }

        internal bool HasPresetPreview { get { return previewCheckpoint != null && previewProfile == SelectedProfile; } }

        internal void EndPreview()
        {
            previewCheckpoint = null;
            previewProfile = null;
            PresetId = null;
        }

        public void SelectPreset(string id)
        { SelectPreset(id, PresetApplyMode.Replace); }

        public void SelectPreset(string id, PresetApplyMode mode)
        {
            EnsureEditable();
            if (id == null)
            {
                if (previewCheckpoint != null) draft = previewCheckpoint.Copy();
                EndPreview();
                return;
            }
            Preset preset = Presets.ById(id);
            if (preset == null) throw new ArgumentException("Unknown quick configuration.", "id");
            StagePreset(preset, mode);
        }

        public void StagePreset(Preset preset, PresetApplyMode mode, Action<string, string, string> addOverflow = null)
        {
            EnsureEditable();
            if (preset.Vanilla) throw new InvalidOperationException("Use ResetAll for the global default reset.");
            // The CLI and editor use the same save transformation. Materialize it on
            // an isolated checkpoint so failed planning cannot alter drafts/conflicts.
            Draft checkpoint = previewCheckpoint != null && previewProfile == SelectedProfile ? previewCheckpoint : draft;
            SaveFile planned = SaveFile.FromBytes(diskBytes, Defaults);
            ApplyEdits(planned, checkpoint.Edits.ToArray());
            var before = Extract(planned);
            Presets.Apply(planned, preset, planned.RecordFor(SelectedProfile), mode, addOverflow);
            var after = Extract(planned);
            Remember(after);
            if (previewCheckpoint == null || previewProfile != SelectedProfile)
            {
                previewCheckpoint = checkpoint;
                previewProfile = SelectedProfile;
            }
            draft = checkpoint.Copy();
            foreach (var group in before.Keys.Union(after.Keys).Where(bindingId => Value(before, bindingId) != Value(after, bindingId))
                .GroupBy(bindingId => new { Address(bindingId).Profile, Address(bindingId).Action, Address(bindingId).IsGamepad, Address(bindingId).FamilyIndex }))
            {
                var owner = Address(group.First());
                if (Defaults.HasAction(owner.Action))
                {
                    string[] result = EffectiveKeys(after, owner);
                    if (SameKeys(EffectiveKeys(before, owner), result)) continue;
                    if (SameKeys(EffectiveKeys(cells, owner), result))
                    {
                        foreach (string edit in draft.Edits.Keys.Where(bindingId => SameBindingGroup(Address(bindingId), owner)).ToArray())
                        { draft.Edits.Remove(edit); draft.Conflicts.Remove(edit); draft.PresetOverrideEdits.Remove(edit); }
                        continue;
                    }
                }
                foreach (string changed in group) Edit(Address(changed), Value(after, changed));
            }
            PresetId = preset.Id;
            PresetMode = mode;
        }

        public void CheckPreset(Preset preset, PresetApplyMode mode, Action<string, string, string> addOverflow = null)
        {
            EnsureEditable();
            var checkpoint = previewCheckpoint != null && previewProfile == SelectedProfile ? previewCheckpoint : draft;
            var planned = SaveFile.FromBytes(diskBytes, Defaults);
            ApplyEdits(planned, checkpoint.Edits.ToArray());
            Presets.Apply(planned, preset, planned.RecordFor(SelectedProfile), mode, addOverflow);
        }

        static bool SameBindingGroup(Cell cell, Cell owner)
        { return cell.Profile == owner.Profile && cell.Action == owner.Action && cell.IsGamepad == owner.IsGamepad && cell.FamilyIndex == owner.FamilyIndex; }

        static bool SameKeys(string[] before, string[] after)
        { return !before.Except(after).Any() && !after.Except(before).Any(); }

        string[] EffectiveKeys(Dictionary<string, Cell> snapshot, Cell owner)
        {
            var bindings = snapshot.Values.Where(cell => SameBindingGroup(cell, owner));
            if (owner.IsGamepad)
                bindings = bindings.Where(cell => cell.Keys != null && Defaults.RegisteredSlots(owner.Action, true).Contains(InputDefaults.RawSlot(cell.Slot))
                    && cell.DefaultKey == Defaults.ForRawSlot(owner.Action, true, InputDefaults.RawSlot(cell.Slot)));
            return Defaults.ResolveKeys(owner.Action, owner.IsGamepad, bindings.Select(cell =>
                new KeyValuePair<int, string>(cell.IsGamepad ? InputDefaults.RawSlot(cell.Slot) : int.Parse(cell.Slot), cell.Key)));
        }

        public byte[] ExportCurrentScheme()
        {
            Refresh();
            if (Conflicts.Length > 0) throw new InvalidOperationException(I18n.Str("editor.conflictinfo"));
            var output = SaveFile.FromBytes(diskBytes, Defaults);
            ApplyEdits(output, draft.Edits.Where(edit => InScope(edit.Key)).ToArray());
            return output.ToBytes();
        }

        public void ExportCurrentScheme(string path)
        {
            string target = Path.GetFullPath(path);
            if (string.Equals(target, InputPath, StringComparison.OrdinalIgnoreCase)
                || string.Equals(Path.GetFileName(target), "EnhancedInputUserSettings.sav", StringComparison.OrdinalIgnoreCase)
                    && File.Exists(Path.Combine(Path.GetDirectoryName(target), "PBZSharedSetting.sav")))
                throw new InvalidOperationException(I18n.Str("preset.exportotherpath"));
            File.WriteAllBytes(target, ExportCurrentScheme());
        }

        public void ResetAll()
        {
            EnsureEditable();
            Refresh();
            EndPreview();
            var resetDraft = new Draft();
            foreach (Cell cell in cells.Values.Where(cell => !IsDependentCell(cell)))
            {
                string key = ResetValue(cell);
                if (key != cell.Key) resetDraft.Edits[cell.Id] = key;
            }
            if (IsOffline)
            {
                var output = SaveFile.FromBytes(diskBytes, Defaults);
                ApplyEdits(output, resetDraft.Edits.ToArray());
                diskBytes = output.ToBytes();
                disk = SaveFile.FromBytes(diskBytes, Defaults);
                cells = Extract(disk);
                Remember(cells);
                draft = new Draft();
                ActivationPending = false;
                return;
            }
            resetCheckpoint = draft.Copy();
            resetExcluded.Clear();
            resetActivation = ActivationPending;
            resetActivationProfile = SelectedProfile;
            ActivationPending = false;
            draft = resetDraft;
        }

        bool IsDependentCell(Cell cell)
        { return Defaults.IsMirroredSlot(cell.Action, cell.IsGamepad ? InputDefaults.RawSlot(cell.Slot) : int.Parse(cell.Slot)); }

        static string ResetValue(Cell cell) { return cell.Entry != null || !cell.IsGamepad ? null : (cell.DefaultKey ?? cell.Key); }

        public void Undo()
        {
            Refresh();
            EndPreview();
            if (IsResetPending)
            {
                draft = resetCheckpoint;
                resetCheckpoint = null;
                resetExcluded.Clear();
                ActivationPending = resetActivation && SelectedProfile == resetActivationProfile && SelectedProfile != ActiveProfile;
            }
            else
            {
                foreach (string id in draft.Edits.Keys.Where(InScope).ToArray())
                { draft.Edits.Remove(id); draft.Conflicts.Remove(id); draft.PresetOverrideEdits.Remove(id); }
                ActivationPending = false;
            }
        }

        public void ResolveConflict(string id, bool keepLocal)
        {
            EditorConflict conflict;
            if (!draft.Conflicts.TryGetValue(id, out conflict)) return;
            if (!keepLocal)
            {
                draft.Edits.Remove(id); draft.PresetOverrideEdits.Remove(id);
                if (IsResetPending) resetExcluded.Add(id);
            }
            draft.Conflicts.Remove(id);
            if (previewCheckpoint != null && previewCheckpoint.Conflicts.ContainsKey(id))
            {
                if (!keepLocal) { previewCheckpoint.Edits.Remove(id); previewCheckpoint.PresetOverrideEdits.Remove(id); }
                previewCheckpoint.Conflicts.Remove(id);
            }
        }

        public EditorApplyResult Apply()
        {
            var result = new EditorApplyResult();
            try
            {
                if (IsOffline) throw new InvalidOperationException(I18n.Str("preset.exportfile"));
                if (IsGameRunning) throw new IOException("Close Phantom Blade Zero before applying changes.");
                Refresh();
                if (Conflicts.Length > 0) throw new IOException("Resolve binding conflicts before applying changes.");
                string targetProfile = SelectedProfile;
                // Validate the selector before writing bindings, so a known failure cannot cause partial success.
                GameSchemeSettings selector = ActivationPending ? GameSchemeSettings.LoadForInputSave(InputPath) : null;
                if (selector != null) GameSchemeSettings.ValueFor(targetProfile);
                var edits = draft.Edits.Where(p => InScope(p.Key)).ToArray();
                if (edits.Length > 0)
                {
                    SaveFile output = SaveFile.FromBytes(diskBytes, Defaults);
                    ApplyEdits(output, edits);
                    byte[] encoded = output.ToBytes();
                    // Serialization must be stable before it may replace the live save.
                    if (!Same(encoded, SaveFile.FromBytes(encoded, Defaults).ToBytes()))
                        throw new InvalidDataException("Input settings verification failed.");
                    result.InputBackup = WriteInput(encoded);
                    result.BindingsSaved = true;
                    foreach (var edit in edits) { draft.Edits.Remove(edit.Key); draft.Conflicts.Remove(edit.Key); draft.PresetOverrideEdits.Remove(edit.Key); }
                    resetCheckpoint = null;
                    resetExcluded.Clear();
                    EndPreview();
                    // Fold other schemes' drafts over the newly committed snapshot.
                    Refresh();
                }
                else if (IsResetPending)
                {
                    resetCheckpoint = null;
                    resetExcluded.Clear();
                    EndPreview();
                }
                if (selector != null && ActivationPending)
                {
                    if (BeforeActivation != null) BeforeActivation();
                    result.ActivationBackup = selector.Activate(targetProfile);
                    result.ActivationSaved = true;
                    ActivationPending = false;
                    ReadScheme();
                }
                EndPreview();
                result.Success = true;
            }
            catch (Exception ex) { result.Error = ex.Message; }
            return result;
        }

        string WriteInput(byte[] encoded)
        {
            string temp = InputPath + ".pbzforge-" + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                File.WriteAllBytes(temp, encoded);
                if (!Same(encoded, SaveFile.Load(temp).ToBytes())) throw new InvalidDataException("Input settings read-back verification failed.");
                if (BeforeInputReplace != null) BeforeInputReplace();
                if (IsGameRunning) throw new IOException("Close Phantom Blade Zero before applying changes.");
                if (!Same(diskBytes, File.ReadAllBytes(InputPath))) throw new IOException("Input settings changed before writing; refresh before applying again.");
                string backup = Path.Combine(GameSchemeSettings.BackupDirectory(), Path.GetFileNameWithoutExtension(InputPath) + "."
                    + DateTime.Now.ToString("yyyyMMdd-HHmmss-fff") + "-" + Guid.NewGuid().ToString("N").Substring(0, 8) + ".sav");
                File.WriteAllBytes(backup, diskBytes);
                // A final comparison also protects against a writer that ran while creating the backup.
                if (!Same(diskBytes, File.ReadAllBytes(InputPath))) throw new IOException("Input settings changed before replacement; refresh before applying again.");
                File.Replace(temp, InputPath, null);
                return backup;
            }
            finally { if (File.Exists(temp)) File.Delete(temp); }
        }

        void ApplyEdits(SaveFile output, KeyValuePair<string, string>[] edits)
        {
            var outputCells = Extract(output);
            foreach (var edit in edits)
            {
                Cell descriptor = Address(edit.Key), target;
                if (descriptor.IsGamepad && descriptor.FamilyName != null) ControllerProfiles.InitializeStorage(output);
                if (descriptor.IsGamepad && descriptor.FamilyName != null && !output.GamepadProfiles.Any(profile =>
                    profile.ProfileId == descriptor.Profile && profile.Family == descriptor.FamilyName))
                {
                    ControllerProfiles.Ensure(output, descriptor.Profile, descriptor.FamilyName);
                    outputCells = Extract(output);
                }
                if (outputCells.TryGetValue(edit.Key, out target))
                {
                    if (target.VirtualBinding)
                    {
                        if (edit.Value != null)
                        {
                            var item = target.Item.Select(SaveFile.CloneNode).ToList();
                            SaveFile.SetField(item, "Key", edit.Value);
                            target.Keys.Items.Add(item);
                        }
                    }
                    else if (target.Entry != null)
                    {
                        if (edit.Value == null) target.Record.Entries.Remove(target.Entry);
                        else target.Entry.Key = edit.Value;
                    }
                    else if (edit.Value == null) target.Keys.Items.Remove(target.Item);
                    else SaveFile.SetField(target.Item, "Key", edit.Value);
                }
                else if (edit.Value != null && !descriptor.IsGamepad)
                {
                    BlobRecord record = output.RecordFor(descriptor.Profile);
                    if (record == null) throw new InvalidDataException("The edited keyboard scheme was removed externally.");
                    record.Entries.Add(new BlobEntry { Name = descriptor.Action, Slot = byte.Parse(descriptor.Slot), Key = edit.Value, X = "None", Y = "None" });
                }
                else if (edit.Value != null)
                {
                    Cell template = outputCells.Values.FirstOrDefault(c => c.IsGamepad && c.Profile == descriptor.Profile && c.Family == descriptor.Family && c.Action == descriptor.Action)
                        ?? outputCells.Values.FirstOrDefault(c => c.IsGamepad && c.Profile == descriptor.Profile && c.Family == descriptor.Family);
                    if (template == null) throw new InvalidDataException("The edited controller family was removed externally.");
                    var item = template.Item.Select(SaveFile.CloneNode).ToList();
                    SaveFile.SetField(item, "MappingName", descriptor.Action);
                    SaveFile.SetField(item, "Slot", descriptor.Slot);
                    SaveFile.SetField(item, "Key", edit.Value);
                    SaveFile.SetField(item, "DefaultKey", descriptor.DefaultKey ?? "None");
                    template.Keys.Items.Add(item);
                }
            }
        }

        static EditorConflict CopyConflict(EditorConflict c)
        {
            return new EditorConflict { Id = c.Id, ProfileId = c.ProfileId, Action = c.Action, SlotIndex = c.SlotIndex,
                FamilyIndex = c.FamilyIndex, IsGamepad = c.IsGamepad, LocalValue = c.LocalValue, DiskValue = c.DiskValue };
        }

        static EditorConflict Conflict(Cell cell, string local, string incoming)
        {
            return new EditorConflict { Id = cell.Id, ProfileId = cell.Profile, Action = cell.Action, SlotIndex = cell.SlotIndex,
                FamilyIndex = cell.FamilyIndex, IsGamepad = cell.IsGamepad, LocalValue = local, DiskValue = incoming };
        }

        static string KeyboardId(string profile, string action, string slot, int ordinal)
        { return "K\u001f" + profile + "\u001f" + action + "\u001f" + slot + "\u001f" + ordinal; }
        static string PadId(string family, string action, string slot, int ordinal)
        { return "P\u001f" + family + "\u001f" + action + "\u001f" + slot + "\u001f" + ordinal; }

        Dictionary<string, Cell> Extract(SaveFile save)
        {
            var map = new Dictionary<string, Cell>();
            foreach (BlobRecord record in save.Records)
            {
                var occurrences = new Dictionary<string, int>();
                var gamepadKeys = save.GamepadKeysFor(record.ProfileId);
                var keyboardSlots = record.Entries.Select(entry => entry.Name).Distinct()
                    .ToDictionary(action => action, action => KeyboardRawSlots(record, gamepadKeys, action, save.Defaults));
                foreach (BlobEntry entry in record.Entries)
                {
                    string group = entry.Name + "\u001f" + entry.Slot;
                    int ordinal;
                    occurrences.TryGetValue(group, out ordinal); occurrences[group] = ordinal + 1;
                    bool gamepad = Presets.IsGamepadOverride(gamepadKeys, entry, save.Defaults);
                    string id = (gamepad ? "B" : "K") + KeyboardId(record.ProfileId, entry.Name, entry.Slot.ToString(), ordinal).Substring(1);
                    map[id] = new Cell { Id = id, Profile = record.ProfileId, Action = entry.Name, Key = entry.Key,
                        IsGamepad = gamepad, Slot = gamepad ? InputDefaults.SlotName(entry.Slot) : entry.Slot.ToString(),
                        DefaultKey = save.Defaults.ForRawSlot(entry.Name, gamepad, entry.Slot),
                        SlotIndex = gamepad ? -1 : Array.IndexOf(keyboardSlots[entry.Name], (int)entry.Slot), FamilyIndex = -1, Entry = entry, Record = record };
                }
            }
            var familyOccurrences = new Dictionary<string, int>();
            foreach (GamepadProfile profile in ControllerProfiles.ForEditing(save))
                {
                    Node keys = profile.Keys;
                    string identity = FamilyIdentity(profile.Fields);
                    int familyOrdinal;
                    familyOccurrences.TryGetValue(identity, out familyOrdinal); familyOccurrences[identity] = familyOrdinal + 1;
                    identity += ":" + familyOrdinal;
                    int familyIndex;
                    if (!familyIndices.TryGetValue(identity, out familyIndex))
                    {
                        familyIndex = profile.Index;
                        while (familyIndices.Values.Contains(familyIndex)) familyIndex++;
                        familyIndices[identity] = familyIndex;
                    }
                    var occurrences = new Dictionary<string, int>();
                    foreach (var item in ControllerProfiles.EditingKeys(profile, save.Defaults))
                    {
                        string action = SaveFile.Field(item, "MappingName"), slot = SaveFile.Field(item, "Slot");
                        if (action == null || slot == null) continue;
                        string group = action + "\u001f" + slot;
                        int ordinal;
                        occurrences.TryGetValue(group, out ordinal); occurrences[group] = ordinal + 1;
                        string id = PadId(identity, action, slot, ordinal);
                        map[id] = new Cell { Id = id, Profile = profile.ProfileId, IsGamepad = true, Action = action, Slot = slot, SlotIndex = SaveFile.Field(item, "DefaultKey") == save.Defaults.ForRawSlot(action, true, InputDefaults.RawSlot(slot)) ? Array.IndexOf(save.Defaults.RegisteredSlots(action, true), InputDefaults.RawSlot(slot)) : -1,
                        Family = identity, FamilyName = profile.Family, FamilyIndex = familyIndex,
                        VirtualBinding = !keys.Items.Contains(item),
                        Key = SaveFile.Field(item, "Key"), DefaultKey = SaveFile.Field(item, "DefaultKey"), Keys = keys, Item = item };
                    }
                }
            return map;
        }

        static int[] KeyboardRawSlots(BlobRecord record, List<Node> gamepad, string action, InputDefaultSet defaults)
        {
            return defaults.Slots(action, false, record.Entries.Where(entry => entry.Name == action && !Presets.IsGamepadOverride(gamepad, entry, defaults)).Select(entry => (int)entry.Slot),
                gamepad.SelectMany(keys => keys.Items).Where(item => SaveFile.Field(item, "MappingName") == action).Select(item => InputDefaults.RawSlot(SaveFile.Field(item, "Slot")))
                    .Concat(record.Entries.Where(entry => entry.Name == action && Presets.IsGamepadOverride(gamepad, entry, defaults)).Select(entry => (int)entry.Slot)));
        }

        static string FamilyIdentity(List<Node> family)
        {
            var text = new StringBuilder();
            foreach (Node node in family.Where(n => n.Name != "Keys")) Fingerprint(text, node);
            using (var hash = SHA256.Create()) return Convert.ToBase64String(hash.ComputeHash(Encoding.UTF8.GetBytes(text.ToString())));
        }

        static void Fingerprint(StringBuilder text, Node node)
        {
            text.Append(node.Name).Append(':').Append(node.Type).Append(':');
            if (node.Raw != null) text.Append(Convert.ToBase64String(node.Raw));
            if (node.Meta != null) foreach (string value in node.Meta) text.Append('|').Append(value);
            foreach (Node child in node.Children) Fingerprint(text, child);
            if (node.Nested != null) Fingerprint(text, node.Nested);
            foreach (var item in node.Items) foreach (Node child in item) Fingerprint(text, child);
            text.Append(';');
        }

        static bool Same(byte[] a, byte[] b)
        {
            if (a.Length != b.Length) return false;
            for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
            return true;
        }
    }
}
