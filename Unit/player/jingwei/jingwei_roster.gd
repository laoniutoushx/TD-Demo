extends RefCounted

const TOWERS := [
	"res://Unit/turret/resources/jingwei_lightning.tres",
	"res://Unit/turret/resources/jingwei_storm.tres",
	"res://Unit/turret/resources/jingwei_ice.tres",
	"res://Unit/turret/resources/jingwei_fire.tres",
	"res://Unit/turret/resources/jingwei_stars.tres",
	"res://Unit/turret/resources/jingwei_blade.tres",
	"res://Unit/turret/resources/jingwei_tide.tres",
	"res://Unit/turret/resources/jingwei_volley.tres",
	"res://Unit/turret/resources/jingwei_arcane.tres",
	"res://Unit/turret/resources/jingwei_shadow.tres",
	"res://Unit/turret/resources/jingwei_curse.tres",
	"res://Unit/turret/resources/jingwei_time.tres",
	"res://Unit/turret/resources/jingwei_guard.tres",
	"res://Unit/turret/resources/jingwei_ward.tres",
	"res://Unit/turret/resources/jingwei_heal.tres",
	"res://Unit/turret/resources/jingwei_frenzy.tres",
]


static func grant_to(builder: BaseUnit) -> void:
	builder.set_meta(&"jingwei_roster", true)
	for path in TOWERS:
		var tower := load(path) as TurretResource
		SystemUtil.skill_system.grant_build_tower(builder, tower)
