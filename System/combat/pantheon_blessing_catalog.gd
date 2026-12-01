class_name PantheonBlessingCatalog
extends RefCounted

const ContentRegistryScript = preload("res://System/combat/content_registry.gd")


static func build_cards() -> Array[TacticalCardDefinition]:
	return ContentRegistryScript.get_blessings()


static func build_resonances() -> Array[SynergyDefinition]:
	return ContentRegistryScript.get_resonances()


static func install_into(battle_ctx) -> void:
	if battle_ctx == null:
		return
	battle_ctx.draft.register_cards(build_cards())
	for syn in build_resonances():
		battle_ctx.synergies.register_definition(syn)
