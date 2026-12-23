#ifndef SYNTH_NOTE_VALUE_H
#define SYNTH_NOTE_VALUE_H

namespace godot {

// A number that a single note can override. `value` is what the DSP reads,
// `shared` what everyone else set: the resource, or a change for all voices.
// A note's own value lasts until the next note on the voice (end_note()).
// Plain stores only, so the audio thread can write it.
struct SynthNoteValue {
	float value;
	float shared;
	bool own = false;
	bool moved = false; // Changed while playing, by write_shared()

	SynthNoteValue(float p_value = 0.0f) :
			value(p_value), shared(p_value) {}

	// For good: replaces a note's own value too.
	void set(float p_value) {
		value = shared = p_value;
		own = false;
		moved = false;
	}
	// The value of the current note only.
	void set_note(float p_value) {
		value = p_value;
		own = true;
	}
	// What all notes share; a note with its own value keeps that.
	void write_shared(float p_value) {
		moved = moved || p_value != shared;
		shared = p_value;
		if (!own) {
			value = p_value;
		}
	}
	// True if the value may differ from what the resource was made with.
	bool is_changed() const { return own || moved; }
	void end_note() {
		value = shared;
		own = false;
	}
};

} // namespace godot

#endif // SYNTH_NOTE_VALUE_H
