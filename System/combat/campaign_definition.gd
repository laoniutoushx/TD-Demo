class_name CampaignDefinition
extends Resource

@export var campaign_id: StringName = &""
@export var title: String = ""
@export var stage_id: int = 1
@export var level_code: String = "level1"
@export var loop_enemy_path: bool = false
@export var boss_loop_path: bool = true
@export var starting_gold: int = 240
@export var base_life: int = 30
@export var max_population: int = 50
@export var grace_seconds: float = 5.0
@export var auto_start_waves: bool = true
@export var opening_wave_delay: float = 6.0
@export var wave_auto_interval: float = 12.0
@export_range(0.0, 1.0) var bounce_damage_retention: float = 0.65
@export_range(0.0, 1.0, 0.01) var enemy_aura_chance: float = 0.0
@export var enemy_aura_min_wave: int = 2
@export var unlock_next_stage: bool = true
@export var unlock_stage_ids: Array[int] = []
@export var first_clear_unlock_towers: Array[StringName] = []
@export var first_clear_achievement_id: String = ""
@export var first_clear_achievement_title: String = ""
@export var towers: Array[TurretResource] = []
@export var bosses: Array[EnemyResource] = []
@export var waves: Array[WaveResource] = []
