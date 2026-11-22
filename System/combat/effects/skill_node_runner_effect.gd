extends EffectDefinition

@export var skill_logic_script: Script


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _SkillNodeRunnerRuntime.new(self)


class _SkillNodeRunnerRuntime extends EffectRuntime:
	var _def: EffectDefinition

	func _init(p_def: EffectDefinition) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var skill := ctx.source_snapshot.get("skill") as Skill
		var source_unit := ctx.get_source() as BaseUnit
		if not is_instance_valid(skill) or not is_instance_valid(source_unit):
			return
		var script_res: Script = _def.get(&"skill_logic_script") as Script
		if script_res == null:
			return
		var logic_node: Node = skill.get_meta(&"_logic_node") as Node if skill.has_meta(&"_logic_node") else null
		if not is_instance_valid(logic_node):
			logic_node = script_res.new() as Node
			if logic_node == null:
				return
			skill.add_child(logic_node)
			skill.set_meta(&"_logic_node", logic_node)
		var target_unit := ctx.get_target() as BaseUnit
		var sc := SkillContext.new(skill, target_unit, source_unit, ctx.target_pos)
		if logic_node.has_method(&"action"):
			logic_node.call(&"action", sc)
