import random
from typing import List, Optional, Tuple
from .models import Equipment, Tower


class BaseStrategy:
    name: str = "balanced"
    preferred_pantheon: Optional[str] = None
    allow_blessings: bool = True

    def decide_build_or_upgrade(
        self, gold: int, towers: List[Tower], max_slots: int, tower_templates: dict, upgrade_rules: dict
    ) -> Optional[Tuple[str, str]]:
        """Build balanced main+support lineup, then prioritize upgrading MAIN towers."""
        desired_order = [
            "jiu_xiao_thunder", "zhu_xian_crossbow", "xuan_ming_array", "ba_gua_aura",
            "jiu_xiao_thunder", "tai_ji_stele", "zhen_yue_cannon", "nan_ming_furnace",
            "zhu_xian_crossbow", "jiu_xiao_thunder", "zhen_yue_cannon", "zhu_xian_crossbow",
        ]
        if len(towers) < min(8, max_slots):
            next_id = desired_order[len(towers)]
            tpl = tower_templates[next_id]
            cur_cnt = sum(1 for tw in towers if tw.template_id == next_id)
            if cur_cnt < tpl.get("max_instance_count", 99) and gold >= tpl["cost"]:
                return ("build", next_id)
            return None

        # Prioritize upgrading MAIN towers first; support towers stay 1-2 stars unless excess gold
        upgradable = [t for t in towers if t.star < upgrade_rules["max_star"]]
        if upgradable and (len(towers) >= max_slots or random.random() < 0.65):
            upgradable.sort(key=lambda t: (0 if t.tier == "main" else 1, t.star))
            target = upgradable[0]
            cost = int(target.cost * upgrade_rules["cost_multiplier_per_star"] * target.star)
            if gold >= cost:
                return ("upgrade", str(target.uid))

        if len(towers) < max_slots:
            for offset in range(len(desired_order)):
                cand_id = desired_order[(len(towers) + offset) % len(desired_order)]
                tpl = tower_templates[cand_id]
                cur_cnt = sum(1 for tw in towers if tw.template_id == cand_id)
                if cur_cnt < tpl.get("max_instance_count", 99) and gold >= tpl["cost"]:
                    return ("build", cand_id)

        return None

    def pick_blessing(self, options: List[dict], current_blessings: dict) -> Optional[dict]:
        if not self.allow_blessings or not options:
            return None
        rarity_score = {"common": 1, "rare": 2, "epic": 3, "legendary": 4}
        def score(b: dict) -> float:
            s = rarity_score.get(b["rarity"], 1) * 10.0
            if self.preferred_pantheon and b["pantheon"] == self.preferred_pantheon:
                s += 25.0
            if current_blessings.get(b["id"], 0) > 0:
                s += 5.0
            return s
        return max(options, key=score)

    def should_equip(self, eq: Equipment, towers: List[Tower]) -> Optional[Tower]:
        """Prioritize MAIN towers for high-tier & growth equipment."""
        if not towers:
            return None
        sorted_towers = sorted(
            towers,
            key=lambda t: (0 if t.tier == "main" else 1, -t.star),
        )
        for t in sorted_towers:
            if len(t.equips) < t.equip_slots:
                return t
        best_target = None
        best_gain = 0.0
        for t in sorted_towers:
            weakest = min(t.equips, key=lambda e: e.power_score())
            gain = eq.power_score() - weakest.power_score()
            if gain > best_gain:
                best_gain = gain
                best_target = t
        return best_target


class NoBlessingBaselineStrategy(BaseStrategy):
    name = "no_blessing_baseline"
    allow_blessings = False


class FlameAOEStrategy(BaseStrategy):
    name = "flame_aoe"
    preferred_pantheon = "flame"


class ThunderSpeedStrategy(BaseStrategy):
    name = "thunder_speed"
    preferred_pantheon = "thunder"


class FrostCritStrategy(BaseStrategy):
    name = "frost_crit"
    preferred_pantheon = "frost"


STRATEGIES = {
    "balanced": BaseStrategy,
    "no_blessing_baseline": NoBlessingBaselineStrategy,
    "flame_aoe": FlameAOEStrategy,
    "thunder_speed": ThunderSpeedStrategy,
    "frost_crit": FrostCritStrategy,
}
