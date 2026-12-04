import json
import os
import random
from typing import Dict, List, Optional
from .models import Equipment, Monster, RunResult, Tower, WaveSummary
from .strategies import BaseStrategy


class TDSimulator:
    def __init__(self, config_dir: str, seed: Optional[int] = None):
        self.config_dir = config_dir
        self.rng = random.Random(seed)
        self.rules = self._load_json("game_rules.json")
        self.towers_cfg = self._load_json("towers.json")
        self.blessings_cfg = self._load_json("blessings.json")
        self.equips_cfg = self._load_json("equipments.json")
        self.bosses_cfg = {b["id"]: b for b in self._load_json("bosses.json")["bosses"]}
        self.waves_cfg = self._load_json("waves.json")["waves"]

        self.tower_templates = {t["id"]: t for t in self.towers_cfg["towers"]}
        self.upgrade_rules = self.towers_cfg["upgrade_rules"]
        self.stat_conv = self.towers_cfg["stat_conversion"]
        self.unit_lvl_rules = self.towers_cfg["unit_level_rules"]
        self.growth_eq_rules = self.equips_cfg["growth_equip_rules"]
        self.damage_matrix = self.rules["damage_type_matrix"]
        self.rarity_by_id = {r["id"]: r for r in self.equips_cfg["rarities"]}
        self.rarity_by_order = {r["order"]: r for r in self.equips_cfg["rarities"]}

    def _load_json(self, filename: str) -> dict:
        with open(os.path.join(self.config_dir, filename), "r", encoding="utf-8") as f:
            return json.load(f)

    def _weighted_choice(self, weights_dict: Dict[str, float]) -> str:
        items = list(weights_dict.keys())
        weights = [max(0.0, float(weights_dict[k])) for k in items]
        return self.rng.choices(items, weights=weights, k=1)[0]

    def run_single(self, strategy: BaseStrategy, verbose: bool = False) -> RunResult:
        dt = float(self.rules["tick_seconds"])
        max_pop = int(self.rules["max_population"])
        grace_limit = float(self.rules["grace_seconds"])

        gold = int(self.rules["starting_gold"])
        towers: List[Tower] = []
        monsters: List[Monster] = []
        inventory: List[Equipment] = []
        dust = 0

        blessing_stacks: Dict[str, int] = {}
        pantheon_counts: Dict[str, int] = {}
        resonances_unlocked: List[str] = []
        blessings_taken_names: List[str] = []

        uid_counter = 1
        attack_counter: Dict[int, int] = {}
        total_kills = 0
        effective_kill_progress = 0.0
        kill_thresholds = list(self.rules["kill_blessing_thresholds"])
        next_kill_idx = 0
        pity_misses = 0

        total_equips_dropped = 0
        total_equips_merged = 0
        highest_rarity_order = -1
        global_peak_pop = 0
        total_time = 0.0
        grace_timer = 0.0

        wave_summaries: List[WaveSummary] = []

        def next_uid() -> int:
            nonlocal uid_counter
            val = uid_counter
            uid_counter += 1
            return val

        def get_global_mods() -> Dict[str, float]:
            mods: Dict[str, float] = {}
            for b in self.blessings_cfg["blessings"]:
                stacks = blessing_stacks.get(b["id"], 0)
                if stacks > 0:
                    for k, v in b["effects"].items():
                        mods[k] = mods.get(k, 0.0) + float(v) * stacks
            for res in self.blessings_cfg["resonances"]:
                if pantheon_counts.get(res["pantheon"], 0) >= res["threshold"]:
                    if res["name"] not in resonances_unlocked:
                        resonances_unlocked.append(res["name"])
                    for k, v in res["effects"].items():
                        mods[k] = mods.get(k, 0.0) + float(v)
            return mods

        def roll_blessing_options(wave_num: int, count: int, min_rarity: Optional[str] = None) -> List[dict]:
            rarity_order_map = {"common": 0, "rare": 1, "epic": 2, "legendary": 3}
            min_ord = rarity_order_map.get(min_rarity, 0) if min_rarity else 0

            weights_table = self.blessings_cfg["rarity_weights_by_wave"][-1]["weights"]
            for bracket in self.blessings_cfg["rarity_weights_by_wave"]:
                if bracket["min_wave"] <= wave_num <= bracket["max_wave"]:
                    weights_table = bracket["weights"]
                    break

            pool = [
                b for b in self.blessings_cfg["blessings"]
                if blessing_stacks.get(b["id"], 0) < b["max_stacks"]
            ]
            if not pool:
                return []

            chosen: List[dict] = []
            used_ids = set()
            for idx in range(count):
                candidates = [b for b in pool if b["id"] not in used_ids]
                if not candidates:
                    break
                slot_min_ord = min_ord if idx == 0 else 0
                filtered = [b for b in candidates if rarity_order_map[b["rarity"]] >= slot_min_ord]
                if not filtered:
                    filtered = candidates

                cand_weights = []
                for b in filtered:
                    rw = float(weights_table.get(b["rarity"], 1))
                    p_cnt = pantheon_counts.get(b["pantheon"], 0)
                    bias = 1.0 + min(
                        self.blessings_cfg["max_affinity_bias"],
                        p_cnt * self.blessings_cfg["affinity_bias_per_stack"],
                    )
                    cand_weights.append(rw * bias)
                pick = self.rng.choices(filtered, weights=cand_weights, k=1)[0]
                chosen.append(pick)
                used_ids.add(pick["id"])
            return chosen

        def trigger_blessing(wave_num: int, count: int, min_rarity: Optional[str] = None, ws: Optional[WaveSummary] = None) -> None:
            if not strategy.allow_blessings:
                return
            options = roll_blessing_options(wave_num, count, min_rarity)
            pick = strategy.pick_blessing(options, blessing_stacks)
            if pick:
                blessing_stacks[pick["id"]] = blessing_stacks.get(pick["id"], 0) + 1
                pantheon_counts[pick["pantheon"]] = pantheon_counts.get(pick["pantheon"], 0) + 1
                blessings_taken_names.append(f"{pick['name']}({pick['rarity']})")
                if ws:
                    ws.blessings_gained += 1

        def create_equipment(rarity_id: str) -> Equipment:
            r_cfg = self.rarity_by_id[rarity_id]
            affix_pool = self.equips_cfg["affix_pool"]
            chosen_affixes = self.rng.sample(affix_pool, k=min(r_cfg["affix_count"], len(affix_pool)))
            affixes: Dict[str, float] = {}
            for af in chosen_affixes:
                val = self.rng.uniform(af["min"], af["max"]) * r_cfg["stat_mult"]
                affixes[af["id"]] = round(val, 4)

            unique_id = None
            unique_name = None
            is_growth = False
            stat_per_level: Dict[str, float] = {}
            if rarity_id == "orange":
                u = self.rng.choice(self.equips_cfg["orange_uniques"])
                unique_id = u["id"]
                unique_name = u["name"]
                is_growth = bool(u.get("is_growth_equip", False))
                stat_per_level = dict(u.get("stat_per_level", {}))
                for k, v in u["bonus_effects"].items():
                    affixes[k] = affixes.get(k, 0.0) + float(v)

            return Equipment(
                uid=next_uid(),
                rarity=rarity_id,
                rarity_order=r_cfg["order"],
                affixes=affixes,
                unique_id=unique_id,
                unique_name=unique_name,
                is_growth_equip=is_growth,
                stat_per_level=stat_per_level,
            )

        def handle_equipment_drop(rarity_id: str, ws: WaveSummary, g_mods: Dict[str, float]) -> None:
            nonlocal total_equips_dropped, total_equips_merged, highest_rarity_order, dust
            eq = create_equipment(rarity_id)
            total_equips_dropped += 1
            ws.equips_dropped += 1
            if eq.rarity_order > highest_rarity_order:
                highest_rarity_order = eq.rarity_order

            target_tower = strategy.should_equip(eq, towers)
            if target_tower is not None:
                if len(target_tower.equips) < target_tower.equip_slots:
                    target_tower.equips.append(eq)
                else:
                    weakest = min(target_tower.equips, key=lambda e: e.power_score())
                    target_tower.equips.remove(weakest)
                    target_tower.equips.append(eq)
                    inventory.append(weakest)
            else:
                inventory.append(eq)

            merge_req = self.equips_cfg["merge_rules"]["merge_count_required"]
            great_chance = self.equips_cfg["merge_rules"]["great_success_chance"] + g_mods.get("merge_great_bonus", 0.0)
            merged = True
            while merged:
                merged = False
                for order_idx in range(0, 5):
                    same_tier = [item for item in inventory if item.rarity_order == order_idx]
                    if len(same_tier) >= merge_req:
                        for item in same_tier[:merge_req]:
                            inventory.remove(item)
                        next_order = order_idx + 1
                        if next_order < 5 and self.rng.random() < great_chance:
                            next_order += 1
                        new_rarity_id = self.rarity_by_order[next_order]["id"]
                        new_eq = create_equipment(new_rarity_id)
                        total_equips_merged += 1
                        ws.equips_merged += 1
                        if new_eq.rarity_order > highest_rarity_order:
                            highest_rarity_order = new_eq.rarity_order

                        t_target = strategy.should_equip(new_eq, towers)
                        if t_target is not None:
                            if len(t_target.equips) < t_target.equip_slots:
                                t_target.equips.append(new_eq)
                            else:
                                weakest = min(t_target.equips, key=lambda e: e.power_score())
                                t_target.equips.remove(weakest)
                                t_target.equips.append(new_eq)
                                inventory.append(weakest)
                        else:
                            inventory.append(new_eq)
                        merged = True
                        break

            cap = self.equips_cfg["merge_rules"]["inventory_capacity"]
            while len(inventory) > cap:
                inventory.sort(key=lambda e: e.power_score())
                dump = inventory.pop(0)
                dust += self.rarity_by_id[dump.rarity]["salvage_dust"]

        def build_or_upgrade_loop() -> None:
            nonlocal gold
            for _ in range(10):
                action = strategy.decide_build_or_upgrade(
                    gold, towers, int(self.rules["max_tower_slots"]), self.tower_templates, self.upgrade_rules
                )
                if not action:
                    break
                act_type, target_id = action
                if act_type == "build":
                    tpl = self.tower_templates[target_id]
                    if gold >= tpl["cost"]:
                        gold -= tpl["cost"]
                        bsr = tpl["base_stats_range"]
                        grr = tpl["growth_rates_range"]
                        towers.append(
                            Tower(
                                uid=next_uid(),
                                template_id=tpl["id"],
                                name=tpl["name"],
                                role=tpl["role"],
                                cost=tpl["cost"],
                                tier=tpl.get("tier", "main"),
                                archetype=tpl.get("archetype", ""),
                                attack_type=tpl.get("attack_type", "normal"),
                                strength=round(self.rng.uniform(bsr["str"][0], bsr["str"][1]), 2),
                                agility=round(self.rng.uniform(bsr["agi"][0], bsr["agi"][1]), 2),
                                spirit=round(self.rng.uniform(bsr["spi"][0], bsr["spi"][1]), 2),
                                constitution=round(self.rng.uniform(bsr["con"][0], bsr["con"][1]), 2),
                                growth_rates={
                                    k: round(self.rng.uniform(grr[k][0], grr[k][1]), 2)
                                    for k in ("str", "agi", "spi", "con")
                                },
                                base_atk=tpl["base_atk"],
                                attack_speed=tpl["attack_speed"],
                                bounce_times=tpl["bounce_times"],
                                shell_damage_multiplier=tpl["shell_damage_multiplier"],
                                crit_chance=tpl["crit_chance"],
                                crit_mult=tpl["crit_mult"],
                                slow_pct=tpl["slow_pct"],
                                burn_dps=tpl["burn_dps"],
                                armor_shred_aura=tpl.get("armor_shred_aura", 0.0),
                                speed_aura=tpl.get("speed_aura", 0.0),
                                equip_slots=tpl["base_equip_slots"],
                            )
                        )
                elif act_type == "upgrade":
                    t_uid = int(target_id)
                    t = next((tw for tw in towers if tw.uid == t_uid), None)
                    if t and t.star < self.upgrade_rules["max_star"]:
                        cost = int(t.cost * self.upgrade_rules["cost_multiplier_per_star"] * t.star)
                        if gold >= cost:
                            gold -= cost
                            t.star += 1
                            s_mult = float(self.unit_lvl_rules["star_up_growth_mult"])
                            t.strength += t.growth_rates.get("str", 1.0) * s_mult
                            t.agility += t.growth_rates.get("agi", 1.0) * s_mult
                            t.spirit += t.growth_rates.get("spi", 1.0) * s_mult
                            t.constitution += t.growth_rates.get("con", 1.0) * s_mult
                            if t.star == 3:
                                t.equip_slots = self.tower_templates[t.template_id]["star3_equip_slots"]
                                if t.bounce_times > 0:
                                    t.bounce_times += self.upgrade_rules["star3_bounce_bonus"]
                                if t.shell_damage_multiplier > 1.0:
                                    t.shell_damage_multiplier += self.upgrade_rules["star3_shell_mult_bonus"]

        def spawn_monster(wave_cfg: dict, g_mods: Dict[str, float], is_elite: bool = False, boss_cfg: Optional[dict] = None) -> Monster:
            shell_suppress = 1.0 - min(0.5, g_mods.get("enemy_shell_suppress_pct", 0.0))
            if boss_cfg:
                return Monster(
                    uid=next_uid(),
                    name=boss_cfg["name"],
                    hp=float(boss_cfg["hp"]),
                    max_hp=float(boss_cfg["hp"]),
                    armor_amount=float(boss_cfg["armor"]),
                    armor_shell=float(boss_cfg["hp"]) * 0.25 * shell_suppress,
                    shield=0.0,
                    magic_resistance=0.20,
                    gold=int(boss_cfg["gold_reward"]),
                    pop_weight=int(boss_cfg["population_weight"]),
                    armor_type="hero",
                    is_boss=True,
                    boss_cfg=boss_cfg,
                    summon_timer=float(boss_cfg["summon_interval"]),
                    shield_timer=float(boss_cfg["shield_interval"]),
                    jam_timer=float(boss_cfg["jam_interval"]),
                )
            affixes = []
            if wave_cfg["affixes"]:
                if is_elite:
                    affixes = list(wave_cfg["affixes"])
                elif self.rng.random() < 0.25:
                    affixes = [self.rng.choice(wave_cfg["affixes"])]
            hp = float(wave_cfg["hp"]) * (3.2 if is_elite else 1.0)
            armor = float(wave_cfg["armor"]) + (20.0 if "armored" in affixes else 0.0)
            shell = float(wave_cfg.get("shell", 0.0)) * (2.2 if is_elite else 1.0) * shell_suppress
            shield = float(wave_cfg.get("shield", 0.0)) * (2.0 if is_elite else 1.0)
            return Monster(
                uid=next_uid(),
                name="精英怪" if is_elite else "普通怪",
                hp=hp,
                max_hp=hp,
                armor_amount=armor,
                armor_shell=shell,
                shield=shield,
                magic_resistance=float(wave_cfg.get("magic_res", 0.0)),
                gold=int(wave_cfg["gold"] * (4 if is_elite else 1)),
                pop_weight=2 if is_elite else 1,
                armor_type="hero" if is_elite else wave_cfg.get("armor_type", "normal"),
                is_elite=is_elite,
                affixes=affixes,
            )

        def apply_damage_resolver(
            target: Monster,
            raw_damage: float,
            is_skill: bool,
            shell_mult: float,
            g_mods: Dict[str, float],
            source_tower: Optional[Tower] = None,
        ) -> None:
            nonlocal gold
            if target.hp <= 0:
                return
            remaining = max(0.0, raw_damage)
            if is_skill:
                remaining *= 1.0 - max(0.0, min(1.0, target.magic_resistance))
            else:
                aura_shred = sum(t.armor_shred_aura * (1.0 + 0.25 * (t.star - 1)) for t in towers if t.jammed_timer <= 0.0)
                eff_armor = target.armor_amount - aura_shred
                armor_mode = self.rules["damage_formula"]["armor_mode"]
                if armor_mode == "wc3_pct":
                    floor_ratio = float(self.rules["damage_formula"].get("armor_min_damage_ratio", 0.15))
                    if eff_armor < 0.0:
                        remaining *= min(1.75, 2.0 - (0.94 ** abs(eff_armor)))
                    else:
                        ratio = max(floor_ratio, 1.0 / (1.0 + 0.06 * eff_armor))
                        remaining *= ratio
                elif armor_mode == "flat_with_floor":
                    eff_armor = max(0.0, eff_armor)
                    floor_ratio = float(self.rules["damage_formula"]["armor_min_damage_ratio"])
                    remaining = max(remaining * floor_ratio, remaining - eff_armor)
                else:
                    eff_armor = max(0.0, eff_armor)
                    remaining = max(0.0, remaining - eff_armor)

            if target.is_boss and target.enraged:
                remaining *= 0.45

            # 1. Armor shell layer
            if target.armor_shell > 0.0:
                s_mult = max(shell_mult, 0.001)
                shell_dmg = min(target.armor_shell, remaining * s_mult)
                target.armor_shell -= shell_dmg
                remaining = max(0.0, remaining - shell_dmg / s_mult)
                if shell_dmg > 0.0 and target.armor_shell <= 0.0:
                    # on_shell_broken mechanic hooks (no raw tower stat inflation)
                    extra_skill = g_mods.get("shell_broken_skill_dmg", 0.0)
                    if extra_skill > 0.0:
                        target.hp -= extra_skill * (1.0 - target.magic_resistance)
                    stun_dur = g_mods.get("shell_broken_stun", 0.0)
                    if stun_dur > 0.0:
                        dur = stun_dur * (1.0 - float(self.rules["damage_formula"]["boss_stun_resistance"]) if target.is_boss else 1.0)
                        target.stun_timer = max(target.stun_timer, dur)
                    gold += int(g_mods.get("shell_broken_gold", 0.0))

            # 2. Shield layer
            if target.shield > 0.0 and remaining > 0.0:
                absorbed = min(target.shield, remaining)
                target.shield -= absorbed
                remaining -= absorbed

            # 3. Health layer
            if remaining > 0.0:
                dealt = min(remaining, target.hp)
                target.hp -= dealt
                if source_tower:
                    source_tower.total_damage_dealt += dealt

        # --- Main Wave Loop ---
        for w_cfg in self.waves_cfg:
            w_num = int(w_cfg["wave"])
            ws = WaveSummary(wave=w_num)
            build_or_upgrade_loop()
            g_mods = get_global_mods()

            spawn_queue: List[Monster] = []
            normal_count = int(w_cfg["count"])
            elite_count = int(w_cfg["elites"])
            for i in range(normal_count):
                spawn_queue.append(spawn_monster(w_cfg, g_mods, is_elite=False))
            for i in range(elite_count):
                idx = min(len(spawn_queue), (i + 1) * max(1, normal_count // (elite_count + 1)))
                spawn_queue.insert(idx, spawn_monster(w_cfg, g_mods, is_elite=True))

            if w_cfg["boss_id"]:
                b_cfg = self.bosses_cfg[w_cfg["boss_id"]]
                ws.boss_name = b_cfg["name"]
                spawn_queue.insert(min(3, len(spawn_queue)), spawn_monster(w_cfg, g_mods, boss_cfg=b_cfg))

            spawn_interval = float(w_cfg["spawn_interval"])
            spawn_timer = 0.0
            wave_time = 0.0

            while spawn_queue or monsters:
                wave_time += dt
                total_time += dt
                g_mods = get_global_mods()

                spawn_timer -= dt
                while spawn_queue and spawn_timer <= 0.0:
                    monsters.append(spawn_queue.pop(0))
                    spawn_timer += spawn_interval

                cur_pop = sum(m.pop_weight for m in monsters)
                if cur_pop > ws.peak_population:
                    ws.peak_population = cur_pop
                if cur_pop > global_peak_pop:
                    global_peak_pop = cur_pop

                if cur_pop >= max_pop:
                    grace_timer += dt
                    if grace_timer >= grace_limit:
                        wave_summaries.append(ws)
                        return RunResult(
                            won=False,
                            fail_reason=f"第{w_num}波全屏人口超限({cur_pop}/{max_pop})超过{grace_limit}s",
                            final_wave=w_num,
                            total_kills=total_kills,
                            total_time=total_time,
                            peak_population=global_peak_pop,
                            blessings_taken=blessings_taken_names,
                            resonances_unlocked=resonances_unlocked,
                            equips_dropped=total_equips_dropped,
                            equips_merged=total_equips_merged,
                            highest_equip_rarity=self.rarity_by_order.get(highest_rarity_order, {"name": "无"})["name"],
                            wave_summaries=wave_summaries,
                        )
                else:
                    grace_timer = 0.0

                # Update Monsters (Burn DOT, slow armor erosion, regen, Boss skills)
                for m in list(monsters):
                    m.alive_time += dt
                    if m.stun_timer > 0.0:
                        m.stun_timer = max(0.0, m.stun_timer - dt)
                    if m.slow_pct > 0.0 and g_mods.get("slow_armor_erode_per_sec", 0.0) > 0.0:
                        m.armor_amount = max(0.0, m.armor_amount - g_mods["slow_armor_erode_per_sec"] * dt)
                    if m.burn_timer > 0.0:
                        m.burn_timer -= dt
                        burn_rate = 1.0 + g_mods.get("burn_tick_rate_mult", 0.0)
                        burn_dmg = m.burn_dps * burn_rate * dt
                        apply_damage_resolver(m, burn_dmg, is_skill=True, shell_mult=1.0, g_mods=g_mods)
                        if m.burn_timer <= 0.0:
                            m.burn_stacks = 0
                            m.burn_dps = 0.0
                    if "regen" in m.affixes and m.hp > 0:
                        if not (m.burn_stacks > 0 and g_mods.get("burn_blocks_regen", 0.0) > 0):
                            m.hp = min(m.max_hp, m.hp + m.max_hp * 0.025 * dt)

                    if m.is_boss and m.boss_cfg:
                        bc = m.boss_cfg
                        if not m.enraged and m.alive_time >= float(bc["enrage_seconds"]):
                            m.enraged = True
                        m.summon_timer -= dt
                        if m.summon_timer <= 0.0:
                            m.summon_timer = float(bc["summon_interval"]) * (0.35 if m.enraged else 1.0)
                            for _ in range(int(bc["summon_count"])):
                                monsters.append(
                                    Monster(
                                        uid=next_uid(),
                                        name="BOSS召唤怪",
                                        hp=float(bc["summon_hp"]),
                                        max_hp=float(bc["summon_hp"]),
                                        armor_amount=float(bc["armor"]) * 0.25,
                                        armor_shell=0.0,
                                        shield=0.0,
                                        magic_resistance=0.0,
                                        gold=2,
                                        pop_weight=1,
                                    )
                                )
                        if bc["shield_interval"] > 0:
                            m.shield_timer -= dt
                            if m.shield_timer <= 0.0:
                                m.shield_timer = float(bc["shield_interval"])
                                m.shield = m.max_hp * float(bc["shield_hp_pct"])
                        if bc["jam_interval"] > 0 and towers:
                            m.jam_timer -= dt
                            if m.jam_timer <= 0.0:
                                m.jam_timer = float(bc["jam_interval"])
                                jam_resist = min(0.80, g_mods.get("jam_resist_pct", 0.0))
                                jammed_targets = self.rng.sample(towers, k=min(int(bc["jam_count"]), len(towers)))
                                for jt in jammed_targets:
                                    con_resist = min(0.50, jt.constitution * float(self.stat_conv["jam_resist_per_con"]))
                                    jt.jammed_timer = float(bc["jam_duration"]) * max(0.2, 1.0 - jam_resist - con_resist)

                # Towers attack (stats come from Star + Level/4-Stats + Equipment + Speed Aura; Blessings alter Mechanics)
                global_speed_aura = sum(
                    tw.speed_aura * (1.0 + 0.25 * (tw.star - 1))
                    for tw in towers if tw.speed_aura > 0.0 and tw.jammed_timer <= 0.0
                )
                for t in towers:
                    if t.jammed_timer > 0.0:
                        t.jammed_timer = max(0.0, t.jammed_timer - dt)
                        continue
                    t.cooldown_timer -= dt
                    if t.cooldown_timer > 0.0 or not monsters:
                        continue

                    eq_stats: Dict[str, float] = {}
                    bonus_str, bonus_agi, bonus_spi, bonus_con = 0.0, 0.0, 0.0, 0.0
                    for eq in t.equips:
                        lvl_mult = float(self.growth_eq_rules["stat_mult_per_level"]) * (eq.level - 1) if eq.is_growth_equip else 0.0
                        mult = 1.0 + 0.10 * eq.refine_level + lvl_mult
                        for k, v in eq.affixes.items():
                            eq_stats[k] = eq_stats.get(k, 0.0) + v * mult
                        if eq.is_growth_equip and eq.level > 1:
                            bonus_str += eq.stat_per_level.get("str", 0.0) * (eq.level - 1)
                            bonus_agi += eq.stat_per_level.get("agi", 0.0) * (eq.level - 1)
                            bonus_spi += eq.stat_per_level.get("spi", 0.0) * (eq.level - 1)
                            bonus_con += eq.stat_per_level.get("con", 0.0) * (eq.level - 1)

                    eff_str = t.strength + bonus_str
                    eff_agi = t.agility + bonus_agi
                    eff_spi = t.spirit + bonus_spi
                    eff_con = t.constitution + bonus_con

                    star_atk_mult = 1.0 + (t.star - 1) * float(self.upgrade_rules["atk_bonus_per_star"])
                    star_spd_mult = 1.0 + (t.star - 1) * float(self.upgrade_rules["spd_bonus_per_star"])

                    base_with_str = t.base_atk + eff_str * float(self.stat_conv["atk_per_str"])
                    atk = base_with_str * star_atk_mult * (1.0 + eq_stats.get("atk_pct", 0.0))
                    spd = t.attack_speed * star_spd_mult * (1.0 + eq_stats.get("spd_pct", 0.0) + eff_agi * float(self.stat_conv["spd_pct_per_agi"]) + global_speed_aura)
                    t.cooldown_timer = 1.0 / max(0.2, spd)

                    crit_c = min(0.95, t.crit_chance + eq_stats.get("crit_chance", 0.0) + eff_agi * float(self.stat_conv["crit_per_agi"]))
                    crit_m = t.crit_mult + eq_stats.get("crit_mult", 0.0)
                    shell_mult = t.shell_damage_multiplier + g_mods.get("shell_mult_bonus", 0.0) + eff_con * float(self.stat_conv["shell_mult_per_con"])
                    spi_skill_mult = 1.0 + eff_spi * float(self.stat_conv["skill_pct_per_spi"])
                    bounces = t.bounce_times + int(g_mods.get("bounce_bonus", 0))
                    bounce_ratio = min(1.0, 0.65 + g_mods.get("bounce_dmg_ratio_bonus", 0.0))

                    alive_monsters = [m for m in monsters if m.hp > 0]
                    if not alive_monsters:
                        continue
                    if t.role in ("single_dps", "shell_breaker"):
                        alive_monsters.sort(key=lambda m: (0 if m.is_boss else 1, -m.armor_shell, -m.hp))
                    else:
                        alive_monsters.sort(key=lambda m: m.hp)

                    attack_counter[t.uid] = attack_counter.get(t.uid, 0) + 1
                    nth_stun = int(g_mods.get("nth_hit_stun", 0))

                    targets = alive_monsters[:1 + max(0, bounces)]
                    for idx, tgt in enumerate(targets):
                        if "swift" in tgt.affixes and tgt.stun_timer <= 0.0 and self.rng.random() < 0.15:
                            continue

                        dealt_mult = 1.0 + eq_stats.get("dmg_amp", 0.0)
                        if tgt.is_boss or tgt.is_elite:
                            dealt_mult += eq_stats.get("boss_dmg", 0.0)

                        is_crit = self.rng.random() < crit_c
                        c_mult = crit_m if is_crit else 1.0
                        chain_mult = 1.0 if idx == 0 else bounce_ratio
                        type_mult = self.damage_matrix.get(t.attack_type, {}).get(tgt.armor_type, 1.0)
                        raw_dmg = atk * dealt_mult * type_mult * c_mult * chain_mult * 1.25

                        apply_damage_resolver(tgt, raw_dmg, is_skill=False, shell_mult=shell_mult, g_mods=g_mods, source_tower=t)

                        # Primary hit (or bounce if thunder_godspeed)
                        if idx == 0 or g_mods.get("bounce_triggers_on_hit", 0.0) > 0:
                            crisis_boost = g_mods.get("crisis_slow_boost", 0.0) if cur_pop >= max_pop * 0.6 else 0.0
                            slow_val = max(t.slow_pct, g_mods.get("global_slow_pct", 0.0)) + crisis_boost
                            if slow_val > tgt.slow_pct:
                                tgt.slow_pct = min(float(self.rules["damage_formula"]["max_slow_pct"]), slow_val)

                            burn_add = (t.burn_dps + g_mods.get("burn_on_hit_dps", 0.0)) * spi_skill_mult
                            if burn_add > 0.0:
                                max_s = int(self.rules["damage_formula"]["burn_max_stacks"])
                                tgt.burn_stacks = min(max_s, tgt.burn_stacks + 1)
                                tgt.burn_dps = tgt.burn_stacks * (burn_add * 0.5 + 8.0)
                                tgt.burn_timer = float(self.rules["damage_formula"]["burn_duration"]) + g_mods.get("burn_duration_bonus", 0.0)

                            if idx == 0 and nth_stun > 0 and (attack_counter[t.uid] % nth_stun == 0):
                                dur = 0.7 * (1.0 - float(self.rules["damage_formula"]["boss_stun_resistance"]) if tgt.is_boss else 1.0)
                                tgt.stun_timer = max(tgt.stun_timer, dur)

                # Process deaths
                newly_spawned: List[Monster] = []
                for m in list(monsters):
                    if m.hp <= 0:
                        monsters.remove(m)
                        ws.kills += 1
                        total_kills += 1
                        effective_kill_progress += 1.0 + g_mods.get("kill_count_mult", 0.0)
                        gold += int(m.gold)

                        # Grant EXP to towers & growth equipment
                        exp_gain = float(
                            self.unit_lvl_rules["exp_per_boss_kill"] if m.is_boss
                            else (self.unit_lvl_rules["exp_per_elite_kill"] if m.is_elite else self.unit_lvl_rules["exp_per_normal_kill"])
                        )
                        if towers:
                            share_exp = exp_gain / max(1.0, len(towers) * 0.5)
                            for tw in towers:
                                if tw.level < int(self.unit_lvl_rules["max_level"]):
                                    tw.exp += share_exp
                                    req = float(self.unit_lvl_rules["base_exp_req"]) * (float(self.unit_lvl_rules["exp_growth_per_level"]) ** (tw.level - 1))
                                    while tw.exp >= req and tw.level < int(self.unit_lvl_rules["max_level"]):
                                        tw.exp -= req
                                        tw.level += 1
                                        tw.strength += tw.growth_rates.get("str", 1.0)
                                        tw.agility += tw.growth_rates.get("agi", 1.0)
                                        tw.spirit += tw.growth_rates.get("spi", 1.0)
                                        tw.constitution += tw.growth_rates.get("con", 1.0)
                                        req = float(self.unit_lvl_rules["base_exp_req"]) * (float(self.unit_lvl_rules["exp_growth_per_level"]) ** (tw.level - 1))
                                for eq in tw.equips:
                                    if eq.is_growth_equip and eq.level < int(self.growth_eq_rules["max_level"]):
                                        eq.exp += share_exp
                                        eq_req = float(self.growth_eq_rules["base_exp_req"]) * (float(self.growth_eq_rules["exp_growth_per_level"]) ** (eq.level - 1))
                                        while eq.exp >= eq_req and eq.level < int(self.growth_eq_rules["max_level"]):
                                            eq.exp -= eq_req
                                            eq.level += 1
                                            eq_req = float(self.growth_eq_rules["base_exp_req"]) * (float(self.growth_eq_rules["exp_growth_per_level"]) ** (eq.level - 1))

                        # Flame burn spread on kill
                        spread_n = int(g_mods.get("burn_spread_on_kill", 0))
                        if spread_n > 0 and m.burn_stacks > 0 and monsters:
                            for near in monsters[:spread_n]:
                                near.burn_stacks = min(int(self.rules["damage_formula"]["burn_max_stacks"]), near.burn_stacks + m.burn_stacks)
                                near.burn_dps = max(near.burn_dps, m.burn_dps)
                                near.burn_timer = float(self.rules["damage_formula"]["burn_duration"])

                        # Earth elite/boss kill cleanse jam
                        if (m.is_elite or m.is_boss) and g_mods.get("elite_kill_cleanse_jam", 0.0) > 0:
                            grace_timer = 0.0
                            for jt in towers:
                                jt.jammed_timer = 0.0

                        if "splitter" in m.affixes:
                            for _ in range(2):
                                newly_spawned.append(
                                    Monster(
                                        uid=next_uid(),
                                        name="分裂子怪",
                                        hp=m.max_hp * 0.30,
                                        max_hp=m.max_hp * 0.30,
                                        armor_amount=m.armor_amount * 0.5,
                                        armor_shell=0.0,
                                        shield=0.0,
                                        magic_resistance=m.magic_resistance,
                                        gold=1,
                                        pop_weight=1,
                                    )
                                )

                        if m.is_boss:
                            ws.boss_killed = True
                            trigger_blessing(w_num, int(self.rules["wave_pick_count"]), min_rarity="epic" if w_num >= 10 else "rare", ws=ws)
                            boss_drops = 2 if self.rng.random() < self.equips_cfg["drop_rules"]["boss_double_drop_chance"] else 1
                            for _ in range(boss_drops):
                                r_id = self._weighted_choice(self.equips_cfg["drop_rules"]["boss_rarity_weights"])
                                handle_equipment_drop(r_id, ws, g_mods)
                        elif m.is_elite:
                            r_id = self._weighted_choice(self.equips_cfg["drop_rules"]["elite_rarity_weights"])
                            handle_equipment_drop(r_id, ws, g_mods)
                        else:
                            base_rate = self.equips_cfg["drop_rules"]["normal_base_rate"] * (1.0 + g_mods.get("drop_rate_mult", 0.0))
                            if pity_misses >= self.equips_cfg["drop_rules"]["pity_threshold"]:
                                base_rate += self.equips_cfg["drop_rules"]["pity_bonus_per_miss"]
                            if self.rng.random() < base_rate:
                                pity_misses = 0
                                r_id = self._weighted_choice(self.equips_cfg["drop_rules"]["normal_rarity_weights"])
                                handle_equipment_drop(r_id, ws, g_mods)
                            else:
                                pity_misses += 1

                        while next_kill_idx < len(kill_thresholds) and effective_kill_progress >= kill_thresholds[next_kill_idx]:
                            next_kill_idx += 1
                            trigger_blessing(w_num, int(self.rules["kill_pick_count"]), ws=ws)

                        build_or_upgrade_loop()

                monsters.extend(newly_spawned)

            gold += int(self.rules["wave_clear_base_gold"]) + w_num * int(self.rules["wave_clear_per_wave_gold"])
            if w_num in self.rules["wave_blessing_triggers"]:
                trigger_blessing(w_num, int(self.rules["wave_pick_count"]), min_rarity="rare", ws=ws)

            ws.duration_seconds = round(wave_time, 1)
            ws.gold_end = gold
            wave_summaries.append(ws)
            if verbose:
                boss_tag = f" [BOSS:{ws.boss_name} {'击杀' if ws.boss_killed else ''}]" if ws.boss_name else ""
                print(
                    f"Wave {w_num:2d} | 击杀:{ws.kills:3d} | 峰值人口:{ws.peak_population:2d}/{max_pop} "
                    f"| 用时:{ws.duration_seconds:5.1f}s | 祝福+{ws.blessings_gained} | 掉装+{ws.equips_dropped}(合{ws.equips_merged}) "
                    f"| 金币:{gold:4d}{boss_tag}"
                )

        return RunResult(
            won=True,
            fail_reason=None,
            final_wave=len(self.waves_cfg),
            total_kills=total_kills,
            total_time=total_time,
            peak_population=global_peak_pop,
            blessings_taken=blessings_taken_names,
            resonances_unlocked=resonances_unlocked,
            equips_dropped=total_equips_dropped,
            equips_merged=total_equips_merged,
            highest_equip_rarity=self.rarity_by_order.get(highest_rarity_order, {"name": "无"})["name"],
            wave_summaries=wave_summaries,
        )
