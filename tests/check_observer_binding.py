"""Exercise the real observer script without project autoloads loading the DLL first."""
import shutil
import subprocess
import tempfile
from pathlib import Path

from run_m4_contracts import ENGINE, ROOT


def main():
    with tempfile.TemporaryDirectory(dir=ROOT / ".godot") as directory:
        project = Path(directory)
        (project / "project.godot").write_text("config_version=5\n")
        cache = project / ".godot"
        cache.mkdir()
        native = cache / "native-flight"
        native.mkdir()
        for suffix in ("dll", "gdextension"):
            shutil.copy(ROOT / ".godot/native-flight" / f"flight_step.{suffix}", native)
        policy = (ROOT / "System/combat/view_observation.gd").read_text(encoding="utf8")
        # The minimal project has no unit class or combat autoloads.
        (project / "view_observation.gd").write_text(policy + "\nclass BaseUnit extends Node: pass\n", encoding="utf8")
        (project / "test.gd").write_text("""extends SceneTree
func _initialize():
    var policy = load("res://view_observation.gd")
    assert(not ClassDB.class_exists(&"TDCombatWorld"))
    assert(policy.bind().is_empty())
    var status = GDExtensionManager.load_extension("res://.godot/native-flight/flight_step.gdextension")
    assert(status == OK)
    assert(policy.bind().has("OBS_TEMP_SHIELD"))
    print("M4_OBSERVER_LATE_LOAD_OK")
    quit()
""")
        result = subprocess.run([ENGINE, "--headless", "--path", project, "--quit-after", "10",
                                 "--log-file", project / "engine.log", "--script", "res://test.gd"],
                                capture_output=True, timeout=60)
        log = (project / "engine.log").read_text(encoding="utf8")
        if result.returncode or "ERROR:" in log or "M4_OBSERVER_LATE_LOAD_OK" not in log:
            raise SystemExit(log)
        print("M4_OBSERVER_LATE_LOAD_OK")


if __name__ == "__main__":
    main()
