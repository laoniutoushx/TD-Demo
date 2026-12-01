from dataclasses import dataclass, field
from typing import Dict, List, Optional


@dataclass
class Equipment:
    uid: int
    rarity: str
    rarity_order: int
    affixes: Dict[str, float]
    unique_id: Optional[str] = None
    unique_name: Optional[str] = None
    refine_level: int = 0
    is_growth_equip: bool = False
    level: int = 1
    exp: float = 0.0
    stat_per_level: Dict[str, float] = field(default_factory=dict)

    def power_score(self) -> float:
        mult = 1.0 + 0.10 * self.refine_level + (0.14 * (self.level - 1) if self.is_growth_equip else 0.0)
        score = sum(self.affixes.values()) * mult * 100.0
        if self.unique_id:
            score += 40.0
        if self.is_growth_equip:
            score += 20.0 + self.level * 5.0
        return score + self.rarity_order * 15.0


@dataclass
class Tower:
    uid: int
    template_id: str
    name: str
    role: str
    cost: int
    tier: str = "main"
    archetype: str = ""
    attack_type: str = "normal"
    star: int = 1
    level: int = 1
    exp: float = 0.0
    # Four core attributes: 力量(str), 敏捷(agi), 灵性(spi), 根骨(con)
    strength: float = 5.0
    agility: float = 5.0
    spirit: float = 5.0
    constitution: float = 5.0
    growth_rates: Dict[str, float] = field(default_factory=dict)

    base_atk: float = 20.0
    attack_speed: float = 1.0
    bounce_times: int = 0
    shell_damage_multiplier: float = 1.0
    crit_chance: float = 0.1
    crit_mult: float = 1.5
    slow_pct: float = 0.0
    burn_dps: float = 0.0
    armor_shred_aura: float = 0.0
    speed_aura: float = 0.0
    equip_slots: int = 2
    equips: List[Equipment] = field(default_factory=list)
    cooldown_timer: float = 0.0
    jammed_timer: float = 0.0
    total_damage_dealt: float = 0.0


@dataclass
class Monster:
    uid: int
    name: str
    hp: float
    max_hp: float
    armor_amount: float
    armor_shell: float
    shield: float
    magic_resistance: float
    gold: int
    pop_weight: int
    armor_type: str = "normal"
    is_elite: bool = False
    is_boss: bool = False
    affixes: List[str] = field(default_factory=list)
    burn_dps: float = 0.0
    burn_stacks: int = 0
    burn_timer: float = 0.0
    slow_pct: float = 0.0
    stun_timer: float = 0.0
    alive_time: float = 0.0
    # Boss fields
    boss_cfg: Optional[dict] = None
    summon_timer: float = 0.0
    shield_timer: float = 0.0
    jam_timer: float = 0.0
    enraged: bool = False


@dataclass
class WaveSummary:
    wave: int
    kills: int = 0
    peak_population: int = 0
    duration_seconds: float = 0.0
    blessings_gained: int = 0
    equips_dropped: int = 0
    equips_merged: int = 0
    gold_end: int = 0
    boss_name: Optional[str] = None
    boss_killed: bool = False


@dataclass
class RunResult:
    won: bool
    fail_reason: Optional[str]
    final_wave: int
    total_kills: int
    total_time: float
    peak_population: int
    blessings_taken: List[str]
    resonances_unlocked: List[str]
    equips_dropped: int
    equips_merged: int
    highest_equip_rarity: str
    wave_summaries: List[WaveSummary]