"""Check the candidate lifecycle and combat contracts without timing gameplay."""
import argparse
import json
from pathlib import Path
import subprocess

from run_m4_round import FLAGS
from run_pressure import ROOT, GODOT

# Launch the engine directly. A timeout must not leave an orphaned engine
# holding the native extension open after the Windows console proxy exits.
ENGINE = GODOT.with_name(GODOT.name.replace("_console.exe", ".exe"))
CASES = {
    "cpu_detail_smoke": ("CPU_DETAIL_OK",),
    "phase0_smoke": ("PHASE0_OK",),
    "m4_ground_loot_smoke": ("M4_GROUND_LOOT_DONE",),
    "blood_decal_smoke": ("[BLOOD_TEST] ALL TESTS PASSED! SUCCESS.",),
    "native_aura_bridge_smoke": ("M4_NATIVE_AURA_OK", "M4_AURA_CAP_SCAN caps=1002 probes=1"),
    "m4_world_planar_smoke": ("M4_WORLD_PLANAR_OK candidates=1001 proxies=7",),
    "m4_world_tornado_smoke": ("M4_WORLD_TORNADO_OK ordered_hits=90 epochs=2 vfx=12 modes=2 delayed=5",),
    "native_enemy_affix_smoke": ("M4_NATIVE_AFFIX_OK steps=84", "M4_NATIVE_MINIONS_OK", "M4_CRISIS_TRANSITIONS_OK"),
    "native_damage_command_smoke": ("M4_NATIVE_DAMAGE_OK",),
    "m4_world_targeting_smoke": ("M4_WORLD_TARGETS_OK candidates=1000 proxies=5",),
    "m4_world_vat_smoke": ("M4_WORLD_VAT_OK handles=1025", "M4_VAT_PROXY_RETIRE_OK", "M4_MINION_MODELS_OK"),
    "native_spawn_stats_smoke": ("M4_NATIVE_SPAWN_OK",),
    "combat_world_bench": ("M4_IMPACT_OK", "M4_ORDERED_EXPIRY_OK", "M4_WORLD_PROJECTION_OK", "M4_WORLD_CONTRACTS_OK", "M4_CAPTURED_DAMAGE_OK"),
    "combat_spec_registry_smoke": ("M4_COMBAT_SPECS_OK",),
    "m4_proxy_smoke": ("M4_PROXY_OK", "M4_MIXED_ROSTER_OK"),
    "m4_wave_handles_smoke": ("M4_WAVE_HANDLES_OK",),
    "m4_native_holds_smoke": ("M4_NATIVE_HOLDS_OK", "M4_HUD_GEOMETRY_OK", "M4_CONDITIONAL_SLOW_OK"),
    "spatial_index_parity_smoke": ("M4_IDLE_RETIRE_OK", "M4_PENDING_DEATH_OK", "SPATIAL_INDEX_PARITY_SMOKE PASS"),
    "m3_store_smoke": ("M4_SPATIAL_POOL_OK", "M4_CONTROL_POOL_OK", "M4_NATIVE_VITALS_OK", "M4_CLEANUP_REENTRY_OK", "M3_STORES_OK"),
    "ghost_vat_transition_smoke": ("M4_UNIT_POOL_OK", "M4_VAT_DEATH_OK", "M4_COHORT_REENTRY_OK",
                                   "M4_AURA_ROSTER_OK", "M4_DAMAGE_TEXT_BUDGET_OK", "GHOST_VAT_TRANSITIONS_OK"),
    "sky_lightning_batch_parity_smoke": ("M4_AREA_SPAN_OK", "M4_PURE_SPAN_OK", "SKY_LIGHTNING_BATCH_PARITY_OK"),
}


def run(out, name, markers, engine, timeout, production=False):
    log = out / (name + ".log")
    command = [str(engine), "--headless", "--fixed-fps", "60", "--log-file", str(log),
               "--quit-after", "1500", "--script", f"res://tests/{name}.gd", "--",
               *([] if production else FLAGS)]
    code = None
    with (out / (name + ".out")).open("wb") as stream:
        try:
            code = subprocess.run(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT,
                                  timeout=timeout).returncode
        except subprocess.TimeoutExpired:
            pass
    if not production and name == "native_aura_bridge_smoke":
        markers = (*markers, "M4_METEOR_TIMELINE_OK")
    lines = set()
    for path in (log, out / (name + ".out")):
        if path.is_file():
            lines.update(path.read_text("utf-8-sig", errors="replace").splitlines())
    errors = sorted(line for line in lines if "ERROR:" in line or "Assertion failed" in line)
    missing = sorted(set(markers) - lines)
    logical = not errors and not missing
    return dict(command=command, checks_passed=logical, exit_code=code, timeout=code is None, missing=missing,
                errors=errors, passed=logical and code == 0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--engine", default=ENGINE, type=Path)
    parser.add_argument("--timeout", default=120, type=int)
    parser.add_argument("--production", action="store_true", help="Use the game's startup defaults")
    args = parser.parse_args()
    out = args.output.resolve()
    if out.exists() or not out.is_relative_to((ROOT / ".godot").resolve()):
        parser.error("choose a fresh directory under .godot")
    out.mkdir(parents=True)
    results = {}
    for name, markers in CASES.items():
        result = run(out, name, markers, args.engine, args.timeout, args.production)
        results[name] = result
        (out / "contracts.json").write_text(json.dumps(results, indent=2), "utf8")
        print(name, result, flush=True)
    return int(not all(row["passed"] for row in results.values()))


if __name__ == "__main__":
    raise SystemExit(main())
