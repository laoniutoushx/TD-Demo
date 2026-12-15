"""Probe candidate startup in fresh processes so loaded classes cannot leak."""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile

from m4_trace import WORLD_ABI
from run_m4_contracts import ENGINE, ROOT


def probe(source, failure):
    with tempfile.TemporaryDirectory(dir=ROOT / ".godot") as directory:
        project = Path(directory)
        (project / "project.godot").write_text("config_version=5\n")
        shutil.copy(ROOT / "System/combat/combat_runtime.gd", project)
        if source:
            native = project / ".godot/native-flight"
            native.mkdir(parents=True)
            for suffix in ("dll", "gdextension"):
                shutil.copy(source / f"flight_step.{suffix}", native)
        (project / "test.gd").write_text(f"""extends SceneTree
func _initialize():
    var runtime = load("res://combat_runtime.gd")
    assert(runtime.native_failure == "{failure}")
    assert(runtime.has(&"native-vitals") == {str(not failure).lower()})
    assert(runtime.snapshot().abi == {0 if failure else WORLD_ABI})
    print("COMBAT_ABI_OK")
    quit()
""")
        log = project / "engine.log"
        result = subprocess.run([ENGINE, "--headless", "--path", project, "--quit-after", "10",
                                 "--log-file", log, "--script", "res://test.gd",
                                 "--", "--combat-profile=candidate"], capture_output=True, timeout=60)
        output = log.read_text(encoding="utf8")
        if result.returncode or "ERROR:" in output or "COMBAT_ABI_OK" not in output:
            raise SystemExit(output)
        print("COMBAT_ABI_OK", failure or "current")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--legacy", type=Path, help="Directory containing the frozen older extension")
    args = parser.parse_args()
    probe(None, "missing extension descriptor")
    if args.legacy:
        probe(args.legacy, "unsupported runtime ABI")
    probe(ROOT / ".godot/native-flight", "")
