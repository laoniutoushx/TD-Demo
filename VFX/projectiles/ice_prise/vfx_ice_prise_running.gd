extends Node3D

@onready var ribbon_trail: Trail3D = $IceSpikeCore2/RibbonTrail
@onready var outer_mist_trail: Trail3D = $IceSpikeCore2/OuterMistTrail
@onready var frost_wake: GPUParticles3D = $IceSpikeCore2/FrostWakeParticles
@onready var snow_flake: GPUParticles3D = $IceSpikeCore2/SnowFlake

func _ready() -> void:
	reset_effect()

func reset_effect() -> void:
	for trail in [ribbon_trail, outer_mist_trail]:
		trail.clear()
		trail.emitting = true
	for p in [frost_wake, snow_flake]:
		if is_instance_valid(p):
			p.restart()
			p.emitting = true
