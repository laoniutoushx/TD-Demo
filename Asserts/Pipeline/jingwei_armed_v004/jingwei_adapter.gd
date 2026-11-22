extends "res://Unit/turret/scenes/turret.gd"
## Jingwei Armed v004 (79 bones: 54 body+fingers + 12 cloak wings + 8 skirt + Weapon_R + 4 spear ornaments)

@export var hand_bone: StringName = &"Weapon_R"
@export var socket_offset := Vector3(0.0, 1.05, 0.0) # Spearhead tip along Weapon_R bone (+Y)

func _configure_materials() -> void:
	for child in $Pivot.find_children("*", "MeshInstance3D", true, false):
		var mesh: MeshInstance3D = child as MeshInstance3D
		if mesh == null or mesh.mesh == null:
			continue
		for idx in mesh.mesh.get_surface_count():
			var mat: Material = mesh.mesh.surface_get_material(idx)
			if mat == null:
				continue
			var inst: Material = mat.duplicate() as Material
			if inst is StandardMaterial3D:
				var sm := inst as StandardMaterial3D
				if mat.resource_name == "Mat_Cloak_Feathers":
					sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
					sm.alpha_scissor_threshold = 0.35
					sm.cull_mode = BaseMaterial3D.CULL_DISABLED
			mesh.set_surface_override_material(idx, inst)

func _ready() -> void:
	_configure_materials()
	turret_top = $Pivot
	hud = $Hud

	var skeletons := $Pivot.find_children("*", "Skeleton3D", true, false)
	if skeletons.size() != 1:
		push_error("Jingwei v004 must have exactly one Skeleton3D")
		return
	var skeleton: Skeleton3D = skeletons[0]

	var target_bone := hand_bone
	if target_bone == &"" or skeleton.find_bone(target_bone) < 0:
		target_bone = &"RightHand"
	if skeleton.find_bone(target_bone) < 0:
		push_error("Jingwei v004 missing Weapon_R / RightHand bone")
		return

	var attachment := BoneAttachment3D.new()
	attachment.name = "SpearTipSocket"
	skeleton.add_child(attachment)
	attachment.bone_name = target_bone

	var marker := $FirePosCmp
	marker.reparent(attachment, false)
	marker.position = socket_offset
	fire_poses = [marker]

	var players := $Pivot.find_children("*", "AnimationPlayer", true, false)
	if players.size() != 1:
		push_error("Jingwei v004 must have exactly one AnimationPlayer")
		return
	var player: AnimationPlayer = players[0]
	animation_player_path = get_path_to(player)
	health_anchor_path = NodePath("HealthAnchor")

	for clip in ["idle", "walk", "run", "unarmed_idle", "attack_normal", "attack_special", "death", "spell", "sword_and_shield_slash", "standing_torch_melee_attack_stab"]:
		if player.has_animation(clip):
			player.get_animation(clip).loop_mode = (
				Animation.LOOP_LINEAR
				if clip in ["idle", "walk", "run", "unarmed_idle"]
				else Animation.LOOP_NONE
			)

	super._ready()
	_ap = player
	ap = _ap
	animation_player_path = get_path_to(_ap)
	health_anchor_path = NodePath("HealthAnchor")
	get_animation_controller().bind_unit(self, _ap, _at)
	refresh_selection_bounds()
