#pragma once
#include "register_types.h"
#include <gdextension_interface.h>
#include <godot_cpp/classes/audio_server.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>
#include <algorithm>
#include <chrono>
#include <thread>

// Include core classes
#include "core/audio_stream_generator_engine.h"
#include "core/audio_synth_player.h"
#include "core/engine_factory.h"
#include "core/modulated_parameter.h"
#include "core/modulation_source.h"
#include "core/pitch_helper.h"
#include "core/synth_audio_stream.h"
#include "core/synth_configuration.h"
#include "core/synth_note_context.h"
#include "core/synth_offline_mixer.h"
#include "core/synth_offline_renderer.h"
#include "core/synth_speaker.h"
#include "core/synth_tuning.h"
#include "core/synth_voice.h"
#include "core/synth_voice_pool.h"
#include "core/wave_helper_cache.h"

// Include modulation sources
#include "mod/adsr/adsr.h"
#include "mod/level/synth_level_mod_source.h"
#include "mod/lfo/lfo.h"
#include "mod/macro/synth_macro_mod_source.h"
#include "mod/curve/synth_curve_mod_source.h"
#include "mod/random/synth_random_mod_source.h"
#include "mod/steps/synth_step_mod_source.h"
// Include our new modulation sources
#include "mod/articulation/articulation_mod_source.h"
#include "mod/expression/synth_expression_mod_source.h"
#include "mod/duration/note_duration_mod_source.h"
#include "mod/keyboard/keyboard_tracking_mod_source.h"
#include "mod/velocity/velocity_mod_source.h"

#include "effects/filter/band_pass_filter.h"
#include "effects/filter/filter_effect.h"
#include "effects/filter/formant_filter.h"
#include "effects/filter/high_pass_filter.h"
#include "effects/filter/low_pass_filter.h"
#include "effects/filter/moog_filter.h"
#include "effects/filter/ms20_filter.h"
#include "effects/filter/notch_filter.h"
#include "effects/filter/shelf_filter.h"
#include "effects/filter/state_variable_filter.h"
#include "effects/filter/steiner_parker_filter.h"

#include "effects/delay/comb_filter_delay.h"
#include "effects/delay/delay_effect.h"
#include "effects/delay/filtered_delay.h"
#include "effects/delay/multi_tap_delay.h"
#include "effects/delay/ping_pong_delay.h"
#include "effects/delay/reverse_delay.h"
#include "effects/delay/string_resonator.h"
#include "effects/delay/tape_delay.h"

#include "effects/distortion/bitcrush_distortion.h"
#include "effects/distortion/clip_distortion.h"
#include "effects/distortion/distortion_effect.h"
#include "effects/distortion/foldback_distortion.h"
#include "effects/distortion/fuzz_distortion.h"
#include "effects/distortion/overdrive_distortion.h"
#include "effects/distortion/rectifier_distortion.h"
#include "effects/distortion/wave_shaper_distortion.h"

#include "effects/modulation/chorus.h"
#include "effects/modulation/flanger.h"
#include "effects/modulation/modulation_effect.h"
#include "effects/modulation/phaser.h"

#include "effects/effect_chain.h"
#include "effects/spatial/reverb.h"
#include "effects/synth_audio_effect.h"

// Include VA synth classes
#include "va/va_oscillator_engine.h"
#include "va/va_synth_configuration.h"
#include "va/va_synth_preset.h"

// Include Chord synth classes
#include "chord/chord_oscillator_engine.h"
#include "chord/chord_synth_configuration.h"
#include "chord/chord_synth_preset.h"

// Include resonator (physical modelling) classes
#include "resonator/resonator_engine.h"
#include "resonator/resonator_synth_configuration.h"
#include "resonator/resonator_synth_preset.h"

// Include drum synth classes
#include "drum/drum_engine.h"
#include "drum/drum_synth_configuration.h"
#include "drum/drum_synth_preset.h"

// Include sample engine classes
#include "sample/sample_engine.h"
#include "sample/sample_synth_configuration.h"

// Include formant synth classes
#include "formant/formant_engine.h"
#include "formant/formant_synth_configuration.h"
#include "formant/formant_synth_preset.h"

// Include layered sounds
#include "layers/synth_layered_configuration.h"
#include "layers/synth_layered_engine.h"
#include "drum/synth_drum_kit_configuration.h"

#include "analysis/synth_analyzer.h"

// Include wave helper
#include "core/synth_live.h"
#include "core/synth_stats.h"
#include "core/wave_helper.h"

#include "time/bpm_manager.h"

using namespace godot;

void register_core_classes() {
	// Register core classes
	GDREGISTER_CLASS(WaveHelperCache);
	GDREGISTER_CLASS(PitchHelper);
	GDREGISTER_CLASS(SynthNoteContext);
	GDREGISTER_ABSTRACT_CLASS(ModulationSource);
	GDREGISTER_CLASS(ModulatedParameter);
	GDREGISTER_ABSTRACT_CLASS(SynthAudioEffect);
	GDREGISTER_CLASS(EffectChain);
	GDREGISTER_ABSTRACT_CLASS(AudioStreamGeneratorEngine);
	GDREGISTER_CLASS(SynthVoice);
	GDREGISTER_INTERNAL_CLASS(SynthVoicePool);
	GDREGISTER_CLASS(SynthOfflineRenderer);
	GDREGISTER_CLASS(SynthOfflineMixer);
	GDREGISTER_ABSTRACT_CLASS(ConfigurationPrototype);
	GDREGISTER_ABSTRACT_CLASS(SynthPreset);
	GDREGISTER_CLASS(SynthMacro);
	GDREGISTER_CLASS(SynthTuning);
	GDREGISTER_ABSTRACT_CLASS(SynthConfiguration);
	GDREGISTER_CLASS(SynthAudioStream);
	GDREGISTER_CLASS(SynthAudioStreamPlayback);
	GDREGISTER_CLASS(SynthSpeakerStream); // Exposed: a scene saved while running holds one
	GDREGISTER_INTERNAL_CLASS(SynthSpeakerPlayback);
	GDREGISTER_INTERNAL_CLASS(SynthDriverPlayback);
	GDREGISTER_CLASS(AudioSynthPlayer);
	GDREGISTER_ABSTRACT_CLASS(SynthStats);
	GDREGISTER_ABSTRACT_CLASS(SynthLive);
}

void register_filters() {
	GDREGISTER_ABSTRACT_CLASS(FilterEffect);
	GDREGISTER_ABSTRACT_CLASS(StateVariableFilter);
	GDREGISTER_CLASS(LowPassFilter);
	GDREGISTER_CLASS(HighPassFilter);
	GDREGISTER_CLASS(BandPassFilter);
	GDREGISTER_CLASS(ShelfFilter);
	GDREGISTER_CLASS(MoogFilter);
	GDREGISTER_CLASS(SteinerParkerFilter);
	GDREGISTER_CLASS(MS20Filter);
	GDREGISTER_CLASS(FormantFilter);
	GDREGISTER_CLASS(NotchFilter);
}

void register_delay_effects() {
	GDREGISTER_CLASS(DelayEffect);
	GDREGISTER_CLASS(PingPongDelay);
	GDREGISTER_CLASS(FilteredDelay);
	GDREGISTER_CLASS(MultiTapDelay);
	GDREGISTER_CLASS(TapeDelay);
	GDREGISTER_CLASS(ReverseDelay);
	GDREGISTER_CLASS(CombFilterDelay);
	GDREGISTER_CLASS(SynthStringResonator);
}

void register_modulation_effects() {
	GDREGISTER_ABSTRACT_CLASS(ModulationEffect);
	GDREGISTER_CLASS(Chorus);
	GDREGISTER_CLASS(Flanger);
	GDREGISTER_CLASS(Phaser);
}

void register_distortion_effects() {
	GDREGISTER_ABSTRACT_CLASS(DistortionEffect);
	GDREGISTER_CLASS(ClipDistortion);
	GDREGISTER_CLASS(WaveShaperDistortion);
	GDREGISTER_CLASS(FoldbackDistortion);
	GDREGISTER_CLASS(BitcrushDistortion);
	GDREGISTER_CLASS(OverdriveDistortion);
	GDREGISTER_CLASS(FuzzDistortion);
	GDREGISTER_CLASS(RectifierDistortion);
}

void register_spatial_effects() {
	// Meant for SynthConfiguration.master_effect_chain (runs once on the mix);
	// in a per-voice effect chain every voice runs its own copy.
	GDREGISTER_CLASS(Reverb);
}

void register_effects() {
	register_filters();
	register_delay_effects();
	register_modulation_effects();
	register_distortion_effects();
	register_spatial_effects();
}

void register_modulation_sources() {
	// Register modulation sources
	GDREGISTER_CLASS(ADSR);
	GDREGISTER_CLASS(LFO);

	// Register our new modulation sources
	GDREGISTER_CLASS(VelocityModSource);
	GDREGISTER_CLASS(KeyboardTrackingModSource);
	GDREGISTER_CLASS(NoteDurationModSource);
	GDREGISTER_CLASS(ArticulationModSource);
	GDREGISTER_CLASS(SynthExpressionModSource);
	GDREGISTER_CLASS(SynthMacroModSource);
	GDREGISTER_CLASS(SynthCurveModSource);
	GDREGISTER_CLASS(SynthStepModSource);
	GDREGISTER_CLASS(SynthRandomModSource);
	GDREGISTER_CLASS(SynthLevelModSource);
}

void register_va_classes() {
	// Register VA synth classes
	GDREGISTER_CLASS(VAOscillatorEngine);
	GDREGISTER_CLASS(VAConfigurationPrototype);
	GDREGISTER_CLASS(VASynthConfiguration);
	GDREGISTER_ABSTRACT_CLASS(VASynthPreset);
	GDREGISTER_CLASS(VADefaultPreset);
	GDREGISTER_CLASS(UIAcceptPreset);
	GDREGISTER_CLASS(UIDeclinePreset);
	GDREGISTER_CLASS(UIHoverPreset);
	GDREGISTER_CLASS(UIConfirmPreset);
	GDREGISTER_CLASS(UIErrorPreset);
	GDREGISTER_CLASS(UINotificationPreset);
	GDREGISTER_CLASS(WindPreset);
	GDREGISTER_CLASS(FootstepPreset);
	GDREGISTER_CLASS(WaterDropPreset);
	GDREGISTER_CLASS(LaserBeamPreset);
	GDREGISTER_CLASS(ExplosionPreset);
	GDREGISTER_CLASS(GunShotPreset);
	GDREGISTER_CLASS(BassPreset);
	GDREGISTER_CLASS(LeadSynthPreset);
	GDREGISTER_CLASS(PadSynthPreset);
	GDREGISTER_CLASS(KickDrumPreset);
	GDREGISTER_CLASS(SnareDrumPreset);
	GDREGISTER_CLASS(HiHatPreset);
	GDREGISTER_CLASS(ArpeggiatorPreset);
}

void register_chord_classes() {
	// Register Chord synth classes
	GDREGISTER_CLASS(ChordOscillatorEngine);
	GDREGISTER_CLASS(ChordConfigurationPrototype);
	GDREGISTER_CLASS(ChordSynthConfiguration);
	GDREGISTER_ABSTRACT_CLASS(ChordSynthPreset);
	GDREGISTER_CLASS(ChordDefaultPreset);
}

void register_resonator_classes() {
	GDREGISTER_CLASS(ResonatorEngine);
	GDREGISTER_CLASS(ResonatorConfigurationPrototype);
	GDREGISTER_CLASS(ResonatorSynthConfiguration);
	GDREGISTER_ABSTRACT_CLASS(ResonatorSynthPreset);
	GDREGISTER_CLASS(NylonStringPreset);
	GDREGISTER_CLASS(HarpPreset);
	GDREGISTER_CLASS(MarimbaPreset);
	GDREGISTER_CLASS(BellPreset);
	GDREGISTER_CLASS(GlassPreset);
}

void register_formant_classes() {
	GDREGISTER_CLASS(SynthFormantEngine);
	GDREGISTER_CLASS(SynthFormantConfigurationPrototype);
	GDREGISTER_CLASS(SynthFormantConfiguration);
	GDREGISTER_ABSTRACT_CLASS(SynthFormantPreset);
	GDREGISTER_CLASS(SynthChoirAahPreset);
	GDREGISTER_CLASS(SynthChoirOohPreset);
	GDREGISTER_CLASS(SynthMonsterRoarPreset);
	GDREGISTER_CLASS(SynthCreatureGrowlPreset);
	GDREGISTER_CLASS(SynthGhostOohPreset);
	GDREGISTER_CLASS(SynthRobotVoicePreset);
	GDREGISTER_CLASS(SynthCritterChirpPreset);
}

void register_sample_classes() {
	GDREGISTER_CLASS(SynthSampleEngine);
	GDREGISTER_CLASS(SynthSampleConfiguration);
}

void register_drum_classes() {
	GDREGISTER_CLASS(SynthDrumEngine);
	GDREGISTER_CLASS(SynthDrumConfigurationPrototype);
	GDREGISTER_CLASS(SynthDrumConfiguration);
	GDREGISTER_ABSTRACT_CLASS(SynthDrumPreset);
	GDREGISTER_CLASS(SynthKickDeepPreset);
	GDREGISTER_CLASS(SynthKickPunchPreset);
	GDREGISTER_CLASS(SynthSnareTightPreset);
	GDREGISTER_CLASS(SynthClosedHatPreset);
	GDREGISTER_CLASS(SynthOpenHatPreset);
	GDREGISTER_CLASS(SynthClapPreset);
	GDREGISTER_CLASS(SynthTomPreset);
	GDREGISTER_CLASS(SynthRimshotPreset);
	GDREGISTER_CLASS(SynthCowbellPreset);
	GDREGISTER_CLASS(SynthCymbalPreset);
}

void register_analysis_classes() {
	GDREGISTER_CLASS(SynthAnalyzer);
}

void register_sequencer() {
	GDREGISTER_CLASS(BPMManager);
	GDREGISTER_CLASS(BPMEvent);
}

void initialize_gdextension_types(ModuleInitializationLevel p_level) {
	if (p_level == MODULE_INITIALIZATION_LEVEL_SCENE) {
		// Register core classes
		register_core_classes();

		// Register modulation sources
		register_modulation_sources();

		// Register synthesizer audio effects
		register_effects();

		// Register VA synth classes
		register_va_classes();

		// Register Chord synth classes
		// TODO: fix chord engine
		// register_chord_classes();

		// Register the resonator engine
		register_resonator_classes();

		register_drum_classes();
		register_formant_classes();
		register_sample_classes();

		GDREGISTER_CLASS(SynthLayer);
		GDREGISTER_CLASS(SynthLayeredConfiguration);
		GDREGISTER_CLASS(SynthLayeredEngine);
		GDREGISTER_CLASS(SynthDrumKitPiece);
		GDREGISTER_CLASS(SynthDrumKitConfiguration);

		register_analysis_classes();

		register_sequencer();
	}
}

namespace {
// The players are gone by now, but the audio thread runs on: it mixes a playback that sounded at
// quit once more, to fade it out, and then leaves it alone. The classes of the extension must not
// go away before that, so this waits for one whole mix.
void wait_for_last_mix() {
	AudioServer *server = AudioServer::get_singleton();
	if (server == nullptr || !(SynthAudioStreamPlayback::has_remaining() || SynthDriverPlayback::has_remaining())) {
		return;
	}
	using Clock = std::chrono::steady_clock;
	const Clock::time_point start = Clock::now();
	const auto elapsed = [&]() { return std::chrono::duration<double>(Clock::now() - start).count(); };
	const auto last_mix = [&]() { return elapsed() - server->get_time_since_last_mix(); };
	// A driver can ask for less than the AudioServer mixes at a time (512 frames).
	const double least = 2.0 * 512.0 / std::max(server->get_mix_rate(), 8000.0f);
	// A driver that has stopped must not keep the game from closing.
	const double most = 0.3;
	double seen = last_mix();
	int mixes = 0;
	// When the second mix starts, the first is over.
	while ((mixes < 2 || elapsed() < least) && elapsed() < most) {
		std::this_thread::sleep_for(std::chrono::milliseconds(1));
		const double latest = last_mix();
		if (latest > seen + 0.0005) {
			mixes++;
			seen = latest;
		}
	}
}
} // namespace

void uninitialize_gdextension_types(ModuleInitializationLevel p_level) {
	if (p_level == MODULE_INITIALIZATION_LEVEL_SCENE) {
		SynthLive::detach();
		wait_for_last_mix();
		SynthDriverPlayback::keep_remaining_alive();
		SynthAudioStreamPlayback::keep_remaining_alive();
	}
}

extern "C" {
// Initialization
GDE_EXPORT GDExtensionBool synth_library_init(GDExtensionInterfaceGetProcAddress p_get_proc_address, GDExtensionClassLibraryPtr p_library, GDExtensionInitialization *r_initialization) {
	GDExtensionBinding::InitObject init_obj(p_get_proc_address, p_library, r_initialization);
	init_obj.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	init_obj.register_initializer(initialize_gdextension_types);
	init_obj.register_terminator(uninitialize_gdextension_types);

	return init_obj.init();
}
}
