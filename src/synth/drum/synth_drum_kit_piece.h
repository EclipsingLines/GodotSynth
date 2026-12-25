#ifndef SYNTH_DRUM_KIT_PIECE_H
#define SYNTH_DRUM_KIT_PIECE_H

#include "../core/modulated_parameter.h"
#include "../core/synth_configuration.h"
#include <godot_cpp/classes/resource.hpp>

namespace godot {

// One drum of a SynthDrumKitConfiguration: a sound and the note that plays it.
class SynthDrumKitPiece : public Resource {
	GDCLASS(SynthDrumKitPiece, Resource)

private:
	Ref<SynthConfiguration> configuration;
	int key = 36;
	int play_note = -1;
	int choke_group = 0;
	bool enabled = true;
	// What "piece<i>.volume" (a linear gain) and "piece<i>.pan" move, and what
	// volume_db and pan are read from, so that each is one value.
	Ref<ModulatedParameter> volume;
	Ref<ModulatedParameter> pan;

protected:
	static void _bind_methods();

public:
	static constexpr float MIN_VOLUME_DB = -80.0f;
	static constexpr float MAX_VOLUME_DB = 24.0f;
	static constexpr int CHOKE_GROUPS = 16;

	SynthDrumKitPiece();

	void set_configuration(const Ref<SynthConfiguration> &p_configuration);
	Ref<SynthConfiguration> get_configuration() const { return configuration; }
	void set_key(int p_key);
	int get_key() const { return key; }
	void set_play_note(int p_note);
	int get_play_note() const { return play_note; }
	void set_volume_db(float p_db);
	float get_volume_db() const;
	void set_pan(float p_pan);
	float get_pan() const { return pan->get_base_value(); }
	void set_choke_group(int p_group);
	int get_choke_group() const { return choke_group; }
	void set_enabled(bool p_enabled);
	bool is_enabled() const { return enabled; }

	// The note the sound is played at: play_note, or the sound's own.
	float get_sounding_note() const;

	Ref<ModulatedParameter> get_volume_parameter() const { return volume; }
	Ref<ModulatedParameter> get_pan_parameter() const { return pan; }
};

} // namespace godot

#endif // SYNTH_DRUM_KIT_PIECE_H
