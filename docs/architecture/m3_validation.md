# M3 runtime experiments

The production defaults remain unchanged. Run these commands from the project root after installing the existing native-flight build dependencies.

```powershell
./native/flight_step/build.ps1 -Godot 'H:\Godot\Godot_v4.7.2-stable_mono_win64\Godot_v4.7.2-stable_mono_win64_console.exe'
python tests/run_pressure.py scale-ladder --enemy-count 1000 --pose-shadow-ab --output .godot/m3-shadow
python tests/run_pressure.py scale-ladder --enemy-count 1000 --m3-ab joint --output .godot/m3-joint
```

The runner samples 600 physics ticks after warmup and alternates AB, BA, AB on each clock. A uses the existing native corridor, dynamic Ghost VAT and native crowd buffer. Fullscreen A also uses prepared hits, cast scratch, flat control registration and staggered bolts. B enables the selected experiment. Inspect each pair and the raw samples in the output directory. A timing comparison requires three valid pairs and identical gameplay work. The joint fullscreen comparison adds four casts and checks actual bolt starts and the post-drain queue.

For an isolated run, replace `joint` with one of the following values and use a separate output directory.

| Experiment | Scope |
| --- | --- |
| `poses` | Publish transforms directly to VAT for eligible distant actors |
| `effects` | Track local regeneration eligibility and refresh global effects after callbacks |
| `ranges` | Compare per-row and contiguous native commits with authoritative poses and sparse effects |
| `control` | Use packed timed controls with the shared expiry heap |
| `damage` | Use ordered batch submission and HUD notifications |
| `vat` | Bake the control clip and keep eligible stunned actors in VAT |

Use `--scale-mode scale-fullscreen-skill` for control, damage and VAT. Use `--scale-mode scale-move` or `--scale-mode scale-combat` to isolate a movement scenario. Keep render quality, resolution and the active GPU consistent across samples.

## Runtime contracts

- Read combat positions through `get_world_position()` and selection transforms through `get_world_transform()`. Use `Enemy.teleport()` for world snaps or the distance setter for path snaps. A parked actor's transform can be stale while authority is enabled.
- A native row is speculative until its inputs are validated. Contiguous commits stop before a cell crossing, end event or locomotion notification. Speed, control and regeneration changes invalidate a bound range. The actor is synchronized before restoring its visual.
- Each VAT group uses one registered PackedScene. Additional compatible models can be registered with `crowd_vat.gd` through `register_model()`. Only a single skinned mesh surface with named binds and a standard material is supported. A missing or unsafe control clip restores the actor.
- A timed row holds one isolated known capability. Multiple groups, repeated applications and stacking promote the row to the standard lease representation. The shared heap keeps expiration order relative to periodic effects. Timed leases survive source removal. Source-bound leases use the standard path.
- Damage, impact controls and RNG consumption remain interleaved in target order. External listeners, shields, fatal hits, immunities, critical rolls and rules use the existing settlement path. An enabled trace also forces standard settlement.
- Further skill and level rollout requires the lightning behavior and timing gates. Check the per-scenario release failures even when matched pairs show an improvement.

## Regression scripts

Run each script with `--headless --script res://tests/<name>.gd --` followed by the relevant flags. Check for script errors in addition to the success marker, since an assertion inside a helper may return to the calling script.

| Test | User arguments |
| --- | --- |
| `m3_store_smoke` | `--pose-authority` |
| `animation_collaboration_smoke` | `--movement-kernel --native-corridor --pose-authority --sparse-effects --native-ranges` |
| `ghost_vat_transition_smoke` | `--native-crowd-buffer --pose-authority --vat-controls --flat-unit-control` |
| `sky_lightning_batch_parity_smoke` | `--cast-scratch --batch-sky-lightning --prepare-strike-hits --combat-batch --reuse-hit-traits --timed-control-store --flat-unit-control` |

Run `python tests/test_m3_release.py` to check the acceptance thresholds without launching Godot.

## Independent measurements on 2026-12-13

The folders under `.godot/m3-series-*` contain three matched pairs per clock per experiment. All 36 independent pairs were comparable. The shadow runs compared 2,662,280 transforms with zero mismatches. Shadow timing includes the cost of reading both poses on every sampled frame. The VAT probe records peak packed rows across the sample because a control transition can restore all actors on the last frame.

Each cell shows the A and B medians in ms. Movement uses the per-run simulation mean. The lightning rows use per-run segment peaks. The ranges baseline already includes poses and sparse effects.

| Experiment | Segment | Free A → B | Single step A → B |
| --- | --- | ---: | ---: |
| Poses | Enemy simulation | 9.852 → 6.535 | 9.849 → 6.528 |
| Sparse effects | Enemy simulation | 9.821 → 8.536 | 10.058 → 8.612 |
| Native ranges | Enemy simulation | 5.568 → 1.428 | 5.474 → 1.383 |
| Batch damage | Damage resolution | 48.644 → 41.991 | 47.646 → 42.226 |
| Timed controls | Total expiry | 41.733 → 26.682 | 43.613 → 30.994 |
| Control VAT | Full cast | 247.205 → 125.103 | 242.052 → 124.227 |

## Final joint measurements on 2026-12-13

Godot 4.7.2 ran Forward+ on an RTX 3060 at 1920 × 1080, high quality. The final run in `.godot/m3-series-joint` produced 18 comparable pairs plus two four-cast samples. This run includes the preallocated control columns and the full-window VAT probe. An earlier baseline in `.godot/m3-reserved` failed the old last-frame VAT check and is excluded.

Times are in milliseconds. Each column gives the median of three B samples. Every sample must meet its limits.

| Metric | Free | Single step | Limit |
| --- | ---: | ---: | ---: |
| Movement P95 | 14.965 | 14.046 | 16.67 |
| 30 towers P95 | 17.513 | 16.396 | 16.67 |
| Lightning cast peak | 109.782 | 107.012 | 25 |
| Damage resolution peak | 41.488 | 40.293 | 8 |
| Buff acquisition peak | 49.322 | 47.840 | 8 |
| Control callbacks peak | 11.606 | 11.815 | 5 |
| Total expiry peak | 17.353 | 17.719 | 5 |

Movement and tower simulation averaged 1.405–1.507 ms across B samples. No local effects were eligible in these scenes. Zero effect time only describes that workload. Up to 904 distant rows used native range commits. One single-step movement sample reached P95 21.813 and P99 23.998. All 30 towers fired in each combat sample. Free-clock combat P95 values were 17.513, 17.695 and 17.094.

The corresponding A cast peak medians were 248.826 and 251.422. All single casts agreed on the event hash and 280,000 total damage. The worst B cast took 129.549 ms. Each four-cast run started 4,000 bolts with a final queue of zero. The free clock had 2,296 bolts pending at tick 600 and needed the drain period. The first cast spread its bolts over 84 frames.

The ordered path still checks listeners per hit and flushes pending damage before impact controls can reenter combat. This limits notification batching for lightning. Timed controls use the combat clock and the shared expiry heap to preserve ordering with periodic effects. The measurements do not justify enabling these paths by default. Ice ring, war stomp, other skill migrations and level defaults remain gated.
