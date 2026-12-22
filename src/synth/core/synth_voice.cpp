#include "synth_voice.h"
#include "../effects/effect_chain.h"
#include "../effects/synth_audio_effect.h"
#include "audio_stream_generator_engine.h"
#include "modulated_parameter.h"
#include "modulation_source.h"
#include "output_stage.h"
#include "synth_note_context.h"
#include <cstring>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void SynthVoice::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_engine", "engine"), &SynthVoice::set_engine);
	ClassDB::bind_method(D_METHOD("get_engine"), &SynthVoice::get_engine);

	ClassDB::bind_method(D_METHOD("is_active"), &SynthVoice::is_active);
	ClassDB::bind_method(D_METHOD("is_finished"), &SynthVoice::is_finished);
	ClassDB::bind_method(D_METHOD("has_active_tail"), &SynthVoice::has_active_tail);
	ClassDB::bind_method(D_METHOD("get_context"), &SynthVoice::get_context);
	ClassDB::bind_method(D_METHOD("get_current_context"), &SynthVoice::get_current_context);
	ClassDB::bind_method(D_METHOD("clear_context"), &SynthVoice::clear_context);

	ClassDB::bind_method(D_METHOD("process_block", "buffer", "time"), &SynthVoice::process_block);

	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "engine", PROPERTY_HINT_RESOURCE_TYPE, "AudioStreamGeneratorEngine"), "set_engine", "get_engine");
}

SynthVoice::SynthVoice() {
	context.instantiate();
}

SynthVoice::~SynthVoice() {
}

void SynthVoice::start(const Ref<SynthNoteContext> &p_context) {
	// If the voice was stolen, its previous note is cut off: mark it
	// finished so callers waiting on is_note_finished() are not stuck.
	if (context.is_valid() && context != p_context) {
		// A context that reset() left behind (restart_stream()) stopped being
		// mixed there: there is nothing left to fade out.
		if (context->is_note_ready() && engine.is_valid()) {
			engine->forget_output();
		}
		context->set_note_state(SynthNoteContext::NOTE_STATE_FINISHED);
	}
	context = p_context;
	active = true;
	// First drop what a runaway left in the effects (a healthy voice keeps its
	// tails), then restart the modulation sources for the new note.
	clear_bad_state();
	if (engine.is_valid()) {
		engine->note_start();
	}
}

void SynthVoice::set_engine(const Ref<AudioStreamGeneratorEngine> &p_engine) {
	engine = p_engine;
}

Ref<AudioStreamGeneratorEngine> SynthVoice::get_engine() const {
	return engine;
}

bool SynthVoice::is_active() const {
	return active;
}

bool SynthVoice::is_finished() const {
	if (!active) {
		return true;
	}

	if (!context.is_valid()) {
		return false;
	}

	// Simply check if the note is in FINISHED state
	return context->is_note_finished();
}

bool SynthVoice::has_active_tail() const {
	if (active || !context.is_valid()) {
		return false;
	}

	if (engine.is_valid()) {
		return engine->has_active_tail(context);
	}

	return false;
}

PackedFloat32Array SynthVoice::process_block(int buffer_size, double p_time) {
	PackedFloat32Array output_buffer;
	if (buffer_size <= 0) {
		return output_buffer;
	}
	output_buffer.resize(buffer_size);
	render(output_buffer.ptrw(), buffer_size, p_time);
	return output_buffer;
}

void SynthVoice::render(float *out, int frames, double p_time) {
	if (!active || !engine.is_valid() || !context.is_valid()) {
		for (int i = 0; i < frames; i++) {
			out[i] = 0.0f;
		}
		return;
	}

	// A note_on since the last block (also on the same context) is a new note.
	if (context->get_is_note_triggered()) {
		clear_bad_state();
	}

	// Check for active tails and update context
	context->set_has_active_tail(engine->has_active_tail(context));

	engine->render(out, frames, context, fast);

	// Check if we should deactivate the voice
	if (context->is_note_finished()) {
		active = false;
	}
}

int SynthVoice::screen(float *out, int frames, bool &r_flush_master) {
	r_flush_master = flush_pending;
	flush_pending = false;
	bool runaway = false;
	float peak = 0.0f;
	int bad = OutputStage::silence_bad(out, frames, runaway, peak);

	// Read before reset_realtime() clears them.
	const EffectChain::Levels levels = engine.is_valid() ? engine->take_effect_levels() : EffectChain::Levels();
	// A later effect kept the output in range while the signal ran away.
	const bool hidden = levels.runaway && !runaway;
	if (levels.runaway || (levels.non_finite && bad == 0)) {
		runaway = runaway || levels.runaway;
		bad = bad > 0 ? bad : frames;
		std::memset(out, 0, sizeof(float) * frames);
	}

	if (bad > 0) {
		if (engine.is_valid()) {
			engine->reset_realtime();
			clean_frames = 0;
		}
		bad_frames = MIN(bad_frames + frames, BAD_FRAMES_TO_MUTE);
		if (runaway && !muted) {
			r_flush_master = r_flush_master || last_peak > 1.0f || (hidden && last_peak > 0.0f);
		}
		muted = muted || runaway || bad_frames >= BAD_FRAMES_TO_MUTE;
		last_peak = 0.0f;
		steep = false;
		steep_peak = 0.0f;
	} else {
		last_peak = peak;
		// A finished voice in its tail renders no samples: keep the last answer.
		if (levels.processed) {
			steep = levels.steep;
			steep_peak = steep && !muted ? peak : 0.0f;
		}
		if (bad_frames > 0 && engine.is_valid()) {
			clean_frames += frames;
			if (clean_frames >= (int)engine->get_sample_rate()) {
				bad_frames = 0;
			}
		}
	}

	if (muted) {
		std::memset(out, 0, sizeof(float) * frames);
		last_peak = 0.0f;
	}
	return bad;
}

} // namespace godot
