extends SceneTree

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var res_unit := load("res://Unit/turret/resources/jingwei_armed_v004.tres")
	if res_unit == null:
		push_error("Failed to load TurretResource jingwei_armed_v004.tres")
		quit(1)
		return
	var res_skill := load("res://System/skill_system/resources/building/build_jingwei_armed_v004.tres")
	if res_skill == null or res_skill.ability_definition == null:
		push_error("Failed to load SkillMetaResource build_jingwei_armed_v004.tres or missing ability_definition")
		quit(2)
		return
	var packed: PackedScene = load("res://Unit/turret/scenes/jingwei_armed_v004.tscn")
	if packed == null:
		push_error("Failed to load scene jingwei_armed_v004.tscn")
		quit(3)
		return

	var inst := packed.instantiate()
	var skeletons := inst.find_children("*", "Skeleton3D", true, false)
	var players := inst.find_children("*", "AnimationPlayer", true, false)
	var meshes := inst.find_children("*", "MeshInstance3D", true, false)

	var skel: Skeleton3D = skeletons[0] as Skeleton3D if skeletons.size() > 0 else null
	var ap: AnimationPlayer = players[0] as AnimationPlayer if players.size() > 0 else null
	var bone_count: int = skel.get_bone_count() if skel != null else 0
	var has_weapon_r: bool = skel.find_bone("Weapon_R") >= 0 if skel != null else false
	var has_feather: bool = skel.find_bone("Spear_Feather_02") >= 0 if skel != null else false
	var anims: PackedStringArray = ap.get_animation_list() if ap != null else PackedStringArray()

	print("JINGWEI_GODOT_SMOKE:")
	print("  meshes=", meshes.size(), " skeletons=", skeletons.size(), " bones=", bone_count)
	print("  Weapon_R=", has_weapon_r, " Spear_Feather_02=", has_feather)
	print("  animations(", anims.size(), ")=", Array(anims))

	inst.free()
	if bone_count != 79 or not has_weapon_r or not has_feather or anims.size() < 10:
		push_error("Jingwei smoke validation failed!")
		quit(4)
		return
	print("JINGWEI_TD_DEMO_IMPORT_OK")
	quit(0)
