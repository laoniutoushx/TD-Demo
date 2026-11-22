class_name TurretResource extends BaseUnitResource

enum TargetingMode { LEGACY, FIRST, NEAREST }

@export var targeting_mode: TargetingMode = TargetingMode.LEGACY
@export_range(0.001, 10.0, 0.001, "or_greater") var shell_damage_multiplier := 1.0


@export var on_primary_hit_buff: BuffDefinition
