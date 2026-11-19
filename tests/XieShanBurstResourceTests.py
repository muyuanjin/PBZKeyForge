"""Check the fan's native selector, mark consumption and available timelines."""
import argparse
import json
import mmap
from pathlib import Path
import struct

from CompleteMoveSignatureResourceTests import NativeFunctions, blueprint_parameters, combat_art


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("game-exe", "paks", "oodle"):
        parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    with args.game_exe.open("rb") as file, mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as binary:
        native = NativeFunctions(binary)
        for function, expected in {
            "GetCurrentWeaponIndex": [("SlotTag", 0x19), ("WithPending", 0x4c), ("ReturnValue", 3)],
            "GetSlotWeapon": [("SlotTag", 0x19), ("Index", 3), ("WeaponData", 0x19), ("ReturnValue", 0x4c)],
            "SetCurrentWeapon": [("SlotTag", 0x19), ("Index", 3), ("ReturnValue", 0x4c)],
        }.items():
            assert expected in native.signatures(function, include_return=True), function
    archive = combat_art.e.Archive(args.game_exe, args.paks, args.oodle, "CL-302256")
    path = "/PBZCombatAsset/ActorData/Players/Hun/Abilities/XieShan/GA_Hun_XieShan_DB"
    try:
        package = combat_art.e.Package(archive.resource(archive.packages[path.casefold()]))
        exports = dict(package.exports)
        assert blueprint_parameters(package, exports["ReadStoredElementTimeline"]) == [("TimelineName", "NameProperty")]
        assert blueprint_parameters(package, exports["SelectElementTimeline"]) == [
            ("FireCount", "IntProperty"), ("IceCount", "IntProperty"), ("ThunderCount", "IntProperty"),
            ("HasThirdSlot", "BoolProperty"), ("IsSoulForged", "BoolProperty"),
            ("TimelineName", "NameProperty"), ("IsFullCharge", "BoolProperty")]
        combinations = {"Fire_Fire", "Ice_Ice", "Lightning_Lightning", "Fire_Ice", "Fire_Lightning",
                        "Lightning_Ice", "Lightning_Fire_Ice"}
        expected = {combination + suffix for combination in combinations for suffix in ("_Normal", "_Enhanced")}
        assert {name for name in exports if name.endswith(("_Normal", "_Enhanced"))} == expected
        assert "Fail" in exports
        def references(function, target):
            return exports[function].count(b"\x45" + struct.pack("<II", package.names.index(target), 0))
        assert references("ReadStoredElementTimeline", "SelectElementTimeline") == 2
        assert references("ExecuteUbergraph_GA_Hun_XieShan_DB", "ReadStoredElementTimeline") == 1
        assert references("ExecuteUbergraph_GA_Hun_XieShan_DB", "ConsumeStoredElements") == 1
        for element in ("Fire", "Ice", "Thunder"):
            assert "CharacterState.AbilityState.XieShan.Element." + element in package.names
        assert "CharacterState.WeaponUpgrade.XieShan.AdditionalElement" in package.names
        assert "CharacterState.AbilityState.XieShan.DB.FullCharge" in package.names
        data = json.loads((Path(__file__).resolve().parents[1] / "assets/key-enhancement/resource-costs.json").read_text(encoding="utf-8"))
        assert "weapon_charge" in data["classes"][path + ".GA_Hun_XieShan_DB_C"]
        assert "weapon_charge" in data["tags"]["Ability.Action.Hun.Heavy.XieShan.DB"]
    finally:
        archive.close()
    print("XieShanBurstResourceTests PASS: native weapon queries, Blueprint output signatures, 14 timelines and mark resource metadata")


if __name__ == "__main__":
    main()
