extends "res://Asserts/Pipeline/jingwei_armed_v004/jingwei_adapter.gd"


func _ready() -> void:
	max_health = 20.0
	base_max_health = max_health
	move_speed = 10.0
	base_move_speed = move_speed
	attack_speed = 100.0
	base_attack_rate = attack_rate
	unit_growth_factor = 1.0
	if SOS.main.level_controller.prototype_active:
		var template := skill_metas[0]
		var prototype_skills: Array[SkillMetaResource] = []
		for id in ["prototype_repeater", "prototype_shell_cannon", "prototype_ember_tower"]:
			var tower := load("res://Unit/turret/resources/%s.tres" % id) as TurretResource
			var build := template.duplicate() as SkillMetaResource
			build.code = id
			build.title = tower.title
			build.mana_cost = 0.0
			build.building_res = tower
			build.building_scene = tower.model_path
			prototype_skills.append(build)
		skill_metas = prototype_skills
	super._ready()
