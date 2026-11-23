extends Node3D

@onready var ribbon_trail: GPUParticles3D = $IceSpikeCore2/RibbonTrail
@onready var outer_mist_trail: GPUParticles3D = $IceSpikeCore2/OuterMistTrail
@onready var frost_wake: GPUParticles3D = $IceSpikeCore2/FrostWakeParticles
@onready var snow_flake: GPUParticles3D = $IceSpikeCore2/SnowFlake

func _ready() -> void:
	reset_effect()

func reset_effect() -> void:
	for p in [ribbon_trail, outer_mist_trail, frost_wake, snow_flake]:
		if is_instance_valid(p):
			p.restart()
			p.emitting = true
