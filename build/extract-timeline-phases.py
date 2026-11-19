"""Extract attack envelopes for player ability timelines, including inherited branches."""
import argparse
import importlib.util
import json
from pathlib import Path
import struct


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("combat_phases", ROOT / "build/extract-combat-art-phases.py")
combat = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(combat)

# Ability-owned scopes receive their normal end callbacks on early completion.
RECOVERY_SCOPES = {
    "/Script/LegoAbility.LGAAction_PlayMontage",
    "/MagCombatAbilities/Actions/GAAction_ActionPhase",
    "/MagCombatAbilities/Actions/GAA_InSpecialPerform",
}


def presentation_action(name):
    return any(token in name for token in ("PlaySound", "WeaponSound", "WeaponTrail", "WeaponParticle",
                                           "PowerAttackParticle", "Camera", "ForceFeedback"))


def completion_time(action):
    offset = action["endTriggerTimeOffset"] if action["duration"] > 0 else action["triggerTimeOffset"]
    return action["startTime"] + action["duration"] + max(0, offset)


def read(name):
    return json.loads((ROOT / name).read_text(encoding="utf-8"))


def extract(archive):
    symbols, cache = combat.ScriptObjects(archive.paks), {}
    moves = [move for name in ("complete-moves", "weapon-moves", "shadow-moves")
             for move in read("assets/key-enhancement/" + name + ".json")["moves"]]
    paths = set(read("docs/complete-move-weapon-audit.json")["abilities"])
    paths.update(move["abilityClass"].split(".")[0] for move in moves if move.get("abilityClass"))
    paths.update(path.split(".")[0] for path in read("assets/key-enhancement/resource-costs.json")["classes"]
                 if "/Players/" in path)
    for equipment in read("docs/weapon-execution-audit.json")["equipment"]:
        paths.update(entry["executionAbility"] for entry in equipment["executionAnims"]["entries"])
    phase_moves = {}
    for move in moves:
        for window in move.get("phaseWindows", [move.get("phaseWindow")]):
            if window:
                phase_moves.setdefault(move["abilityClass"].split(".")[0], []).append((move, window))

    def inspect(path):
        if path in cache:
            return cache[path]
        package = combat.e.Package(archive.resource(archive.packages[path.casefold()]))
        start = struct.unpack_from("<I", package.data, 32)[0]
        classes = [symbols.resolve(package, struct.unpack_from("<Q", package.data, start + i * 72 + 32)[0])
                   for i in range(len(package.exports))]
        parent, timelines = None, {}
        for index, (name, _) in enumerate(package.exports):
            if classes[index].endswith("BlueprintGeneratedClass"):
                parent = symbols.resolve(package, struct.unpack_from("<Q", package.data, start + index * 72 + 40)[0])
            if classes[index] != "/Script/LegoAbility.LGATimeline":
                continue
            timeline = combat.timeline(package, index)
            attacks = [action for action in timeline["actions"] if action["actionPointer"] > 0
                       and combat.is_attack_action(classes[action["actionPointer"] - 1])]
            required = [action for action in timeline["actions"] if action["actionPointer"] <= 0
                        or (classes[action["actionPointer"] - 1] not in RECOVERY_SCOPES
                            and not presentation_action(classes[action["actionPointer"] - 1]))]
            duration = max((action["startTime"] + action["duration"] for action in timeline["actions"]), default=0)
            safe = max((completion_time(action) for action in required), default=duration)
            # Paired executions retain the full synchronized motion.
            paired = "/EXE/" in path or "Execution" in path.rsplit("/", 1)[-1] or any(
                    action["actionPointer"] > 0 and "ExecutionBullet" in classes[action["actionPointer"] - 1]
                    for action in timeline["actions"])
            if paired:
                safe = duration
            safe = max(safe, max((action["startTime"] + max(0, action["triggerTimeOffset"]) for action in timeline["actions"]
                                 if action["actionPointer"] > 0
                                 and classes[action["actionPointer"] - 1] in RECOVERY_SCOPES), default=0))
            montages = sorted({ref["path"] for action in timeline["actions"]
                               if action["actionPointer"] > 0
                               and classes[action["actionPointer"] - 1] == "/Script/LegoAbility.LGAAction_PlayMontage"
                               for ref in combat.object_references(package, package.exports[action["actionPointer"] - 1][1])
                               if "/Montage/" in ref["path"]})
            timelines[name] = None if not attacks else {
                "timeline": name, "entry_time": 0,
                "attack_start": min(action["startTime"] for action in attacks),
                "attack_end": max(action["startTime"] + action["duration"] for action in attacks),
                "recovery_safe": max(safe, max(action["startTime"] + action["duration"] for action in attacks)),
                "duration": duration,
                "montages": montages,
                "paired": paired,
                "required": [(action["startTime"], completion_time(action)) for action in required]
                            + [(action["startTime"], action["startTime"] + max(0, action["triggerTimeOffset"])) for action in timeline["actions"]
                               if action["actionPointer"] > 0 and classes[action["actionPointer"] - 1] in RECOVERY_SCOPES],
            }
        cache[path] = parent, timelines
        return cache[path]

    result = {}
    for path in sorted(paths):
        current, chain = path, []
        while current and current.casefold() in archive.packages:
            assert current not in [owner for owner, _ in chain], path
            parent, timelines = inspect(current)
            chain.append((current, timelines))
            current = parent
        timelines = {}
        for _, values in reversed(chain):
            timelines.update(values)
        windows = [window for _, window in sorted(timelines.items()) if window]
        if windows:
            # A bounded independent phase deliberately omits later attacks.
            # Keep all non-presentation events belonging to its retained span.
            for move, selected in phase_moves.get(path, []):
                window = timelines.get(selected["timeline"])
                if not window:
                    continue
                completion = move.get("completionWhen", {})
                cutoff = completion.get("minimum_time", window["duration"]) if selected["timeline"] in completion.get(
                    "timelines", [completion.get("timeline")]) else window["duration"]
                safe = max([selected["attack_end"]] + [end for start, end in window["required"]
                           if start < cutoff and end >= selected["entry_time"]])
                if window["paired"]:
                    safe = window["duration"]
                window.setdefault("phases", []).append(dict(selected, recovery_safe=safe))
            result[path + "." + path.rsplit("/", 1)[-1] + "_C"] = windows
    return result, {"selectedClasses": len(paths), "readPackages": len(cache), "classes": len(result),
                    "timelines": sum(len(windows) for windows in result.values()),
                    "instantaneousAttackTimelines": sum(window["attack_start"] == window["attack_end"]
                                                         for windows in result.values() for window in windows)}


def lua(windows):
    lines = ["-- Player attack envelopes from cooked timelines; regenerate with build/extract-timeline-phases.py.", "return {"]
    for path, rows in windows.items():
        lines.append("    [" + json.dumps(path, ensure_ascii=False) + "]={")
        for row in rows:
            lines.append("        {timeline=" + json.dumps(row["timeline"], ensure_ascii=False)
                         + ",entry_time=0,attack_start=" + repr(row["attack_start"])
                         + ",attack_end=" + repr(row["attack_end"])
                         + ",recovery_safe=" + repr(row["recovery_safe"])
                         + ",duration=" + repr(row["duration"])
                         + ",montages={" + ",".join(json.dumps(path, ensure_ascii=False) for path in row["montages"]) + "}"
                         + ",phases={" + ",".join("{entry_time=" + repr(phase["entry_time"])
                             + ",attack_end=" + repr(phase["attack_end"])
                             + ",recovery_safe=" + repr(phase["recovery_safe"]) + "}" for phase in row.get("phases", [])) + "}},")
        lines.append("    },")
    return "\n".join(lines + ["}", ""])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("game-exe", "paks", "oodle"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    archive = combat.e.Archive(args.game_exe, args.paks, args.oodle, "CL-302256")
    try:
        windows, coverage = extract(archive)
    finally:
        archive.close()
    target = ROOT / "prototype/input-router/ue4ss/Scripts/timeline-phases.lua"
    content = lua(windows)
    if args.check:
        assert target.read_text(encoding="utf-8") == content, "Runtime timeline envelopes differ from installed resources"
    else:
        target.write_text(content, encoding="utf-8", newline="\n")
    print(json.dumps(coverage))


if __name__ == "__main__":
    main()
