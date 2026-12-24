#include "ping_pong_delay.h"
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <cmath>

namespace godot {

// Define parameter name constants
const char *PingPongDelay::PARAM_DELAY_TIME = "delay_time";
const char *PingPongDelay::PARAM_FEEDBACK = "feedback";
const char *PingPongDelay::PARAM_MIX = "mix";
const char *PingPongDelay::PARAM_CROSS_FEEDBACK = "cross_feedback";
const char *PingPongDelay::PARAM_OFFSET = "offset";

void PingPongDelay::_bind_methods() {
    // Bind parameter accessors
    ClassDB::bind_method(D_METHOD("set_delay_beats", "beats"), &PingPongDelay::set_delay_beats);
    ClassDB::bind_method(D_METHOD("get_delay_beats"), &PingPongDelay::get_delay_beats);
    ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "delay_beats", PROPERTY_HINT_RANGE, "0,16,0.00001,or_greater,suffix:beats"),
            "set_delay_beats", "get_delay_beats");

    ClassDB::bind_method(D_METHOD("set_delay_time_parameter", "param"), &PingPongDelay::set_delay_time_parameter);
    ClassDB::bind_method(D_METHOD("get_delay_time_parameter"), &PingPongDelay::get_delay_time_parameter);
    ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "delay_time_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
            "set_delay_time_parameter", "get_delay_time_parameter");
            
    ClassDB::bind_method(D_METHOD("set_feedback_parameter", "param"), &PingPongDelay::set_feedback_parameter);
    ClassDB::bind_method(D_METHOD("get_feedback_parameter"), &PingPongDelay::get_feedback_parameter);
    ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "feedback_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
            "set_feedback_parameter", "get_feedback_parameter");
            
    ClassDB::bind_method(D_METHOD("set_mix_parameter", "param"), &PingPongDelay::set_mix_parameter);
    ClassDB::bind_method(D_METHOD("get_mix_parameter"), &PingPongDelay::get_mix_parameter);
    ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "mix_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
            "set_mix_parameter", "get_mix_parameter");
            
    ClassDB::bind_method(D_METHOD("set_cross_feedback_parameter", "param"), &PingPongDelay::set_cross_feedback_parameter);
    ClassDB::bind_method(D_METHOD("get_cross_feedback_parameter"), &PingPongDelay::get_cross_feedback_parameter);
    ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "cross_feedback_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
            "set_cross_feedback_parameter", "get_cross_feedback_parameter");
            
    ClassDB::bind_method(D_METHOD("set_offset_parameter", "param"), &PingPongDelay::set_offset_parameter);
    ClassDB::bind_method(D_METHOD("get_offset_parameter"), &PingPongDelay::get_offset_parameter);
    ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "offset_parameter", PROPERTY_HINT_RESOURCE_TYPE, "ModulatedParameter"),
            "set_offset_parameter", "get_offset_parameter");
}

PingPongDelay::PingPongDelay() {
    // Create default parameters
    Ref<ModulatedParameter> delay_time_param = memnew(ModulatedParameter);
    delay_time_param->set_base_value(0.4f); // 400ms delay
    delay_time_param->set_mod_min(0.05f);   // 50ms minimum
    delay_time_param->set_mod_max(1.5f);    // 1.5 seconds maximum
    set_parameter(PARAM_DELAY_TIME, delay_time_param);
    
    Ref<ModulatedParameter> feedback_param = memnew(ModulatedParameter);
    feedback_param->set_base_value(0.4f);  // 40% feedback
    feedback_param->set_mod_min(0.0f);     // No feedback
    feedback_param->set_mod_max(0.9f);     // 90% feedback
    set_parameter(PARAM_FEEDBACK, feedback_param);
    
    Ref<ModulatedParameter> mix_param = memnew(ModulatedParameter);
    mix_param->set_base_value(0.5f);  // 50% wet/dry mix
    mix_param->set_mod_min(0.0f);     // Dry only
    mix_param->set_mod_max(1.0f);     // Wet only
    set_parameter(PARAM_MIX, mix_param);
    
    Ref<ModulatedParameter> cross_feedback_param = memnew(ModulatedParameter);
    cross_feedback_param->set_base_value(0.7f);  // 70% cross feedback
    cross_feedback_param->set_mod_min(0.0f);     // No cross feedback
    cross_feedback_param->set_mod_max(1.0f);     // Full cross feedback
    set_parameter(PARAM_CROSS_FEEDBACK, cross_feedback_param);
    
    Ref<ModulatedParameter> offset_param = memnew(ModulatedParameter);
    offset_param->set_base_value(0.5f);  // 50% offset
    offset_param->set_mod_min(0.0f);     // No offset
    offset_param->set_mod_max(1.0f);     // Full offset
    set_parameter(PARAM_OFFSET, offset_param);
}

PingPongDelay::~PingPongDelay() {
    // Clean up resources
}

PingPongDelay::Settings PingPongDelay::read_settings(const Ref<SynthNoteContext> &context) const {
    Settings s;

    ModulatedParameter *delay_param = find_parameter(PARAM_DELAY_TIME);
    if (delay_beats > 0.0f) {
        s.delay_time = SyncedDelay::seconds(delay_beats, tempo_bpm);
        s.modulation = get_modulation_offset(delay_param, context);
    } else if (delay_param) {
        s.delay_time = delay_param->get_value(context);
    }

    ModulatedParameter *fb_param = find_parameter(PARAM_FEEDBACK);
    if (fb_param) {
        s.feedback = fb_param->get_value(context);
    }

    ModulatedParameter *mix_param = find_parameter(PARAM_MIX);
    if (mix_param) {
        s.mix = mix_param->get_value(context);
    }

    ModulatedParameter *cross_fb_param = find_parameter(PARAM_CROSS_FEEDBACK);
    if (cross_fb_param) {
        s.cross_feedback = cross_fb_param->get_value(context);
    }

    ModulatedParameter *offset_param = find_parameter(PARAM_OFFSET);
    if (offset_param) {
        s.offset = offset_param->get_value(context);
    }

    return s;
}

void PingPongDelay::step(float input, const Settings &s, float &delayed_sample_1, float &delayed_sample_2) {
    // The second line is longer by the offset
    const float longer = 1.0f + s.offset * 0.5f;
    if (delay_beats > 0.0f) {
        delayed_sample_1 = synced_1.read(line_1, std::round(s.delay_time * sample_rate), s.modulation * sample_rate, sample_rate);
        delayed_sample_2 = synced_2.read(line_2, std::round(s.delay_time * longer * sample_rate), s.modulation * longer * sample_rate, sample_rate);
    } else {
        delayed_sample_1 = line_1.read_linear(bias_1.apply(s.delay_time * sample_rate));
        delayed_sample_2 = line_2.read_linear(bias_2.apply(s.delay_time * longer * sample_rate));
    }

    // Write to delay buffers with cross-feedback
    line_1.push(input + delayed_sample_2 * s.feedback * s.cross_feedback);
    line_2.push(delayed_sample_1 * s.feedback);
}

float PingPongDelay::process_sample(float sample, const Ref<SynthNoteContext> &context) {
    if (!context.is_valid())
        return sample; // Return original sample if context is invalid

    const Settings s = read_settings(context);
    float delayed_sample_1;
    float delayed_sample_2;
    step(sample, s, delayed_sample_1, delayed_sample_2);

    // Mono: combine both delay lines
    float wet_signal = (delayed_sample_1 + delayed_sample_2) * 0.5f;
    return sample * (1.0f - s.mix) + wet_signal * s.mix;
}

bool PingPongDelay::is_stereo() const {
    return true;
}

void PingPongDelay::process_stereo(float &left, float &right, const Ref<SynthNoteContext> &context) {
    if (!context.is_valid()) {
        return;
    }

    const Settings s = read_settings(context);
    float delayed_sample_1;
    float delayed_sample_2;
    step(0.5f * (left + right), s, delayed_sample_1, delayed_sample_2);

    // Line 1 (the first echo) on the left, line 2 (its bounce) on the right.
    left = left * (1.0f - s.mix) + delayed_sample_1 * s.mix;
    right = right * (1.0f - s.mix) + delayed_sample_2 * s.mix;
}

void PingPongDelay::reset() {
    line_1.clear();
    line_2.clear();
    bias_1.reset();
    bias_2.reset();
    synced_1.reset();
    synced_2.reset();
}

void PingPongDelay::size_lines() {
    const float limit = get_parameter_limit(PARAM_DELAY_TIME, 1.5f);
    const float delay_limit = delay_beats > 0.0f ? MAX(limit, SyncedDelay::MAX_SECONDS) : limit;
    const float offset_limit = MAX(0.0f, get_parameter_limit(PARAM_OFFSET, 1.0f));
    line_1.set_max_delay(DelayLine::samples_for(delay_limit, sample_rate));
    line_2.set_max_delay(DelayLine::samples_for(delay_limit * (1.0f + offset_limit * 0.5f), sample_rate));
}

void PingPongDelay::parameters_changed() {
    size_lines();
}

void PingPongDelay::set_sample_rate(float p_sample_rate) {
    SynthAudioEffect::set_sample_rate(p_sample_rate);

    // Main thread only, before playback: reallocating here is allowed
    size_lines();
    reset();
}

float PingPongDelay::get_tail_length() const {
    // Get the delay time and feedback parameters
    float delay_time = 0.4f;  // Default: 400ms
    float feedback = 0.4f;    // Default: 40%
    float offset = 0.5f;      // Default: 50% offset
    
    ModulatedParameter *delay_param = find_parameter(PARAM_DELAY_TIME);
    if (delay_param) {
        delay_time = get_delay_reach(delay_time);
    }
    
    ModulatedParameter *fb_param = find_parameter(PARAM_FEEDBACK);
    if (fb_param) {
        feedback = get_parameter_reach(PARAM_FEEDBACK, feedback);
    }
    
    ModulatedParameter *offset_param = find_parameter(PARAM_OFFSET);
    if (offset_param) {
        offset = get_parameter_reach(PARAM_OFFSET, offset);
    }
    
    // Calculate the longest delay time (including offset)
    float longest_delay = delay_time * (1.0f + offset * 0.5f);
    
    // Calculate tail length based on delay time and feedback
    if (feedback < 0.001f) {
        return longest_delay;  // Just one repeat
    }
    
    // Calculate number of repeats to reach -60dB
    float repeats = std::log(0.001f) / std::log(feedback);
    if (repeats < 0) {
        repeats = 10.0f;
    }
    
    // Return total tail length: longest_delay * repeats
    return longest_delay * repeats;
}

float PingPongDelay::get_echo_gap() const {
	// The longer of the two lines (see step)
	return get_delay_reach(0.4f) * (1.0f + MAX(0.0f, get_parameter_reach(PARAM_OFFSET, 0.5f)) * 0.5f);
}

bool PingPongDelay::can_mute_output() const {
	return is_modulated(PARAM_MIX);
}

Ref<SynthAudioEffect> PingPongDelay::duplicate() const {
    Ref<PingPongDelay> new_delay = memnew(PingPongDelay);
    
    // Copy parameters
    Dictionary params = get_parameters();
    Array param_names = params.keys();
    for (int i = 0; i < param_names.size(); i++) {
        String name = param_names[i];
        Ref<ModulatedParameter> param = params[name];
        if (param.is_valid()) {
            Ref<ModulatedParameter> new_param = param->duplicate();
            new_delay->set_parameter(name, new_param);
        }
    }

    new_delay->delay_beats = delay_beats;
    new_delay->tempo_bpm = tempo_bpm;
    new_delay->set_sample_rate(sample_rate);

    return new_delay;
}

void PingPongDelay::set_delay_beats(float p_beats) {
	if (!Math::is_finite(p_beats) || p_beats < 0.0f) {
		UtilityFunctions::push_warning("PingPongDelay: delay_beats must be 0 or above, got " + String::num(p_beats));
		return;
	}
	delay_beats = MIN(p_beats, 64.0f);
	size_lines();
}

float PingPongDelay::get_delay_reach(float p_fallback) const {
	const float reach = get_parameter_reach(PARAM_DELAY_TIME, p_fallback);
	if (!(delay_beats > 0.0f)) {
		return reach;
	}
	const ModulatedParameter *param = find_parameter(PARAM_DELAY_TIME);
	const float swing = param && param->get_mod_source_ptr() ? MAX(0.0f, reach - param->get_base_value()) : 0.0f;
	return SyncedDelay::seconds(delay_beats, tempo_bpm) + swing;
}

// Parameter accessors
void PingPongDelay::set_delay_time_parameter(const Ref<ModulatedParameter> &param) {
    if (param.is_valid()) {
        set_parameter(PARAM_DELAY_TIME, param);
    }
}

Ref<ModulatedParameter> PingPongDelay::get_delay_time_parameter() const {
    return get_parameter(PARAM_DELAY_TIME);
}

void PingPongDelay::set_feedback_parameter(const Ref<ModulatedParameter> &param) {
    if (param.is_valid()) {
        set_parameter(PARAM_FEEDBACK, param);
    }
}

Ref<ModulatedParameter> PingPongDelay::get_feedback_parameter() const {
    return get_parameter(PARAM_FEEDBACK);
}

void PingPongDelay::set_mix_parameter(const Ref<ModulatedParameter> &param) {
    if (param.is_valid()) {
        set_parameter(PARAM_MIX, param);
    }
}

Ref<ModulatedParameter> PingPongDelay::get_mix_parameter() const {
    return get_parameter(PARAM_MIX);
}

void PingPongDelay::set_cross_feedback_parameter(const Ref<ModulatedParameter> &param) {
    if (param.is_valid()) {
        set_parameter(PARAM_CROSS_FEEDBACK, param);
    }
}

Ref<ModulatedParameter> PingPongDelay::get_cross_feedback_parameter() const {
    return get_parameter(PARAM_CROSS_FEEDBACK);
}

void PingPongDelay::set_offset_parameter(const Ref<ModulatedParameter> &param) {
    if (param.is_valid()) {
        set_parameter(PARAM_OFFSET, param);
    }
}

Ref<ModulatedParameter> PingPongDelay::get_offset_parameter() const {
    return get_parameter(PARAM_OFFSET);
}

} // namespace godot
