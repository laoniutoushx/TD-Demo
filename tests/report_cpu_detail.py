"""Compare one fixed-clock Release detail prefix with its matching uninstrumented prefix."""
import argparse
from collections import Counter
import json
from pathlib import Path

from report_cpu_pivot import read_trial


def validate(detail, expected):
    if detail["errors"] or sum(detail["hits"].values()) != expected:
        raise ValueError("unbalanced scopes or script hit mismatch")
    rows = {row["path"]: row for row in detail["rows"]}
    children = Counter()
    for path, row in rows.items():
        parent = path.rpartition("/")[0]
        if parent and parent not in rows or row["self_us"] < 0 or row["calls"] < 1:
            raise ValueError(f"invalid scope {path}")
        children[parent] += row["us"]
    for path, row in rows.items():
        if row["us"] != row["self_us"] + children[path]:
            raise ValueError(f"nonconserving scope {path}")
    return rows


def proxy_summary(detail, expected, skills):
    counts = Counter(detail["proxy_hits"])
    if (sum(counts.values()) != expected or any(n <= 0 for n in counts.values())
            or sum(n for k, n in counts.items() if k.startswith("SKILL|")) != skills):
        raise ValueError("proxy hit mismatch")
    reasons, sources, callers = Counter(), Counter(), Counter()
    for key, count in counts.items():
        sources[key.split("|", 1)[0]] += count
        caller, reason = key.rsplit("|", 1)
        reasons[reason] += count
        callers[caller] += count
    top = callers.most_common(5)
    return dict(total=expected, sources=sources, reasons=reasons, top5=top,
                top5_fraction=sum(n for _, n in top) / expected if expected else 0)


def summarize(data):
    detail = data["cpu_detail"]
    campaign = data["campaign"]
    rows = validate(detail, campaign["workload"].get("handle_script_skill_hits", 0))
    scale = campaign["ticks"] * 1000
    result = {}
    if "proxy_hits" in detail:
        result["proxy"] = proxy_summary(detail, data["world_coverage"]["delta"]["script_hits"],
                                        campaign["workload"].get("handle_script_skill_hits", 0))
    for name, roots in [("cpu", ("/level", "/projectile")), ("skills", ("/level/skills",))]:
        total = sum(rows[root]["us"] for root in roots)
        costs = Counter()
        unknown = 0
        for key, row in rows.items():
            if any(key == root or key.startswith(root + "/") for root in roots):
                if ":unknown" in key or key in ("/level", "/level/skills"):
                    unknown += row["self_us"]
                else:
                    costs[key] = row["self_us"]
        result[name] = dict(ms=round(total / scale, 4),
                            coverage_pct=round(100 * (1 - unknown / total), 3),
                            residual_ms=round(unknown / scale, 4),
                            top5=[(k, round(v / scale, 4)) for k, v in costs.most_common(5)])
    tags = Counter()
    roots = {"batch", "resolver", "splash_prefix", "physical_pulse", "magic_pulse",
             "pulse_prefix", "spell_prefix", "quiet_strike", "trial_landing", "prepared_hit", "burst_prefix"}
    damage = Counter()
    result["paths"] = {}
    sources = Counter()
    for key, count in detail["hits"].items():
        skill, role, path = key.split("|", 2)
        sources[path + "|" + role] += count
    for key, row in rows.items():
        parts = key.split("/")
        tags[parts[-1]] += row["self_us"]
        if roots.intersection(parts):
            damage[parts[-1]] += row["self_us"]
        result["paths"][key] = dict(calls=row["calls"], total_ms=row["us"] / 1000,
                                    ms_per_tick=row["us"] / scale, self_ms_per_tick=row["self_us"] / scale)
    if detail.get("damage") and "trace" in data:
        traced = data["trace"]["inclusive_segments"]["damage"]["amortized_ms_per_tick"]
        result["damage"] = dict(trace_ms=traced, timed_ms=sum(damage.values()) / scale,
                                difference_ms=traced - sum(damage.values()) / scale,
                                components={k: v / scale for k, v in damage.most_common()})
    result["self_ms_per_tick"] = {k: round(v / scale, 4) for k, v in tags.most_common()}
    counts = campaign["workload"]
    result["boundaries"] = {k: n for k, n in counts.items()
                            if k.startswith(("impact_", "aura_"))}
    for label, rows_key, calls_key in (("projection", "aura_projection_rows", "aura_projection_runs"),
                                       ("refresh", "impact_span_rows", "impact_span_calls")):
        calls = counts.get(calls_key, 0)
        if calls:
            result["boundaries"][label + "_mean_rows"] = counts.get(rows_key, 0) / calls
    result["script_hit_sources"] = sources.most_common()
    result["skill_role_paths"] = Counter(detail["hits"]).most_common()
    return result


def compare(control, profile, scene):
    left, right = [Path(f"{p}-{scene}") for p in (control, profile)]
    a, build, base = read_trial(left, scene)
    b, other, run = read_trial(right, scene)
    if a != b or build != other or "--m4-profile-cpu-detail" in json.loads((left / "summary.json").read_bytes())["command"]:
        raise ValueError("mismatched workload, build or control")
    data = json.loads((right / "summary.json").read_bytes())
    reference = json.loads((left / "summary.json").read_bytes())
    if reference["campaign"]["workload"]["buff_expirations"] != data["campaign"]["workload"]["buff_expirations"]:
        raise ValueError("mismatched expiration counts")
    if "--m4-profile-cpu-detail" not in data["command"]:
        raise ValueError("missing detail flag")
    result = summarize(data)
    result["slices"] = {k: data["cpu_detail"][k] for k in ("aura", "damage")}
    result["control"] = base
    result["profile"] = run
    result["delta_pct"] = {k: round((run[k] / base[k] - 1) * 100, 2)
                           for k in ("level+projectile", "skills", "area_overlap", "projectile_resolution")}
    result["split_required"] = any(abs(v) > 5 for v in result["delta_pct"].values())
    result["coverage_passed"] = result["cpu" if scene == "regular" else "skills"]["coverage_pct"] >= 95
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("control")
    parser.add_argument("profile")
    parser.add_argument("--scenario", choices=("regular", "extreme"))
    args = parser.parse_args()
    scenes = [args.scenario] if args.scenario else ["regular", "extreme"]
    print(json.dumps({s: compare(args.control, args.profile, s) for s in scenes},
                     indent=2, ensure_ascii=False))
