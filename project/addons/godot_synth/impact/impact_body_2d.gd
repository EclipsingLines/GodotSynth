extends RigidBody2D
## A RigidBody2D that sounds when it is hit, through a [SynthImpactSounder].
##
## To keep your own body script, copy the two functions into it.

## Settings of the sound. Empty: the first SynthImpactSounder child, or a new
## one with default settings.
@export var sounder: SynthImpactSounder


func _ready() -> void:
	# Without this the physics server reports no contacts.
	contact_monitor = true
	max_contacts_reported = maxi(max_contacts_reported, 4)
	if sounder == null:
		for child in get_children():
			if child is SynthImpactSounder:
				sounder = child
				break
	if sounder == null:
		sounder = SynthImpactSounder.new()
		add_child(sounder)


func _integrate_forces(state: PhysicsDirectBodyState2D) -> void:
	var impulse := 0.0
	for i in state.get_contact_count():
		impulse += state.get_contact_impulse(i).length()
	sounder.report(impulse, state.step, 40.0, 800.0)
