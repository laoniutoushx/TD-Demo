"""Create isolated, one-change pressure references from the current workspace."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess

from run_pressure import ROOT


REVISION = "db59c98"
PRESSURE = 'const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")'
DESTINATION = ROOT / ".godot" / "pressure-references"
SKILL = "System/skill_system/SkillSystem.gd"
DAMAGE = "System/damage_system/DamageSystem.gd"
BARRAGE = "System/barrage_system/BarrageSystem.gd"
RESOLVER = "System/damage_system/damage_resolver.gd"
BUFF = "System/buff_system/BuffSystem.gd"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT).decode("utf-8")


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"Expected exactly one occurrence of {old!r}")
    return source.replace(old, new, 1)


def original(path):
    return git("show", f"{REVISION}:{path}").replace("\r\n", "\n")


def scheduled_scan_reference():
    source = original(DAMAGE)
    source = replace_once(source, "\tvar pending := _scheduled_attacks", """\tvar started := Pressure.begin()
\tvar pending := _scheduled_attacks
\tvar due: Array[Dictionary] = []""")
    source = replace_once(source, '\t\tvar source: BaseUnit = attack["source"].get_ref()', """\t\tdue.append(attack)
\tpending.clear()
\tPressure.end("attack_schedule", started)
\tvar dispatch_started := Pressure.begin()
\tfor attack in due:
\t\tif attack["session"] != SOS.main.level_controller.session_id or not SOS.main.level_controller.battle_active:
\t\t\tcontinue
\t\tvar source: BaseUnit = attack["source"].get_ref()""")
    return replace_once(source, '\n\tpending.clear()\n\n\nfunc _fire_scheduled_attack',
                        '\n\tPressure.end("attack_dispatch", dispatch_started)\n\n\nfunc _fire_scheduled_attack')


def flight_object_reference():
    source = original(BARRAGE)
    source = replace_once(source, "var _flights: Array[Flight] = []", """var missile_multimesh_enabled := false
var managed_skill_projectiles_enabled := false
var _flights: Array[Flight] = []""")
    source = replace_once(source, "\n\nfunc _ready()", """

func register_skill_projectile(_projectile: Node3D) -> int:
\treturn 0


func unregister_skill_projectile(_projectile: Node3D, _ticket: int) -> void:
\tpass


func native_flight_step_enabled() -> bool:
\treturn false


func _ready()""")
    source = replace_once(source, "\t\t\t_visible_flights += 1", """\t\t\t_visible_flights += 1
\t\t\tif flight.scene_path == "res://VFX/projectiles/missile/vfx_missile_07_running.tscn":
\t\t\t\tPressure.count("missile_visual_launches")""")
    source = replace_once(source, "\t\tif is_instance_valid(flight.visual) and flight.visual.is_inside_tree():", """\t\tif is_instance_valid(flight.visual) and flight.visual.is_inside_tree():
\t\t\tvar visual_started := Pressure.begin() if flight.scene_path == "res://VFX/projectiles/missile/vfx_missile_07_running.tscn" else -1""")
    return replace_once(source, "\t\t\t\tflight.visual.global_position = flight.position",
                        '\t\t\t\tflight.visual.global_position = flight.position\n\t\t\tPressure.end("missile_visual_submit", visual_started)')


def references():
    skill = replace_once(original(SKILL), "class_name SkillSystem extends Node",
                         f"class_name SkillSystem extends Node\n\n{PRESSURE}")
    skill = replace_once(skill, "\t_advance_automatic_skills()", """\tvar started := Pressure.begin()
\t_advance_automatic_skills()
\tPressure.end("automatic_skills", started)""")

    resolver = (ROOT / RESOLVER).read_text(encoding="utf-8")
    for event in ("on_damage_dealt", "on_shell_broken"):
        guard = f' and battle.prepare_rule_only_event(&"{event}", ctx.source, ctx.target)'
        if guard in resolver:
            resolver = replace_once(resolver, guard, "")
    buff = (ROOT / BUFF).read_text(encoding="utf-8")
    guard = ' and level.combat_context.prepare_rule_only_event(&"on_status_applied", null, target)'
    if guard in buff:
        buff = replace_once(buff, guard, "")
    return {
        "automatic-skills": {SKILL: skill},
        "rule-event-shortcut": {RESOLVER: resolver, BUFF: buff},
        "attack-heap": {DAMAGE: scheduled_scan_reference()},
        "flight-packed": {BARRAGE: flight_object_reference()},
    }


def main():
    paths = [Path(path) for path in git("ls-files", "-z", "--cached", "--others", "--exclude-standard").split("\0") if path]
    imported = ROOT / ".godot" / "imported"
    cached_paths = [item.relative_to(ROOT) for item in imported.iterdir() if item.is_file()]
    cache_paths = [path for path in (Path(".godot/global_script_class_cache.cfg"), Path(".godot/uid_cache.bin")) if (ROOT / path).is_file()]
    change_sets = references()
    for label, changes in change_sets.items():
        destination = DESTINATION / label
        destination.mkdir(parents=True, exist_ok=False)
        for path in set(paths + cached_paths + cache_paths):
            source = ROOT / path
            if not source.is_file():
                continue
            target = destination / path
            target.parent.mkdir(parents=True, exist_ok=True)
            override = changes.get(path.as_posix())
            if override is not None:
                target.write_text(override, encoding="utf-8")
            elif path in cached_paths:
                # The game reads imported blobs. A separate shader cache is generated per snapshot.
                os.link(source, target)
            else:
                shutil.copy2(source, target)
        manifest = {path: hashlib.sha256((destination / path).read_bytes()).hexdigest() for path in changes}
        (destination / "pressure_reference.json").write_text(
            json.dumps({"reference_commit": REVISION, "changed_files": manifest}, indent=2), encoding="utf-8"
        )
        print(destination, flush=True)


if __name__ == "__main__":
    main()
