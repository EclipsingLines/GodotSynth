#include "synth_macros.h"
#include "../effects/effect_chain.h"
#include "../effects/synth_audio_effect.h"
#include "../drum/synth_drum_kit_configuration.h"
#include "../layers/synth_layered_configuration.h"
#include "../mod/macro/synth_macro_mod_source.h"
#include "audio_stream_generator_engine.h"
#include "modulated_parameter.h"
#include "synth_configuration.h"
#include <cmath>
#include <vector>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {

void SynthMacro::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_macro_name", "name"), &SynthMacro::set_macro_name);
	ClassDB::bind_method(D_METHOD("get_macro_name"), &SynthMacro::get_macro_name);
	ClassDB::bind_method(D_METHOD("set_default_value", "value"), &SynthMacro::set_default_value);
	ClassDB::bind_method(D_METHOD("get_default_value"), &SynthMacro::get_default_value);
	ClassDB::bind_method(D_METHOD("set_smoothing_ms", "ms"), &SynthMacro::set_smoothing_ms);
	ClassDB::bind_method(D_METHOD("get_smoothing_ms"), &SynthMacro::get_smoothing_ms);
	ADD_PROPERTY(PropertyInfo(Variant::STRING, "name"), "set_macro_name", "get_macro_name");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "default_value", PROPERTY_HINT_RANGE, "0,1,0.01"), "set_default_value", "get_default_value");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "smoothing_ms", PROPERTY_HINT_RANGE, "0,1000,1,or_greater,suffix:ms"), "set_smoothing_ms", "get_smoothing_ms");
}

void SynthMacro::set_macro_name(const String &p_name) {
	name = p_name;
	emit_changed();
}

void SynthMacro::set_default_value(float p_value) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_value), "SynthMacro: default_value must be finite.");
	default_value = CLAMP(p_value, 0.0f, 1.0f);
	emit_changed();
}

void SynthMacro::set_smoothing_ms(float p_ms) {
	ERR_FAIL_COND_MSG(!Math::is_finite(p_ms), "SynthMacro: smoothing_ms must be finite.");
	smoothing_ms = CLAMP(p_ms, 0.0f, MAX_SMOOTHING_MS);
	emit_changed();
}

int SynthMacroBlock::find(const String &p_name) const {
	const int size = count.load(std::memory_order_relaxed);
	for (int i = 0; i < size; i++) {
		if (slots[i].name == p_name) {
			return i;
		}
	}
	return -1;
}

int SynthMacroBlock::add(const String &p_name, float p_value) {
	int at = find(p_name);
	if (at >= 0) {
		return at;
	}
	at = count.load(std::memory_order_relaxed);
	if (at >= CAPACITY || p_name.is_empty()) {
		return -1;
	}
	Slot &slot = slots[at];
	slot.name = p_name;
	slot.declared_default = p_value;
	slot.from = p_value;
	slot.to = p_value;
	slot.value.store(p_value, std::memory_order_relaxed);
	slot.published.store(p_value, std::memory_order_relaxed);
	count.store(at + 1, std::memory_order_release);
	return at;
}

void SynthMacroBlock::declare(const Ref<SynthConfiguration> &p_config) {
	names_in_use = PackedStringArray();
	if (p_config.is_null()) {
		return;
	}

	const auto declare_one = [this](const String &p_name, float p_default, float p_smoothing_ms) {
		if (p_name.is_empty() || names_in_use.has(p_name)) {
			return;
		}
		const bool known = find(p_name) >= 0;
		const int at = add(p_name, p_default);
		if (at < 0) {
			UtilityFunctions::push_warning("SynthConfiguration: too many macro names, '" + p_name + "' is left out.");
			return;
		}
		Slot &slot = slots[at];
		slot.smoothing_ms.store(p_smoothing_ms, std::memory_order_relaxed);
		if (known && slot.declared_default != p_default) {
			slot.declared_default = p_default;
			if (!slot.set_by_game.load(std::memory_order_relaxed)) {
				slot.published.store(p_default, std::memory_order_relaxed);
				slot.pending.store(p_default, std::memory_order_relaxed);
				slot.has_pending.store(true, std::memory_order_release);
				any_pending.store(true, std::memory_order_release);
			}
		}
		names_in_use.push_back(p_name);
	};

	TypedArray<SynthMacro> declared = p_config->get_macros();
	// A layered sound or a drum kit: its own declarations first, then those of its parts.
	std::vector<Ref<SynthConfiguration>> sounds{ p_config };
	const SynthLayeredConfiguration *layered = Object::cast_to<SynthLayeredConfiguration>(p_config.ptr());
	for (int i = 0; layered != nullptr && i < layered->get_layer_count(); i++) {
		const Ref<SynthLayer> layer = layered->get_layer(i);
		if (layer.is_valid() && layer->get_configuration().is_valid()) {
			sounds.push_back(layer->get_configuration());
		}
	}
	const SynthDrumKitConfiguration *kit = Object::cast_to<SynthDrumKitConfiguration>(p_config.ptr());
	for (int i = 0; kit != nullptr && i < kit->get_piece_count(); i++) {
		const Ref<SynthDrumKitPiece> piece = kit->get_piece(i);
		if (piece.is_valid() && piece->get_configuration().is_valid()) {
			sounds.push_back(piece->get_configuration());
		}
	}
	for (size_t s = 1; s < sounds.size(); s++) {
		const TypedArray<SynthMacro> own = sounds[s]->get_macros();
		for (int i = 0; i < own.size(); i++) {
			const Ref<SynthMacro> macro = own[i];
			bool known = macro.is_null();
			for (int k = 0; !known && k < declared.size(); k++) {
				const Ref<SynthMacro> other = declared[k];
				known = other.is_valid() && other->get_macro_name() == macro->get_macro_name();
			}
			if (!known) {
				declared = declared.duplicate();
				declared.push_back(macro);
			}
		}
	}
	for (int i = 0; i < declared.size(); i++) {
		const Ref<SynthMacro> macro = declared[i];
		if (macro.is_null()) {
			continue;
		}
		const String name = macro->get_macro_name();
		if (name.is_empty()) {
			UtilityFunctions::push_warning("SynthConfiguration: a macro without a name is left out.");
		} else if (names_in_use.has(name)) {
			UtilityFunctions::push_warning("SynthConfiguration: the macro '" + name + "' is declared twice, the first one counts.");
		} else if (names_in_use.size() >= MAX_DECLARED) {
			UtilityFunctions::push_warning("SynthConfiguration: more than 16 macros, '" + name + "' is left out.");
		} else {
			declare_one(name, macro->get_default_value(), macro->get_smoothing_ms());
		}
	}

	// Names that sources use without a declaration work with the defaults.
	const auto used_by = [&declare_one](const Dictionary &p_parameters) {
		const Array values = p_parameters.values();
		for (int i = 0; i < values.size(); i++) {
			const Ref<ModulatedParameter> parameter = values[i];
			if (parameter.is_null()) {
				continue;
			}
			const SynthMacroModSource *source = Object::cast_to<SynthMacroModSource>(parameter->get_mod_source().ptr());
			if (source != nullptr) {
				declare_one(source->get_macro(), 0.0f, SynthMacro::DEFAULT_SMOOTHING_MS);
			}
		}
	};
	std::vector<Ref<EffectChain>> chains;
	for (const Ref<SynthConfiguration> &sound : sounds) {
		used_by(sound->get_parameters());
		chains.push_back(sound->get_effect_chain());
	}
	chains.push_back(p_config->get_master_effect_chain());
	for (const Ref<EffectChain> &chain : chains) {
		if (chain.is_null()) {
			continue;
		}
		const TypedArray<SynthAudioEffect> effects = chain->get_effects();
		for (int i = 0; i < effects.size(); i++) {
			const Ref<SynthAudioEffect> effect = effects[i];
			if (effect.is_valid()) {
				used_by(effect->get_parameters());
			}
		}
	}
}

void SynthMacroBlock::set(int p_slot, float p_value) {
	Slot &slot = slots[p_slot];
	slot.set_by_game.store(true, std::memory_order_relaxed);
	slot.published.store(p_value, std::memory_order_relaxed);
	slot.pending.store(p_value, std::memory_order_relaxed);
	slot.has_pending.store(true, std::memory_order_release);
	any_pending.store(true, std::memory_order_release);
}

bool SynthMacroBlock::warn_once(int p_slot) {
	const bool first = !slots[p_slot].warned;
	slots[p_slot].warned = true;
	return first;
}

void SynthMacroBlock::take_changes(int64_t p_frame, float p_sample_rate) {
	if (!any_pending.load(std::memory_order_relaxed) || !any_pending.exchange(false, std::memory_order_acquire)) {
		return;
	}
	const int size = count.load(std::memory_order_acquire);
	for (int i = 0; i < size; i++) {
		if (slots[i].has_pending.exchange(false, std::memory_order_acquire)) {
			set_target(i, slots[i].pending.load(std::memory_order_relaxed), p_frame, 0, p_sample_rate);
		}
	}
}

float SynthMacroBlock::value_at(const Slot &p_slot, int64_t p_frame) {
	const int64_t done = p_frame - p_slot.start;
	if (done >= p_slot.length) {
		return p_slot.to;
	}
	if (done <= 0) {
		return p_slot.from;
	}
	return (float)((double)p_slot.from + ((double)p_slot.to - (double)p_slot.from) * ((double)done / (double)p_slot.length));
}

void SynthMacroBlock::set_target(int p_slot, float p_value, int64_t p_frame, int64_t p_frames, float p_sample_rate) {
	if (p_slot < 0 || p_slot >= count.load(std::memory_order_acquire)) {
		return;
	}
	Slot &slot = slots[p_slot];
	slot.published.store(p_value, std::memory_order_relaxed);
	const int64_t smoothing = (int64_t)Math::round((double)slot.smoothing_ms.load(std::memory_order_relaxed) * 0.001 * (double)p_sample_rate);
	// A step still takes one frame, so that update() sees it.
	const int64_t length = MAX(MAX(smoothing, p_frames), (int64_t)1);
	// There already, or asked for again while on the way: nothing changes, unless
	// this change would get there sooner than the running ramp.
	if (p_value == slot.to && (slot.length == 0 || (p_frames == 0 && slot.start + slot.length <= p_frame + length))) {
		return;
	}
	const float from = slot.length > 0 ? value_at(slot, p_frame) : slot.to;
	moving += slot.length > 0 ? 0 : 1;
	slot.from = from;
	slot.to = p_value;
	slot.start = p_frame;
	slot.length = length;
	slot.ramp = p_frames > 0;
}

SynthMacroBlock::Change SynthMacroBlock::update(int64_t p_position, bool p_jump) {
	if (moving == 0) {
		return STILL;
	}
	bool arrived = false;
	const int64_t grid = p_position - p_position % GRID;
	const int size = count.load(std::memory_order_acquire);
	for (int i = 0; i < size; i++) {
		Slot &slot = slots[i];
		if (slot.length == 0) {
			continue;
		}
		// A glide of one frame is a step: it is there at once.
		if ((p_jump && !slot.ramp) || slot.length <= 1 || p_position - slot.start >= slot.length) {
			slot.length = 0;
			moving--;
			arrived = true;
			slot.value.store(slot.to, std::memory_order_relaxed);
			continue;
		}
		slot.value.store(value_at(slot, MAX(grid, slot.start)), std::memory_order_relaxed);
	}
	return arrived ? ARRIVED : MOVING;
}

int64_t SynthMacroBlock::frames_until_change(int64_t p_position) const {
	int64_t frames = INT64_MAX;
	if (moving == 0) {
		return frames;
	}
	frames = GRID - p_position % GRID;
	const int size = count.load(std::memory_order_acquire);
	for (int i = 0; i < size; i++) {
		const int64_t left = slots[i].start + slots[i].length - p_position;
		if (slots[i].length > 0 && left > 0 && left < frames) {
			frames = left;
		}
	}
	return frames;
}

std::shared_ptr<SynthMacroBlock> synth_default_macros(const Ref<SynthConfiguration> &p_config) {
	std::shared_ptr<SynthMacroBlock> macros = std::make_shared<SynthMacroBlock>();
	macros->declare(p_config);
	return macros;
}

void SynthMacroBlock::finish_all() {
	const int size = count.load(std::memory_order_acquire);
	for (int i = 0; i < size; i++) {
		if (slots[i].length > 0) {
			slots[i].length = 0;
			slots[i].value.store(slots[i].to, std::memory_order_relaxed);
		}
	}
	moving = 0;
}

namespace {

void bind_parameters(const Dictionary &p_parameters, const std::shared_ptr<SynthMacroBlock> &p_block) {
	const Array values = p_parameters.values();
	for (int i = 0; i < values.size(); i++) {
		const Ref<ModulatedParameter> parameter = values[i];
		if (parameter.is_null()) {
			continue;
		}
		SynthMacroModSource *source = Object::cast_to<SynthMacroModSource>(parameter->get_mod_source().ptr());
		if (source != nullptr) {
			source->bind(p_block);
		}
	}
}

} // namespace

void synth_bind_macros(const Ref<EffectChain> &p_chain, const std::shared_ptr<SynthMacroBlock> &p_block) {
	if (p_chain.is_null() || !p_block) {
		return;
	}
	const TypedArray<SynthAudioEffect> effects = p_chain->get_effects();
	for (int i = 0; i < effects.size(); i++) {
		const Ref<SynthAudioEffect> effect = effects[i];
		if (effect.is_valid()) {
			bind_parameters(effect->get_parameters(), p_block);
		}
		const Ref<SynthAudioEffect> right = p_chain->get_right_copy(i);
		if (right.is_valid()) {
			bind_parameters(right->get_parameters(), p_block);
		}
	}
}

void synth_bind_macros(const Ref<AudioStreamGeneratorEngine> &p_engine, const std::shared_ptr<SynthMacroBlock> &p_block) {
	if (p_engine.is_null() || !p_block) {
		return;
	}
	bind_parameters(p_engine->get_parameters(), p_block);
	synth_bind_macros(p_engine->get_effect_chain(), p_block);
	for (int i = 0; i < p_engine->get_part_count(); i++) {
		synth_bind_macros(p_engine->get_part(i), p_block);
	}
}

} // namespace godot
