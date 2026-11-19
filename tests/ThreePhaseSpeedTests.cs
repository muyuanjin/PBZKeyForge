using System;
using System.Collections;
using System.IO;
using System.Linq;
using System.Reflection;
using PBZKeyForge;

class ThreePhaseSpeedTests
{
    static int checks;
    static void Check(bool value, string message)
    { checks++; if (!value) throw new Exception(message); }
    static void Reject(Action action, string message)
    {
        try { action(); }
        catch (InvalidDataException) { checks++; return; }
        throw new Exception(message);
    }
    static KeyEnhancementRule Rule(string id)
    {
        var rule = new KeyEnhancementRule();
        rule.Keys.Add("G"); rule.Outputs.Add(new KeyEnhancementOutput { Kind = "move", Tag = id });
        return rule;
    }
    static int Main(string[] args)
    {
        try
        {
            I18n.Current = "zh-Hans";
            string output = args.FirstOrDefault() ?? "dist/three-phase-speed/catalog";
            Directory.CreateDirectory(output);
            var supports = typeof(CompleteMoveCatalog).GetMethod("SupportsPhaseSpeed", BindingFlags.Static | BindingFlags.NonPublic);
            var attacks = typeof(CompleteMoveCatalog).GetMethod("SupportsAttackSpeed", BindingFlags.Static | BindingFlags.NonPublic);
            var config = new KeyEnhancementConfiguration { Enabled = true };
            foreach (var target in CompleteMoveCatalog.Targets)
            {
                var rule = Rule(target.Id);
                if ((bool)supports.Invoke(null, new object[] { target.Id })) rule.StartupSpeed = 2;
                if ((bool)attacks.Invoke(null, new object[] { target.Id })) rule.AttackSpeed = 3;
                if (rule.StartupSpeed != 1) rule.RecoverySpeed = 4;
                config.Rules.Add(rule);
            }
            string lua = config.CompileLua();
            Check(lua.Contains("[\"attack_speed\"]=3"), "All supported move entries must compile attack speed");
            File.WriteAllText(Path.Combine(output, "phase-moves.lua"), lua);

            var single = new KeyEnhancementConfiguration { Enabled = true };
            var selected = Rule("move:GA_Hun_YanYueDao_C.CombatArt.NormalEnd");
            single.Rules.Add(selected);
            Check(KeyEnhancementConfiguration.FromJson("{\"Rules\":[{}]}").Rules.Single().AttackSpeed == 1,
                "Configurations without attack speed retain the native rate");
            foreach (double value in new[] { .1, .5, 1, 2, 10 })
            {
                selected.AttackSpeed = value;
                Check(single.CompileLua().Contains("recovery_speed") == false, "Attack-only settings must not alter recovery");
                var copied = KeyEnhancementConfiguration.FromJson(single.ToJson());
                Check(copied.Rules.Single().AttackSpeed == value, "JSON lost the independent attack rate");
                var preset = UserPresetStore.Capture(EditorSession.CreateOffline(), "Speed", single);
                Check(UserPresetStore.ParseShare(UserPresetStore.Share(preset)).KeyEnhancement.Rules.Single().AttackSpeed == value,
                    "Share codes lost the independent attack rate");
            }
            foreach (double value in new[] { 0, .09, 10.01, double.NaN, double.PositiveInfinity })
            {
                selected.AttackSpeed = value;
                Reject(delegate { single.CompileLua(); }, "Invalid attack rate accepted");
            }
            selected.AttackSpeed = 2;
            selected.Outputs.Single().Tag = "move:Weapon.YanYueDao.AzureDragon";
            Reject(delegate { single.CompileLua(); }, "A state-only cast cannot have attack speed");
            selected.Outputs.Single().Tag = "move:Accessory.RandomDrink.GhostFire.Launch";
            Reject(delegate { single.CompileLua(); }, "An instantaneous callback cannot have timeline speed");

            var codec = typeof(MainForm).Assembly.GetType("PBZKeyForge.EnhancementShare");
            var fields = (IDictionary)codec.GetField("Fields", BindingFlags.Static | BindingFlags.NonPublic).GetValue(null);
            var names = (string[])fields[typeof(KeyEnhancementRule)];
            Check(names[24] == "StartupSpeed" && names[25] == "RecoverySpeed" && names[26] == "SuperArmor"
                && names[29] == "RestrictionBypasses" && names[30] == "AttackSpeed", "Existing share field IDs changed");
            foreach (string language in args.Contains("--all-languages") ? I18n.Languages : new[] { "zh-Hans" })
            {
                I18n.Current = language;
                Check(I18n.Str("binding.tuning.attack") != "binding.tuning.attack", "Missing attack-speed translation: " + language);
                foreach (string key in new[] { "mode", "native", "input", "auto", "delay", "blend", "help" })
                    Check(I18n.Str("binding.recovery." + key) != "binding.recovery." + key, "Missing recovery translation: " + language);
            }
            I18n.Current = "zh-Hans";
            foreach (string mode in new[] { "input", "auto" })
            {
                foreach (var rule in config.Rules)
                    if ((bool)attacks.Invoke(null, new object[] { rule.Outputs.Single().Tag })) rule.RecoveryMode = mode;
                Check(config.CompileLua().Contains("[\"recovery_mode\"]=\"" + mode + "\""), "All eligible moves must compile natural recovery");
                var shared = UserPresetStore.ParseShare(UserPresetStore.Share(UserPresetStore.Capture(EditorSession.CreateOffline(), mode, config))).KeyEnhancement;
                Check(shared.Rules.Select(rule => rule.RecoveryMode).SequenceEqual(config.Rules.Select(rule => rule.RecoveryMode)),
                    "The complete catalog must retain recovery behavior through sharing");
            }
            selected.Outputs.Single().Tag = "move:GA_Hun_YanYueDao_C.CombatArt.NormalEnd";
            selected.AttackSpeed = 1; selected.RecoveryMode = "input"; selected.RecoveryDelay = .4; selected.RecoveryBlend = .2;
            var recovered = KeyEnhancementConfiguration.FromJson(single.ToJson()).Rules.Single();
            Check(recovered.RecoveryMode == "input" && recovered.RecoveryDelay == .4 && recovered.RecoveryBlend == .2,
                "Natural recovery must remain independent of the three playback rates");
            Check(single.CompileLua().Contains("resource_inputs"), "Recovery-only settings must observe native combat inputs");
            foreach (string invalid in new[] { "", "cut", null })
            {
                selected.RecoveryMode = invalid;
                Reject(delegate { single.CompileLua(); }, "Unknown recovery mode accepted");
            }
            selected.RecoveryMode = "auto";
            foreach (double invalid in new[] { -.01, 5.01, double.NaN })
            {
                selected.RecoveryDelay = invalid;
                Reject(delegate { single.CompileLua(); }, "Invalid retained recovery accepted");
            }
            selected.RecoveryDelay = 0;
            foreach (double invalid in new[] { 0, 1.01, double.PositiveInfinity })
            {
                selected.RecoveryBlend = invalid;
                Reject(delegate { single.CompileLua(); }, "Invalid transition accepted");
            }
            Console.WriteLine("ThreePhaseSpeedTests PASS " + checks + " / " + config.Rules.Count + " move entries");
            return 0;
        }
        catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
    }
}
