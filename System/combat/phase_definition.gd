class_name PhaseDefinition
extends Resource

@export var phase_id: StringName
@export var on_enter: Array[EffectDefinition] = []
@export var sustained: Array[EffectDefinition] = []
@export var on_exit: Array[EffectDefinition] = []
## Executed only when this phase terminates due to cancel/interrupt/session-reset (not normal transitions).
@export var on_cancel: Array[EffectDefinition] = []
@export var transitions: Array[TransitionDefinition] = []
@export var max_duration: float = 0.0
@export var timeout_target: StringName = &""
@export var cues: Array[PresentationDefinition] = []
@export var transfers_to_world_scope: bool = false
## When AbilityDefinition.charge_on_accept is false, explicitly marks the phase that commits skill cost.
@export var commits_cost: bool = false
