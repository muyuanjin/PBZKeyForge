using System;
using System.IO;
using System.Linq;
using System.Reflection;
using PBZKeyForge;

class AzureDragonMoveTests
{
    static int checks;
    static void Check(bool value, string message) { checks++; if (!value) throw new Exception(message); }
    static void Main(string[] args)
    {
        const string id = "move:Weapon.YanYueDao.AzureDragon";
        Directory.CreateDirectory(args[0]);
        var session = EditorSession.CreateOffline();
        byte[] save = session.ExportCurrentScheme();
        foreach (string language in new[] { "zh-Hans", "en", "ja", "ko", "ru", "zh-Hant", "fr", "de", "es-ES", "pt-BR", "it", "th", "vi", "pt-PT", "es-419" })
        {
            I18n.Current = language;
            Check(I18n.Str("moves.azuredragon") != "moves.azuredragon" && I18n.Str("moves.azuredragon.usage") != "moves.azuredragon.usage",
                "The state name and instructions must exist in " + language);
        }
        I18n.Current = "zh-Hans";
        foreach (bool pad in new[] { false, true })
        {
            var config = new KeyEnhancementConfiguration { Enabled = true };
            var workspace = new BindingWorkspace(session, config, config.Clone(), pad, pad ? 0 : -1);
            var function = workspace.Functions.Single(item => item.Id == id);
            Check(function.Label == "偃月刀 · 青龙附体" && function.GroupLabels[1] == "偃月刀", "The state must be a separately named entry in the glaive group.");
            Check(function.SearchText.Contains("青龙附体"), "The state must be searchable by its player-facing name.");
            var speed = typeof(CompleteMoveCatalog).GetMethod("SupportsPhaseSpeed", BindingFlags.Static | BindingFlags.NonPublic);
            Check((bool)speed.Invoke(null, new object[] { id }), "The cast must offer separate startup and recovery speeds.");
            var resources = typeof(CompleteMoveCatalog).GetMethod("ResourceKinds", BindingFlags.Static | BindingFlags.NonPublic);
            Check(((string[])resources.Invoke(null, new object[] { id })).Length == 0, "Entering the state must not inherit attack costs.");
            workspace.AddFunctions(new[] { id }, new BindingEntry { Keys = new[] { pad ? "Gamepad_DPad_Down" : "G" }, Trigger = "default", StartupSpeed = 2, RecoverySpeed = .5, SuperArmor = true, Invincible = true });
            var shared = UserPresetStore.ParseShare(UserPresetStore.Share(UserPresetStore.Capture(session, "青龙附体", config))).KeyEnhancement;
            var restored = KeyEnhancementConfiguration.FromJson(shared.ToJson());
            Check(restored.Rules.Single().Outputs.Single().Tag == id && restored.Rules.Single().DefaultTrigger, "Sharing must retain the state identity and held semantics.");
            Check(restored.Rules.Single().StartupSpeed == 2 && restored.Rules.Single().RecoverySpeed == .5,
                "Sharing and JSON must retain independent startup and recovery rates.");
            Check(restored.Rules.Single().SuperArmor && restored.Rules.Single().Invincible, "Sharing and JSON must retain both cast protections.");
            string lua = restored.CompileLua();
            Check(lua.Contains("[\"startup_speed\"]=2") && lua.Contains("[\"recovery_speed\"]=0.5"), "The compiled binding must carry both phase rates.");
            Check(lua.Contains("[\"super_armor\"]=true") && lua.Contains("[\"invincible\"]=true"), "Compilation must carry both protection flags.");
            Check(lua.Contains("[\"state_effect\"]") && lua.Contains("GE_YanYueDao_SpeicalSkill_CanReinforced_C")
                && lua.Contains("CharacterState.AbilityState.YanYueDao.Reinforced.On"), "Compilation must retain the original effect and its qualification tag.");
            Check(lua.Contains("Hun_YanYueDao_Skill_03_Start_Montage") && lua.Contains("[\"applyTime\"]")
                && lua.Contains("CharacterState.Space.Ground"), "Compilation must retain the glaive gesture, its native startup timing and ground requirement.");
            Check(!lua.Contains("GA_Hun_YanYueDao") && !lua.Contains("GA_YanYueDao_Passive"), "Entering the state must not request an attack or restart a passive.");
            File.WriteAllText(Path.Combine(args[0], pad ? "dragon-pad.lua" : "dragon-keyboard.lua"), lua, new System.Text.UTF8Encoding(false));
        }
        Check(save.SequenceEqual(session.ExportCurrentScheme()), "State bindings must preserve the native save.");
        Console.WriteLine("AzureDragonMoveTests PASS " + checks);
    }
}
