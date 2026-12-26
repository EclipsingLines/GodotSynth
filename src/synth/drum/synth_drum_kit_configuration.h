#ifndef SYNTH_DRUM_KIT_CONFIGURATION_H
#define SYNTH_DRUM_KIT_CONFIGURATION_H

#include "../core/synth_configuration.h"
#include "synth_drum_kit_piece.h"
#include <godot_cpp/variant/typed_array.hpp>

namespace godot {

// A drum kit as one sound: the note picks the piece.
class SynthDrumKitConfiguration : public SynthConfiguration {
	GDCLASS(SynthDrumKitConfiguration, SynthConfiguration)

private:
	TypedArray<SynthDrumKitPiece> pieces;
	mutable bool warned = false;

	void warn_if_too_many() const;

protected:
	static void _bind_methods();

public:
	bool uses_tuning() const override { return false; }
	static constexpr int MAX_PIECES = 32;

	void set_pieces(const TypedArray<SynthDrumKitPiece> &p_pieces);
	TypedArray<SynthDrumKitPiece> get_pieces() const { return pieces; }
	// Pieces that count: the first MAX_PIECES entries.
	int get_piece_count() const { return MIN((int)pieces.size(), (int)MAX_PIECES); }
	Ref<SynthDrumKitPiece> get_piece(int p_index) const { return pieces[p_index]; }

	virtual Ref<ModulatedParameter> resolve_sound_parameter(const String &p_name) override;
	virtual Ref<AudioStreamGeneratorEngine> create_engine() const override;

	// "piece<i>.<rest>": returns true and fills r_index and r_rest.
	static bool parse_piece_name(const String &p_name, int &r_index, String &r_rest);
};

} // namespace godot

#endif // SYNTH_DRUM_KIT_CONFIGURATION_H
