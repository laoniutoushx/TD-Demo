class_name EnemySpawnerResource
extends Resource


@export var enemy_res_name: String
@export var enemy_resource: EnemyResource = null
@export var spawn_start_delay: float = 0.0	# current spawn start delay second
@export var spawn_interval: float = 2.0	# per unit generate delay second
@export var enemy_amount: int = 10
