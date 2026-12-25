#ifndef AUDIO_EFFECT_H
#define AUDIO_EFFECT_H

#include "../core/modulated_parameter.h"
#include "../core/synth_note_context.h"
#include <godot_cpp/classes/resource.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <vector>

namespace godot {

class SynthAudioEffect : public Resource {
	GDCLASS(SynthAudioEffect, Resource)

protected:
	// Assuming you have a container for parameters, for example:
	Dictionary parameters;
	// The values of `parameters`, kept flat so note_start() can walk them
	// without allocating.
	std::vector<Ref<ModulatedParameter>> note_start_params;

	void refresh_note_start_params();

	// The names the effect's constructor added. Each has a property that saves
	// it; other names are saved by "extra_parameters".
	PackedStringArray own_parameter_names;
	void _notification(int p_what);

	// Off: the chain passes the effect over, see EffectChain.
	bool enabled = true;

	// Sample rate of the voice this effect runs in. Set by EffectChain before
	// playback (main thread); effects use it for every time-to-samples conversion.
	float sample_rate = 44100.0f;
	// Of the stream, for times in beats. Set on the audio thread.
	double tempo_bpm = 120.0;

	// Lookup cache for find_parameter(), keyed by the name pointer. Effects
	// look their parameters up by static name constants (PARAM_*) on every
	// sample, and the String/Dictionary lookup allocates. With this cache, only
	// the first lookup of each name after a set_parameter() does.
	static const int PARAM_CACHE_SIZE = 16;
	struct ParamCacheEntry {
		const char *key;
		ModulatedParameter *param;
	};
	mutable ParamCacheEntry param_cache[PARAM_CACHE_SIZE];
	mutable int param_cache_count = 0;

	// Audio thread: the parameter under a name with static storage, or null.
	// Takes no reference (copying a Ref calls into the engine, too slow for
	// every sample); `parameters` owns it, so it is valid only while no other
	// thread calls set_parameter() or add_parameter(). See param_cache.
	ModulatedParameter *find_parameter(const char *p_name) const {
		for (int i = 0; i < param_cache_count; i++) {
			if (param_cache[i].key == p_name) {
				return param_cache[i].param;
			}
		}
		return find_parameter_uncached(p_name);
	}
	ModulatedParameter *find_parameter_uncached(const char *p_name) const;

	// Called by set_parameter() and add_parameter(), on the main thread.
	// Effects whose buffer sizes depend on parameter ranges resize here.
	virtual void parameters_changed() {}

	// The largest value the named parameter can return from get_value(), or
	// p_fallback if there is no such parameter. Main thread.
	float get_parameter_limit(const char *p_name, float p_fallback) const;

	// For tail lengths and echo gaps, which have to hold for as long as a sound
	// rings: the current value of the named parameter, or its mod_max if a
	// modulation source can take it there. Audio thread: allocates nothing once
	// the name has been looked up.
	float get_parameter_reach(const char *p_name, float p_fallback) const;

	// For delay effects with delay_beats. The offset that a modulation source adds
	// to the parameter, over its base value. Audio thread.
	float get_modulation_offset(const ModulatedParameter *p_param, const Ref<SynthNoteContext> &p_context) const {
		return p_param && p_param->get_mod_source_ptr() ? p_param->get_value(p_context) - p_param->get_base_value() : 0.0f;
	}

	// The named parameter's get_held_value() for a tail length, or
	// get_parameter_reach() if its source follows the sound. Audio thread.
	float get_tail_value(const char *p_name, float p_fallback) const;

	// Whether a modulation source moves the named parameter. Audio thread, like
	// get_parameter_reach().
	bool is_modulated(const char *p_name) const;

public:
	// Add this declaration:
	void add_parameter(const String &p_name, const Ref<ModulatedParameter> &p_param);
	static void _bind_methods();

public:
	SynthAudioEffect();
	virtual ~SynthAudioEffect();

	// Main thread. A chain reads it when its effects are set or copied.
	void set_enabled(bool p_enabled) { enabled = p_enabled; }
	bool is_enabled() const { return enabled; }

	virtual float process_sample(float sample, const Ref<SynthNoteContext> &context);
	virtual void reset();
	// Audio thread: a seeded note starts and must not hear what earlier notes
	// left here. What is only dying away from them may go on.
	virtual void reset_for_seed() { reset(); }

	// Audio thread, when the voice this effect runs in starts a new note: resets
	// the parameters' modulation sources. The effect's buffers are kept.
	virtual void note_start();
	// Audio thread: ends the last note's own parameter values and nothing else.
	void note_takeover();

	// Stereo processing, used by the master effect chain. Effects that return
	// true from is_stereo() implement process_stereo() themselves (ping-pong
	// delay, reverb). For every other effect the chain runs a second copy of
	// the effect on the right channel, so this default is never used for them.
	virtual bool is_stereo() const;
	virtual void process_stereo(float &left, float &right, const Ref<SynthNoteContext> &context);

	// Returns the tail length in seconds (how long the effect continues after input stops)
	virtual float get_tail_length() const;

	// The longest a sound can stay inside the effect before it next comes out:
	// the wait between two echoes. A voice whose output has been silent for
	// this long has nothing left to give. The default is the whole tail.
	virtual float get_echo_gap() const;

	// Whether modulation can mute, for longer than an echo gap, what the effect
	// or one before it still holds: a level that is closed for a while. The
	// voice then has to wait for the chain's whole tail (see
	// EffectChain::get_echo_gap). The default is a modulated "output_gain".
	virtual bool can_mute_output() const;

	// Audio thread: whether what comes out depends on the pitch of the note, so
	// that a glide has to go on after the oscillator has ended.
	virtual bool follows_pitch() const { return false; }

	// Create a duplicate of this effect with the same parameters
	virtual Ref<SynthAudioEffect> duplicate() const;

	// Called on the main thread before playback, never from the audio thread.
	// Overrides that size buffers from the sample rate must call the base
	// version and may (re)allocate here.
	virtual void set_sample_rate(float p_sample_rate);
	float get_sample_rate() const;
	void set_tempo(double p_bpm) { tempo_bpm = p_bpm; }

	void set_parameter(const String &name, const Ref<ModulatedParameter> &param);
	Ref<ModulatedParameter> get_parameter(const String &name) const;
	// The same by a name with static storage (a PARAM_* constant or a string
	// literal). Calls with a literal or a const char * pick this overload
	// automatically. Process functions use find_parameter() instead.
	Ref<ModulatedParameter> get_parameter(const char *name) const;
	Dictionary get_parameters() const;

	// Storage only: the parameters under names the effect does not have itself.
	void set_extra_parameters(const Dictionary &p_parameters);
	Dictionary get_extra_parameters() const;
};

} // namespace godot

#endif // AUDIO_EFFECT_H
