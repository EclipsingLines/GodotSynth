extends SceneTree
# Conformance suite for every concrete SynthAudioEffect and ModulationSource.
# Classes come from ClassDB, so a new one is covered without editing the generic checks.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_effects.gd

# Checks that fail today, as "check name": "reason; evidence". A listed check that fails
# prints XFAIL. One that passes, or never runs, fails the run: remove it from this table.
# XFAIL lines are printed last, so that verify.sh's first 40 matching lines show real failures.
const KNOWN_FAILURES := {
	"ArticulationModSource: within range when configured": "min_value and max_value are ignored; finite values 0.000..1.000, range 0.200..0.700",
	"BandPassFilter: bounded with cutoff at mod_max @44100": "Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite",
	"BandPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @44100": "Chamberlin SVF is unstable at high cutoff; unbounded from 8000 Hz (4 of 9 cutoffs)",
	"BandPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": "Chamberlin SVF is unstable at high cutoff; unbounded from 20000 Hz (1 of 9 cutoffs)",
	"BandPassFilter: bounded with cutoff at mod_max @48000": "Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite",
	"BandPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @48000": "Chamberlin SVF is unstable at high cutoff; unbounded from 10000 Hz (3 of 9 cutoffs)",
	"BandPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": "Chamberlin SVF is unstable at high cutoff; unbounded from 20000 Hz (1 of 9 cutoffs)",
	"BitcrushDistortion: a 1 kHz tone survives the defaults @44100": "hold length grows with sample_rate, up to sr/2 samples; 1 kHz at -69.6 dB",
	"BitcrushDistortion: sample_rate 1 means no downsampling @44100": "hold length grows with sample_rate, up to sr/2 samples; 1 kHz at -174.0 dB",
	"BitcrushDistortion: a 1 kHz tone survives the defaults @48000": "hold length grows with sample_rate, up to sr/2 samples; 1 kHz at -77.6 dB",
	"BitcrushDistortion: sample_rate 1 means no downsampling @48000": "hold length grows with sample_rate, up to sr/2 samples; 1 kHz at -174.0 dB",
	"FilteredDelay: silent after tail @44100": "resonance gain puts the feedback loop above 1; peak after tail render 0.002533, process_sample 0.256156",
	"FilteredDelay: echo high-pass cuts lows @44100": "the 'high-pass' is a second low-pass; 100.0 Hz echo: -14.1 dB at hp_freq 0.0, -0.0 dB at 0.8",
	"FilteredDelay: silent after tail @48000": "resonance gain puts the feedback loop above 1; peak after tail render 0.002349, process_sample 0.253118",
	"FilteredDelay: echo high-pass cuts lows @48000": "the 'high-pass' is a second low-pass; 100.0 Hz echo: -14.1 dB at hp_freq 0.0, -0.0 dB at 0.8",
	"FormantFilter: runtime change of vowel_position is heard @44100": "coefficients are only rebuilt from, and compared with, base_value; 0.0 -> 4.0: output unchanged for 3.9 s",
	"FormantFilter: moves to the new vowel after a change @44100": "coefficients are only rebuilt from, and compared with, base_value; 270 Hz: -34.2 dB as vowel A, -34.2 dB after changing to I",
	"FormantFilter: runtime change of vowel_position is heard @48000": "coefficients are only rebuilt from, and compared with, base_value; 0.0 -> 4.0: output unchanged for 3.9 s",
	"FormantFilter: moves to the new vowel after a change @48000": "coefficients are only rebuilt from, and compared with, base_value; 270 Hz: -34.2 dB as vowel A, -34.2 dB after changing to I",
	"HighPassFilter: bounded with cutoff at mod_max @44100": "Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite",
	"HighPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @44100": "Chamberlin SVF is unstable at high cutoff; unbounded from 8000 Hz (4 of 9 cutoffs)",
	"HighPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": "Chamberlin SVF is unstable at high cutoff; unbounded from 20000 Hz (1 of 9 cutoffs)",
	"HighPassFilter: bounded with cutoff at mod_max @48000": "Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite",
	"HighPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @48000": "Chamberlin SVF is unstable at high cutoff; unbounded from 10000 Hz (3 of 9 cutoffs)",
	"HighPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": "Chamberlin SVF is unstable at high cutoff; unbounded from 20000 Hz (1 of 9 cutoffs)",
	"LFO: within range with wave 8": "super saw sums detuned saws past the amplitude; finite values -1.920..1.920, range -1.000..1.000",
	"LowPassFilter: bounded with cutoff at mod_max @44100": "Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite",
	"LowPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @44100": "Chamberlin SVF is unstable at high cutoff; unbounded from 8000 Hz (4 of 9 cutoffs)",
	"LowPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": "Chamberlin SVF is unstable at high cutoff; unbounded from 20000 Hz (1 of 9 cutoffs)",
	"LowPassFilter: bounded with cutoff at mod_max @48000": "Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite",
	"LowPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @48000": "Chamberlin SVF is unstable at high cutoff; unbounded from 10000 Hz (3 of 9 cutoffs)",
	"LowPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": "Chamberlin SVF is unstable at high cutoff; unbounded from 20000 Hz (1 of 9 cutoffs)",
	"MS20Filter: bounded at defaults @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); non-finite on all signals",
	"MS20Filter: bounded with cutoff at mod_min @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); cutoff = 20.0, peak non-finite",
	"MS20Filter: bounded with cutoff at mod_max @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); cutoff = 20000.0, peak non-finite",
	"MS20Filter: bounded with gain at mod_min @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); gain = -24.0, peak non-finite",
	"MS20Filter: bounded with gain at mod_max @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); gain = 24.0, peak non-finite",
	"MS20Filter: bounded with resonance at mod_min @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); resonance = 0.0, peak non-finite",
	"MS20Filter: bounded with resonance at mod_max @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); resonance = 1.0, peak non-finite",
	"MS20Filter: bounded with saturation at mod_min @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); saturation = 0.0, peak non-finite",
	"MS20Filter: bounded with saturation at mod_max @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); saturation = 1.0, peak non-finite",
	"MS20Filter: silent after tail @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); peak after tail render non-finite, process_sample non-finite",
	"MS20Filter: runtime change of cutoff is heard @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); 1000.0 -> 20000.0: non-finite output",
	"MS20Filter: runtime change of resonance is heard @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); 0.7 -> 0.0: non-finite output",
	"MS20Filter: runtime change of saturation is heard @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); 0.5 -> 1.0: non-finite output",
	"MS20Filter: attenuates the correct side @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); gain is NaN at every probe",
	"MS20Filter: cutoff 250 Hz acts in Hz @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); gain is NaN at every probe",
	"MS20Filter: cutoff 1500 Hz acts in Hz @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); gain is NaN at every probe",
	"MS20Filter: stable over cutoff 20-20000 Hz at resonance 0 @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); unbounded from 20 Hz (9 of 9 cutoffs)",
	"MS20Filter: stable over cutoff 20-20000 Hz at resonance 1 @44100": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); unbounded from 20 Hz (4 of 9 cutoffs)",
	"MS20Filter: bounded at defaults @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); non-finite on all signals",
	"MS20Filter: bounded with cutoff at mod_min @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); cutoff = 20.0, peak non-finite",
	"MS20Filter: bounded with cutoff at mod_max @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); cutoff = 20000.0, peak non-finite",
	"MS20Filter: bounded with gain at mod_min @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); gain = -24.0, peak non-finite",
	"MS20Filter: bounded with gain at mod_max @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); gain = 24.0, peak non-finite",
	"MS20Filter: bounded with resonance at mod_min @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); resonance = 0.0, peak non-finite",
	"MS20Filter: bounded with resonance at mod_max @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); resonance = 1.0, peak non-finite",
	"MS20Filter: bounded with saturation at mod_min @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); saturation = 0.0, peak non-finite",
	"MS20Filter: bounded with saturation at mod_max @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); saturation = 1.0, peak non-finite",
	"MS20Filter: silent after tail @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); peak after tail render non-finite, process_sample non-finite",
	"MS20Filter: runtime change of cutoff is heard @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); 1000.0 -> 20000.0: non-finite output",
	"MS20Filter: runtime change of resonance is heard @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); 0.7 -> 0.0: non-finite output",
	"MS20Filter: runtime change of saturation is heard @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); 0.5 -> 1.0: non-finite output",
	"MS20Filter: attenuates the correct side @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); gain is NaN at every probe",
	"MS20Filter: cutoff 250 Hz acts in Hz @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); gain is NaN at every probe",
	"MS20Filter: cutoff 1500 Hz acts in Hz @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); gain is NaN at every probe",
	"MS20Filter: stable over cutoff 20-20000 Hz at resonance 0 @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); unbounded from 20 Hz (9 of 9 cutoffs)",
	"MS20Filter: stable over cutoff 20-20000 Hz at resonance 1 @48000": "biquad not divided by a0=1+alpha, so unstable (and alpha=inf at resonance 0); unbounded from 20 Hz (3 of 9 cutoffs)",
	"MoogFilter: bounded with resonance at mod_max @44100": "feedback gain turns positive at high resonance; resonance = 1.0, peak non-finite",
	"MoogFilter: cutoff 250 Hz acts in Hz @44100": "cutoff tuned against the sample rate, not Nyquist; 62.5 Hz -12.5 dB, 250.0 Hz -46.0 dB, 1000.0 Hz -92.1 dB",
	"MoogFilter: cutoff 1500 Hz acts in Hz @44100": "cutoff tuned against the sample rate, not Nyquist; 375.0 Hz -12.7 dB, 1500.0 Hz -46.0 dB, 6000.0 Hz -92.2 dB",
	"MoogFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": "feedback gain turns positive at high resonance; unbounded from 1000 Hz (7 of 9 cutoffs)",
	"MoogFilter: bounded with resonance at mod_max @48000": "feedback gain turns positive at high resonance; resonance = 1.0, peak non-finite",
	"MoogFilter: cutoff 250 Hz acts in Hz @48000": "cutoff tuned against the sample rate, not Nyquist; 62.5 Hz -12.5 dB, 250.0 Hz -46.0 dB, 1000.0 Hz -92.1 dB",
	"MoogFilter: cutoff 1500 Hz acts in Hz @48000": "cutoff tuned against the sample rate, not Nyquist; 375.0 Hz -12.7 dB, 1500.0 Hz -46.0 dB, 6000.0 Hz -92.2 dB",
	"MoogFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": "feedback gain turns positive at high resonance; unbounded from 1000 Hz (7 of 9 cutoffs)",
	"MultiTapDelay: silent after tail @44100": "tail length ignores that the summed taps feed back; peak after tail render 0.050521, process_sample 0.028785",
	"MultiTapDelay: silent after tail @48000": "tail length ignores that the summed taps feed back; peak after tail render 0.050521, process_sample 0.04079",
	"NotchFilter: silent after tail @44100": "cutoff in Hz is used as a 0..1 fraction of Nyquist; peak after tail render 0.002454, process_sample 0.003706",
	"NotchFilter: runtime change of resonance is heard @44100": "resonance is read into an unused variable; 0.0 -> 1.0: output unchanged for 3.9 s",
	"NotchFilter: attenuates the correct side @44100": "cutoff in Hz is used as a 0..1 fraction of Nyquist; 100.0 Hz 0.0 dB, 1000.0 Hz 0.0 dB, 8000.0 Hz 0.0 dB",
	"NotchFilter: cutoff 250 Hz acts in Hz @44100": "cutoff in Hz is used as a 0..1 fraction of Nyquist; 62.5 Hz 0.0 dB, 250.0 Hz -0.0 dB, 1000.0 Hz -0.0 dB",
	"NotchFilter: cutoff 1500 Hz acts in Hz @44100": "cutoff in Hz is used as a 0..1 fraction of Nyquist; 375.0 Hz -0.0 dB, 1500.0 Hz -0.0 dB, 6000.0 Hz -0.0 dB",
	"NotchFilter: stable over cutoff 20-20000 Hz at resonance 0 @44100": "cutoff in Hz is used as a 0..1 fraction of Nyquist; unbounded from 20000 Hz (1 of 9 cutoffs)",
	"NotchFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": "cutoff in Hz is used as a 0..1 fraction of Nyquist; unbounded from 20000 Hz (1 of 9 cutoffs)",
	"NotchFilter: bounded with cutoff at mod_max @48000": "cutoff in Hz is used as a 0..1 fraction of Nyquist; cutoff = 20000.0, peak 193.955048",
	"NotchFilter: silent after tail @48000": "cutoff in Hz is used as a 0..1 fraction of Nyquist; peak after tail render 0.001473, process_sample 0.006179",
	"NotchFilter: runtime change of resonance is heard @48000": "resonance is read into an unused variable; 0.0 -> 1.0: output unchanged for 3.9 s",
	"NotchFilter: attenuates the correct side @48000": "cutoff in Hz is used as a 0..1 fraction of Nyquist; 100.0 Hz 0.0 dB, 1000.0 Hz 0.0 dB, 8000.0 Hz 0.0 dB",
	"NotchFilter: cutoff 250 Hz acts in Hz @48000": "cutoff in Hz is used as a 0..1 fraction of Nyquist; 62.5 Hz 0.0 dB, 250.0 Hz 0.0 dB, 1000.0 Hz -0.0 dB",
	"NotchFilter: cutoff 1500 Hz acts in Hz @48000": "cutoff in Hz is used as a 0..1 fraction of Nyquist; 375.0 Hz -0.0 dB, 1500.0 Hz -0.0 dB, 6000.0 Hz -0.0 dB",
	"NotchFilter: stable over cutoff 20-20000 Hz at resonance 0 @48000": "cutoff in Hz is used as a 0..1 fraction of Nyquist; unbounded from 20000 Hz (1 of 9 cutoffs)",
	"NotchFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": "cutoff in Hz is used as a 0..1 fraction of Nyquist; unbounded from 20000 Hz (1 of 9 cutoffs)",
	"OverdriveDistortion: a 1 kHz tone survives tone 1 @44100": "the 'high-pass' is a second low-pass, at 20 Hz when tone is 1; 1 kHz at -1.2 dB with tone 0, -29.2 dB with tone 1",
	"OverdriveDistortion: a 1 kHz tone survives tone 1 @48000": "the 'high-pass' is a second low-pass, at 20 Hz when tone is 1; 1 kHz at -1.2 dB with tone 0, -29.2 dB with tone 1",
	"Reverb: runtime change of pre_delay is heard @44100": "pre_delay is only tested for > 0, its length is unused; 0.02 -> 0.1: output unchanged for 3.9 s",
	"Reverb: runtime change of pre_delay is heard @48000": "pre_delay is only tested for > 0, its length is unused; 0.02 -> 0.1: output unchanged for 3.9 s",
	"ReverseDelay: echoes input arriving after 1.3 s @44100": "only records into the part it plays once per 2 s buffer; impulse at 1.3 s, delay 0.5 s: echo peak 0.0 in the next 2.5 s",
	"ReverseDelay: echoes input arriving after 1.3 s @48000": "only records into the part it plays once per 2 s buffer; impulse at 1.3 s, delay 0.5 s: echo peak 0.0 in the next 2.5 s",
	"ShelfFilter: gain acts in dB @44100": "A should be 10^(gain/40), so the dB gain is doubled; asked for -12 dB, 100 Hz is at -23.7 dB",
	"ShelfFilter: gain acts in dB @48000": "A should be 10^(gain/40), so the dB gain is doubled; asked for -12 dB, 100 Hz is at -23.7 dB",
	"SteinerParkerFilter: bounded at defaults @44100": "resonance is used as damping: none at 0, unstable when large; sine peaks 314.692261 (direct), 720.698608 (render)",
	"SteinerParkerFilter: bounded with cutoff at mod_max @44100": "resonance is used as damping: none at 0, unstable when large; cutoff = 20000.0, peak non-finite",
	"SteinerParkerFilter: bounded with resonance at mod_min @44100": "resonance is used as damping: none at 0, unstable when large; resonance = 0.0, peak 718.072998",
	"SteinerParkerFilter: silent after tail @44100": "resonance is used as damping: none at 0, unstable when large; peak after tail render 720.697937, process_sample 205.889069",
	"SteinerParkerFilter: stable over cutoff 20-20000 Hz at resonance 0 @44100": "resonance is used as damping: none at 0, unstable when large; unbounded from 7000 Hz (4 of 9 cutoffs)",
	"SteinerParkerFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": "resonance is used as damping: none at 0, unstable when large; unbounded from 4000 Hz (6 of 9 cutoffs)",
	"SteinerParkerFilter: bounded at defaults @48000": "resonance is used as damping: none at 0, unstable when large; sine peaks 314.608673 (direct), 700.654602 (render)",
	"SteinerParkerFilter: bounded with cutoff at mod_max @48000": "resonance is used as damping: none at 0, unstable when large; cutoff = 20000.0, peak non-finite",
	"SteinerParkerFilter: bounded with resonance at mod_min @48000": "resonance is used as damping: none at 0, unstable when large; resonance = 0.0, peak 700.403687",
	"SteinerParkerFilter: silent after tail @48000": "resonance is used as damping: none at 0, unstable when large; peak after tail render 700.654602, process_sample 210.877701",
	"SteinerParkerFilter: stable over cutoff 20-20000 Hz at resonance 0 @48000": "resonance is used as damping: none at 0, unstable when large; unbounded from 10000 Hz (3 of 9 cutoffs)",
	"SteinerParkerFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": "resonance is used as damping: none at 0, unstable when large; unbounded from 4000 Hz (6 of 9 cutoffs)",
	"TapeDelay: echo high-pass cuts lows @44100": "the 'high-pass' is a second low-pass; 40.0 Hz echo: -7.0 dB at filtering 0.0, -0.1 dB at 1.0",
	"TapeDelay: echo high-pass cuts lows @48000": "the 'high-pass' is a second low-pass; 40.0 Hz echo: -7.0 dB at filtering 0.0, -0.1 dB at 1.0",
}

const RATES: Array[int] = [44100, 48000]
const SEED := 12345
# +32 dB over a full-scale input: twice the largest gain any parameter range asks for by
# design (RectifierDistortion: drive 10 x output_gain 2). An unstable filter goes far past it.
const BOUND := 40.0
# With default parameters. Healthy effects peak at about 2 or less; the listed ones reach 5 by design
# (foldback and rectifier make their own level). A new effect louder than this needs an entry here.
const DEFAULTS_BOUND := 3.0
const DEFAULTS_BOUND_BY_CLASS := {"FoldbackDistortion": 8.0, "RectifierDistortion": 8.0}
# -60 dBFS, the level the get_tail_length() formulas themselves decay to.
const SILENCE := 0.001
# Allowed past get_tail_length(). The delay formulas count repeats of the delay time, which can
# end one repeat early, so an effect with a tail gets one more default 0.5 s repeat.
const TAIL_MARGIN := 0.6
# An effect that reports no tail only has to ring out: 0.1 s is over 100 time constants of a
# 1 kHz filter at its default resonance.
const NO_TAIL_MARGIN := 0.1
const EXCITE_SECONDS := 0.2
const SINE := 0
const SAW := 3
const NOISE := 7

# Settings a check needs so that it measures what it is named after. The "defaults" checks
# ignore this table; every other check starts from it.
const BASE_SETUP := {
	# Q near 0.7 to 1. The default resonance of 0 is covered by the defaults checks.
	"MS20Filter": {"resonance": 0.7},
	"SteinerParkerFilter": {"resonance": 0.1},
	# A shelf at 0 dB does nothing.
	"ShelfFilter": {"gain": -12.0},
}
# Extra setup for the runtime change of one parameter that only acts in some mode.
const RUNTIME_SETUP := {
	"RectifierDistortion.asymmetry": {"mode": 2.0},
}
# Inherited parameters a class does not use by design (FilterEffect gives all filters
# cutoff, resonance and gain; gain is for shelf filters, see filter_effect.h).
const UNUSED := {
	"LowPassFilter": ["gain"],
	"HighPassFilter": ["gain"],
	"BandPassFilter": ["gain"],
	"NotchFilter": ["gain"],
	"MoogFilter": ["gain"],
	"MS20Filter": ["gain"],
	"SteinerParkerFilter": ["gain"],
	"ShelfFilter": ["resonance"],
	"FormantFilter": ["cutoff", "resonance", "gain"],
}
# Parameters that only act on the stereo path, which GDScript reaches through the master chain.
const STEREO_ONLY := {
	"Reverb": ["width"],
}
# Response type of every FilterEffect. A new filter has to be added here.
const FILTER_KIND := {
	"LowPassFilter": "low",
	"MoogFilter": "low",
	"MS20Filter": "low",
	"SteinerParkerFilter": "low",
	"HighPassFilter": "high",
	"BandPassFilter": "band",
	"NotchFilter": "notch",
	"ShelfFilter": "shelf",
	"FormantFilter": "formant",
}

var failures: Array[String] = []
var ran := {}
var xfails: Array[String] = []
var finished := false

func check(name: String, ok: bool, detail: String) -> void:
	ran[name] = true
	if KNOWN_FAILURES.has(name):
		if ok:
			print("FAIL " + name + ": unexpectedly passes, remove it from the known failures")
			failures.append(name)
		else:
			xfails.append("XFAIL " + name + ": " + detail)
		return
	print(("PASS " if ok else "FAIL ") + name + ": " + detail)
	if not ok:
		failures.append(name)

# --- helpers -------------------------------------------------------------

func concrete_classes(base: String) -> Array[String]:
	var out: Array[String] = []
	for c in ClassDB.get_inheriters_from_class(base):
		if ClassDB.can_instantiate(c):
			out.append(c)
	out.sort()
	return out

func param_names(cls: String) -> Array[String]:
	var fx: SynthAudioEffect = ClassDB.instantiate(cls)
	var out: Array[String] = []
	for k in fx.get_parameters().keys():
		out.append(String(k))
	out.sort()
	return out

func set_param(fx: SynthAudioEffect, name: String, value: float) -> void:
	var p: ModulatedParameter = fx.get_parameter(name)
	p.base_value = value

# A new effect with BASE_SETUP (unless raw) and then `values` applied, ready at `sr`.
func make(cls: String, sr: int, values := {}, raw := false) -> SynthAudioEffect:
	var fx: SynthAudioEffect = ClassDB.instantiate(cls)
	if not raw:
		var base: Dictionary = BASE_SETUP.get(cls, {})
		for k: String in base:
			set_param(fx, k, base[k])
	for k: String in values:
		set_param(fx, k, values[k])
	fx.set_sample_rate(sr)
	fx.reset()
	return fx

func context() -> SynthNoteContext:
	var c := SynthNoteContext.new()
	c.note_on(60.0, 1.0)
	return c

# "impulse", "sine" (1 kHz) or "noise" (fixed seed): `length` samples, silent after `active`.
func signal_of(kind: String, sr: int, active: int, length: int, freq := 1000.0, amp := 0.5) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(length)
	var rng := RandomNumberGenerator.new()
	rng.seed = SEED
	match kind:
		"impulse":
			out[0] = 1.0
		"sine":
			for i in active:
				out[i] = amp * sin(TAU * freq * float(i) / float(sr))
		"noise":
			for i in active:
				out[i] = rng.randf_range(-amp, amp)
	return out

# An impulse, then a 1 kHz sine, then noise, `part` samples each, followed by `rest` of silence.
func combined(sr: int, part: int, rest: int) -> PackedFloat32Array:
	var out := signal_of("impulse", sr, part, part)
	out.append_array(signal_of("sine", sr, part, part))
	out.append_array(signal_of("noise", sr, part, part))
	var silence := PackedFloat32Array()
	silence.resize(rest)
	out.append_array(silence)
	return out

func process(fx: SynthAudioEffect, input: PackedFloat32Array) -> PackedFloat32Array:
	var ctx := context()
	var out := PackedFloat32Array()
	out.resize(input.size())
	for i in input.size():
		out[i] = fx.process_sample(input[i], ctx)
	return out

# Peak of |s| over [from, size); INF if any sample is NaN or infinite.
func peak(s: PackedFloat32Array, from := 0) -> float:
	var p := 0.0
	for i in range(from, s.size()):
		var v := absf(s[i])
		if not is_finite(v):
			return INF
		p = maxf(p, v)
	return p

func stereo_peak(s: PackedVector2Array, from := 0) -> float:
	var p := 0.0
	for i in range(from, s.size()):
		var v := s[i]
		if not (is_finite(v.x) and is_finite(v.y)):
			return INF
		p = maxf(p, maxf(absf(v.x), absf(v.y)))
	return p

func level_text(p: float) -> String:
	return "non-finite" if p == INF else str(snappedf(p, 0.000001))

func rms(s: PackedFloat32Array, from: int, to: int) -> float:
	var sum := 0.0
	for i in range(from, to):
		sum += s[i] * s[i]
	return sqrt(sum / float(maxi(to - from, 1)))

# Amplitude of one frequency component over samples[from, to) (Goertzel).
func tone_level(s: PackedFloat32Array, from: int, to: int, freq: float, sr: int) -> float:
	var w := TAU * freq / float(sr)
	var c := 2.0 * cos(w)
	var s1 := 0.0
	var s2 := 0.0
	for i in range(from, to):
		var s0: float = s[i] + c * s1 - s2
		s2 = s1
		s1 = s0
	var re := s1 - s2 * cos(w)
	var im := s2 * sin(w)
	return 2.0 * sqrt(re * re + im * im) / float(to - from)

# Steady-state gain in dB of `fx` for a sine at `freq`: 0.2 s to settle, 0.1 s measured.
# NAN if the output is not finite.
func gain_db(fx: SynthAudioEffect, freq: float, sr: int) -> float:
	var n := int(0.3 * sr)
	var from := int(0.2 * sr)
	var out := process(fx, signal_of("sine", sr, n, n, freq, 0.25))
	if peak(out) == INF:
		return NAN
	return linear_to_db(maxf(tone_level(out, from, n, freq, sr), 1.0e-9) / 0.25)

# Offline-render voice: a sine, saw or noise note; `click` makes it a few samples long.
func make_config(wave: int, click := false) -> VASynthConfiguration:
	var sound := VASynthConfiguration.new()
	sound.waveform_modulation = ModulatedParameter.new()
	var amp := ModulatedParameter.new()
	amp.base_value = 0.0
	amp.mod_amount = 1.0
	amp.mod_type = 0
	var adsr := ADSR.new()
	adsr.attack = 0.00001 if click else 0.01
	adsr.decay = 0.0005 if click else 0.05
	adsr.sustain_level = 0.0 if click else 1.0
	adsr.release = 0.05
	amp.source = adsr
	sound.amplitude_modulation = amp
	sound.pitch_modulation = ModulatedParameter.new()
	var pw := ModulatedParameter.new()
	pw.base_value = 0.5
	sound.pulse_width_modulation = pw
	sound.bottom_waveform = wave
	sound.middle_waveform = wave
	sound.top_waveform = wave
	return sound

func with_master(config: SynthConfiguration, effect: SynthAudioEffect) -> SynthConfiguration:
	var chain := EffectChain.new()
	chain.add_effect(effect)
	config.master_effect_chain = chain
	return config

# A 1 kHz note (or click, or noise) released at EXCITE_SECONDS, through `fx` on the master chain.
func render(fx: SynthAudioEffect, kind: String, sr: int, seconds: float) -> PackedVector2Array:
	var config := make_config(NOISE if kind == "noise" else SINE, kind == "impulse")
	if fx != null:
		config = with_master(config, fx)
	var note := 69.0 + 12.0 * log(1000.0 / 440.0) / log(2.0)
	return SynthOfflineRenderer.render_note_stereo(config, note, 1.0, seconds, EXCITE_SECONDS, sr)

# --- generic effect checks ------------------------------------------------

func check_bounded(cls: String, sr: int) -> void:
	var active := int(EXCITE_SECONDS * sr)
	# Defaults: exactly what a user gets, on both paths.
	var worst := 0.0
	var parts: Array[String] = []
	for kind in ["impulse", "sine", "noise"]:
		var p := peak(process(make(cls, sr, {}, true), signal_of(kind, sr, active, active * 2)))
		var r := stereo_peak(render(make(cls, sr, {}, true), kind, sr, 0.5))
		worst = maxf(worst, maxf(p, r))
		parts.append("%s %s / %s" % [kind, level_text(p), level_text(r)])
	var limit: float = DEFAULTS_BOUND_BY_CLASS.get(cls, DEFAULTS_BOUND)
	check("%s: bounded at defaults @%d" % [cls, sr], worst <= limit,
			"peak process_sample / render: %s; limit %.0f" % [", ".join(parts), limit])

	# Each parameter at both ends of its range.
	for name in param_names(cls):
		for end in ["mod_min", "mod_max"]:
			var probe: SynthAudioEffect = ClassDB.instantiate(cls)
			var p: ModulatedParameter = probe.get_parameter(name)
			var value: float = p.mod_min if end == "mod_min" else p.mod_max
			var part := int(0.08 * sr)
			worst = peak(process(make(cls, sr, {name: value}), combined(sr, part, part)))
			worst = maxf(worst, stereo_peak(render(make(cls, sr, {name: value}), "sine", sr, 0.25)))
			check("%s: bounded with %s at %s @%d" % [cls, name, end, sr], worst <= BOUND,
					"%s = %s, peak %s, limit %.0f" % [name, value, level_text(worst), BOUND])

func check_tail(cls: String, sr: int) -> void:
	var tail: float = make(cls, sr, {}, true).get_tail_length()
	var margin := TAIL_MARGIN if tail > 0.0 else NO_TAIL_MARGIN
	# Master chain: a 1 kHz note that has ended by EXCITE_SECONDS + 0.1 s.
	var start := int((EXCITE_SECONDS + 0.1 + tail + margin) * sr)
	var out := render(make(cls, sr, {}, true), "sine", sr, float(start) / sr + 0.6)
	var rendered := stereo_peak(out, start) if out.size() > start else INF
	# process_sample: impulse, sine and noise bursts in a row, at full scale like the note.
	var part := int(EXCITE_SECONDS / 3.0 * sr)
	var from := 3 * part + int((tail + margin) * sr)
	var input := combined(sr, part, from + int(0.6 * sr) - 3 * part)
	for i in range(part, 3 * part):
		input[i] *= 2.0
	var direct := peak(process(make(cls, sr, {}, true), input), from)
	check("%s: silent after tail @%d" % [cls, sr], maxf(rendered, direct) < SILENCE,
			"tail %.3f s + %.1f s margin, then peak: render %s, process_sample %s; limit %s" % [tail, margin, level_text(rendered), level_text(direct), str(SILENCE)])

# Each parameter moved 10% of its range (at least 1 for the stepped and wide ones) toward the
# farther end: enough that a duplicate() which drops one shows, without leaving the stable region.
func non_default_values(cls: String) -> Dictionary:
	var fx := make(cls, 44100)
	var values := {}
	for name in param_names(cls):
		var p: ModulatedParameter = fx.get_parameter(name)
		var span := p.mod_max - p.mod_min
		var step := 0.1 * span
		if span >= 2.0:
			step = maxf(step, 1.0)
		values[name] = p.base_value + (step if p.mod_max - p.base_value >= p.base_value - p.mod_min else -step)
	return values

# Difference of two samples; a duplicate that blows up exactly like its original still matches.
func sample_diff(x: float, y: float) -> float:
	if is_finite(x) and is_finite(y):
		return absf(x - y)
	return 0.0 if str(x) == str(y) else INF

# A voice's effect_chain is a copy made by the C++ duplicate() of each effect (the engine never
# runs the original), so a rendered note must equal the original's process_sample() over the same
# dry note. Stereo effects use process_sample() here too.
func check_duplicate(cls: String, sr: int) -> void:
	var variants: Array[String] = [""]
	if cls == "ShelfFilter":
		variants.append(" (high shelf)")
	for variant in variants:
		var original := make(cls, sr, non_default_values(cls))
		var source := make(cls, sr, non_default_values(cls))
		if not variant.is_empty():
			original.call("set_high_shelf")
			source.call("set_high_shelf")
		# Long enough to hear the first echo of a delay line at these settings.
		var names := param_names(cls)
		var seconds := 2.4 if names.has("delay_time") or names.has("base_delay") else 0.5
		# The note is held: an idle voice would stop calling the effect.
		var dry := SynthOfflineRenderer.render_note(make_config(SAW), 57.0, 1.0, seconds, -1.0, sr)
		var config := make_config(SAW)
		var chain := EffectChain.new()
		chain.add_effect(source)
		config.effect_chain = chain
		var wet := SynthOfflineRenderer.render_note(config, 57.0, 1.0, seconds, -1.0, sr)
		var out := process(original, dry)
		var diff := 0.0 if wet.size() == out.size() else INF
		for i in mini(wet.size(), out.size()):
			diff = maxf(diff, sample_diff(wet[i], out[i]))
		check("%s: duplicate matches original%s @%d" % [cls, variant, sr], diff < 1.0e-5,
				"largest difference %s" % level_text(diff))

# Two identical effects in lockstep over noise; one gets a new base value after 0.1 s.
func check_runtime_change(cls: String, sr: int) -> void:
	for name in param_names(cls):
		if name in UNUSED.get(cls, []):
			continue
		# stereo_phase (modulation effects) only separates the two channels' LFOs.
		if name == "stereo_phase" or name in STEREO_ONLY.get(cls, []):
			check_stereo_param(cls, name, sr)
			continue
		var setup: Dictionary = RUNTIME_SETUP.get("%s.%s" % [cls, name], {})
		var a := make(cls, sr, setup)
		var b := make(cls, sr, setup)
		var p: ModulatedParameter = b.get_parameter(name)
		# Whichever end of the range is further from the current value.
		var target: float = p.mod_max if p.mod_max - p.base_value >= p.base_value - p.mod_min else p.mod_min
		var from_value := p.base_value
		var ctx := context()
		var change_at := int(0.1 * sr)
		var rng := RandomNumberGenerator.new()
		rng.seed = SEED
		var differs_at := -1
		var finite := true
		var early := 0.0
		for i in 4 * sr:
			if i == change_at:
				p.base_value = target
			var x := rng.randf_range(-0.5, 0.5)
			var ya: float = a.process_sample(x, ctx)
			var yb: float = b.process_sample(x, ctx)
			if not (is_finite(ya) and is_finite(yb)):
				finite = false
				break
			if i < change_at:
				early = maxf(early, absf(ya - yb))
			elif absf(ya - yb) > 1.0e-4:
				differs_at = i
				break
		var ok := finite and early == 0.0 and differs_at >= 0
		var detail := "%s -> %s: " % [from_value, target]
		if not finite:
			detail += "non-finite output"
		elif early != 0.0:
			detail += "the two instances differed before the change (%s)" % early
		elif differs_at < 0:
			detail += "output unchanged for 3.9 s"
		else:
			detail += "output changed %.1f ms later" % (1000.0 * float(differs_at - change_at) / float(sr))
		check("%s: runtime change of %s is heard @%d" % [cls, name, sr], ok, detail)

func check_stereo_param(cls: String, name: String, sr: int) -> void:
	var probe: SynthAudioEffect = ClassDB.instantiate(cls)
	var p: ModulatedParameter = probe.get_parameter(name)
	var low := p.mod_min
	var high := p.mod_max
	if name == "stereo_phase":
		# Cyclic: 0 and 1 are the same phase, so compare in phase with opposite.
		low = 0.0
		high = 0.5
	# A sine note: the noise oscillator differs from render to render.
	var a := render(make(cls, sr, {name: low}), "sine", sr, 1.0)
	var b := render(make(cls, sr, {name: high}), "sine", sr, 1.0)
	var diff := 0.0
	for i in mini(a.size(), b.size()):
		diff = maxf(diff, absf((a[i].x - a[i].y) - (b[i].x - b[i].y)))
	check("%s: %s changes the stereo output @%d" % [cls, name, sr], diff > 1.0e-3,
			"%s %s vs %s: side signal differs by %s" % [name, low, high, diff])

# --- filters --------------------------------------------------------------

func gains(cls: String, sr: int, values: Dictionary, freqs: Array, raw := false) -> Array[float]:
	var out: Array[float] = []
	for f: float in freqs:
		out.append(gain_db(make(cls, sr, values, raw), f, sr))
	return out

func gain_text(freqs: Array, g: Array[float]) -> String:
	var parts: Array[String] = []
	for i in freqs.size():
		parts.append("%s Hz %.1f dB" % [freqs[i], g[i]])
	return ", ".join(parts)

# Three probes around a 1 kHz cutoff (formant: around vowel A's first formant, 800 Hz).
# 12 dB is what even a one-pole filter exceeds three octaves past its cutoff.
func check_filter_sides(cls: String, sr: int) -> void:
	var kind: String = FILTER_KIND[cls]
	var freqs: Array = [100.0, 800.0, 8000.0] if kind == "formant" else [100.0, 1000.0, 8000.0]
	var g := gains(cls, sr, {}, freqs)
	var ok := false
	match kind:
		"low":
			ok = g[0] > -20.0 and g[2] <= g[0] - 12.0
		"high":
			ok = g[2] > -20.0 and g[0] <= g[2] - 12.0
		"band", "formant":
			ok = g[1] > -20.0 and g[0] <= g[1] - 12.0 and g[2] <= g[1] - 12.0
		"notch":
			ok = maxf(g[0], g[2]) > -20.0 and g[1] <= minf(g[0], g[2]) - 12.0
		"shelf":
			# BASE_SETUP cuts the shelf: a low shelf lowers the lows only.
			ok = g[0] <= g[2] - 9.0 and absf(g[2]) < 2.0
	check("%s: attenuates the correct side @%d" % [cls, sr], ok, "%s filter: %s" % [kind, gain_text(freqs, g)])
	if kind == "shelf":
		var fx := make(cls, sr)
		fx.call("set_high_shelf")
		var low := gain_db(fx, 100.0, sr)
		fx.reset()
		var high := gain_db(fx, 8000.0, sr)
		check("%s: high shelf attenuates the correct side @%d" % [cls, sr], absf(low) < 2.0 and high <= low - 9.0,
				"100 Hz %.1f dB, 8000 Hz %.1f dB" % [low, high])
		# gain is in dB: well below the cutoff the low shelf has to sit at BASE_SETUP's -12 dB.
		check("%s: gain acts in dB @%d" % [cls, sr], absf(g[0] + 12.0) < 2.0, "asked for -12 dB, 100 Hz is at %.1f dB" % g[0])

# The response has to follow the cutoff in Hz: probed two octaves either side of 250 and 1500 Hz
# (higher cutoffs put the upper probe where a digital filter's response warps towards Nyquist).
func check_filter_hz(cls: String, sr: int) -> void:
	var kind: String = FILTER_KIND[cls]
	if kind == "formant":
		return # no cutoff
	for fc: float in [250.0, 1500.0]:
		var freqs: Array = [fc / 4.0, fc, fc * 4.0]
		var g := gains(cls, sr, {"cutoff": fc}, freqs)
		var ok := false
		match kind:
			"low":
				ok = g[2] <= g[0] - 12.0 and g[1] > g[0] - 15.0 # a four-pole ladder is -12 dB at fc
			"high":
				ok = g[0] <= g[2] - 12.0 and g[1] > g[2] - 15.0
			"band":
				# A second-order band-pass at Q 0.7 is 9 dB down two octaves out.
				ok = g[1] >= g[0] + 6.0 and g[1] >= g[2] + 6.0
			"notch":
				ok = g[1] <= g[0] - 12.0 and g[1] <= g[2] - 12.0
			"shelf":
				# The cutoff is the middle of the shelf: half its depth, whatever that is.
				ok = absf(g[1] - 0.5 * (g[0] + g[2])) < 2.0 and g[0] <= g[2] - 9.0
		check("%s: cutoff %d Hz acts in Hz @%d" % [cls, int(fc), sr], ok, gain_text(freqs, g))

func check_filter_stability(cls: String, sr: int) -> void:
	if cls == "FormantFilter":
		return # no cutoff
	var active := int(EXCITE_SECONDS * sr)
	var input := signal_of("noise", sr, active, active + active / 2)
	for res: float in [0.0, 1.0]:
		var bad: Array[String] = []
		for fc: float in [20.0, 100.0, 1000.0, 4000.0, 7000.0, 8000.0, 10000.0, 14000.0, 20000.0]:
			var p := peak(process(make(cls, sr, {"cutoff": fc, "resonance": res}), input))
			if p > BOUND:
				bad.append("%d Hz (%s)" % [int(fc), level_text(p)])
		check("%s: stable over cutoff 20-20000 Hz at resonance %d @%d" % [cls, int(res), sr], bad.is_empty(),
				"all bounded" if bad.is_empty() else "unbounded at " + ", ".join(bad))

# --- delays ---------------------------------------------------------------

# Every delay has to echo input that arrives after it has been running for a while.
func check_delay_late_input(cls: String, sr: int) -> void:
	var names := param_names(cls)
	var time_name := "delay_time" if names.has("delay_time") else ("base_delay" if names.has("base_delay") else "")
	if time_name.is_empty():
		return
	var fx := make(cls, sr, {time_name: 0.5, "mix": 1.0})
	var at := int(1.3 * sr)
	var input := PackedFloat32Array()
	input.resize(at + int(2.5 * sr))
	input[at] = 1.0
	var p := peak(process(fx, input), at + int(0.0005 * sr))
	check("%s: echoes input arriving after 1.3 s @%d" % [cls, sr], p != INF and p > SILENCE,
			"impulse at 1.3 s, delay 0.5 s: echo peak %s in the next 2.5 s" % level_text(p))

# delay_time in seconds: where the first echo of an impulse lands. A reverse delay records a
# segment of delay_time and then plays it backwards, so sample `at` comes back at 2 * D - at.
func check_delay_time(cls: String, sr: int) -> void:
	var names := param_names(cls)
	var time_name := "delay_time" if names.has("delay_time") else ("base_delay" if names.has("base_delay") else "")
	if time_name.is_empty():
		return
	var p: ModulatedParameter = (ClassDB.instantiate(cls) as SynthAudioEffect).get_parameter(time_name)
	var seconds := minf(0.25, 0.4 * p.mod_max) # inside every range, and not its default
	var values := {time_name: seconds, "mix": 1.0}
	for off: String in ["feedback", "wow_amount", "saturation", "filtering", "crossfade", "polarity"]:
		if names.has(off):
			values[off] = 0.0
	var fx := make(cls, sr, values)
	var delay := int(seconds * sr)
	var at := 0
	var expected := delay
	if cls == "ReverseDelay":
		at = delay / 4
		expected = 2 * delay - at
	var input := PackedFloat32Array()
	input.resize(3 * delay)
	input[at] = 1.0
	var out := process(fx, input)
	# The first sample past the input that reaches half the loudest one.
	var from := at + int(0.0005 * sr)
	var loudest := peak(out, from)
	var found := -1
	if loudest != INF and loudest > SILENCE:
		for i in range(from, out.size()):
			if absf(out[i]) >= 0.5 * loudest:
				found = i
				break
	check("%s: first echo arrives after %s @%d" % [cls, time_name, sr], found >= 0 and absi(found - expected) <= int(0.001 * sr),
			"%s %s s, impulse at %.4f s: echo at %.4f s, expected %.4f s" % [time_name, seconds, float(at) / sr, float(found) / sr, float(expected) / sr])

# The echo of a low sine has to lose at least 12 dB when the high-pass is turned up: at these
# settings a one-pole high-pass gives more than that. `low` and `high` are the parameter values.
func check_echo_highpass(cls: String, sr: int, name: String, low: float, high: float, freq: float, extra: Dictionary) -> void:
	var levels: Array[float] = []
	for v: float in [low, high]:
		var values := extra.duplicate()
		values[name] = v
		values["mix"] = 1.0
		values["feedback"] = 0.0
		values["delay_time"] = 0.01
		var n := int(0.6 * sr)
		var out := process(make(cls, sr, values), signal_of("sine", sr, n, n, freq, 0.25))
		levels.append(linear_to_db(maxf(tone_level(out, int(0.2 * sr), n, freq, sr), 1.0e-9) / 0.25))
	check("%s: echo high-pass cuts lows @%d" % [cls, sr], levels[1] <= levels[0] - 12.0,
			"%s Hz echo: %.1f dB at %s %s, %.1f dB at %s" % [freq, levels[0], name, low, levels[1], high])

# --- class-specific checks -------------------------------------------------

func check_specific(cls: String, sr: int) -> void:
	var n := int(0.5 * sr)
	var sine := signal_of("sine", sr, n, n)
	match cls:
		"BitcrushDistortion":
			var out := process(make(cls, sr, {}, true), sine)
			var level := linear_to_db(maxf(tone_level(out, 0, n, 1000.0, sr), 1.0e-9) / 0.5)
			check("%s: a 1 kHz tone survives the defaults @%d" % [cls, sr], level > -12.0, "1 kHz at %.1f dB" % level)
			# The source documents sample_rate mod_max (1.0) as "No downsampling".
			out = process(make(cls, sr, {"sample_rate": 1.0}), sine)
			level = linear_to_db(maxf(tone_level(out, 0, n, 1000.0, sr), 1.0e-9) / 0.5)
			check("%s: sample_rate 1 means no downsampling @%d" % [cls, sr], level > -12.0, "1 kHz at %.1f dB" % level)
		"OverdriveDistortion":
			# tone is documented as 0 = dark, 1 = bright.
			var levels: Array[float] = []
			for tone: float in [0.0, 1.0]:
				var out := process(make(cls, sr, {"tone": tone}), sine)
				levels.append(linear_to_db(maxf(tone_level(out, n / 2, n, 1000.0, sr), 1.0e-9) / 0.5))
			check("%s: a 1 kHz tone survives tone 1 @%d" % [cls, sr], levels[1] > -12.0,
					"1 kHz at %.1f dB with tone 0, %.1f dB with tone 1" % [levels[0], levels[1]])
		"FilteredDelay":
			check_echo_highpass(cls, sr, "hp_freq", 0.0, 0.8, 100.0, {"resonance": 0.0, "lp_freq": 1.0})
		"TapeDelay":
			check_echo_highpass(cls, sr, "filtering", 0.0, 1.0, 40.0, {"saturation": 0.0, "wow_amount": 0.0})
		"FormantFilter":
			# Vowel I has its first formant at 270 Hz, vowel A at 800 Hz.
			var a := gains(cls, sr, {"vowel_position": 0.0}, [270.0, 800.0])
			var fx := make(cls, sr)
			set_param(fx, "vowel_position", 2.0)
			var low := gain_db(fx, 270.0, sr)
			check("%s: moves to the new vowel after a change @%d" % [cls, sr], low >= a[0] + 12.0,
					"270 Hz: %.1f dB as vowel A, %.1f dB after changing to I" % [a[0], low])

# --- modulation sources ---------------------------------------------------

# Non-default value for every property the class itself declares.
func configure(src: ModulationSource) -> void:
	for info in ClassDB.class_get_property_list(src.get_class(), true):
		var name: String = info.name
		var v: Variant = src.get(name)
		match typeof(v):
			TYPE_FLOAT:
				src.set(name, float(v) * 0.5 + 0.2)
			TYPE_INT:
				src.set(name, int(v) + 1)
			TYPE_BOOL:
				src.set(name, not v)

# Values over a sweep of notes: each has a velocity, key, articulation and timeline.
func sweep(src: ModulationSource) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for step in 9:
		var ctx := SynthNoteContext.new()
		ctx.note_on(float(step * 15 + 4), float(step) / 8.0)
		ctx.articulation = float(step) / 8.0
		src.reset()
		var released := false
		for i in 400:
			var t := float(i) * 0.02
			ctx.update_time(t)
			if not released and t >= 1.0 + 0.5 * step:
				ctx.note_off(t)
				released = true
			out.append(src.get_value(ctx))
	return out

# [low, high] the source is documented to stay within, from its properties; empty if unknown.
func documented_range(src: ModulationSource) -> Array[float]:
	match src.get_class():
		"ADSR":
			return [0.0, 1.0]
		"LFO":
			var amp: float = src.get("amplitude")
			return [-amp, amp]
		"VelocityModSource", "KeyboardTrackingModSource", "NoteDurationModSource", "ArticulationModSource":
			var lo: float = src.get("min_value")
			var hi: float = src.get("max_value")
			# Bipolar velocity passes through 0 at velocity 0.5 by design.
			if src.get_class() == "VelocityModSource" and src.get("bipolar"):
				return [minf(minf(lo, hi), 0.0), maxf(maxf(lo, hi), 0.0)]
			return [minf(lo, hi), maxf(lo, hi)]
	return []

func check_range(src: ModulationSource, label: String) -> void:
	var cls := src.get_class()
	var values := sweep(src)
	var lo := INF
	var hi := -INF
	var finite := true
	for v in values:
		if not is_finite(v):
			finite = false
			continue
		lo = minf(lo, v)
		hi = maxf(hi, v)
	var want := documented_range(src)
	if want.is_empty():
		check("%s: has a documented range" % cls, false, "add the class to documented_range()")
		return
	check("%s: within range%s" % [cls, label], finite and lo >= want[0] - 0.001 and hi <= want[1] + 0.001,
			"%s values %.3f..%.3f, range %.3f..%.3f" % ["finite" if finite else "NON-FINITE", lo, hi, want[0], want[1]])

# The C++ duplicate(), reached through ModulatedParameter.duplicate().
func cpp_duplicate(src: ModulationSource) -> ModulationSource:
	var p := ModulatedParameter.new()
	p.source = src
	var copy: ModulatedParameter = p.duplicate()
	return copy.source

func check_source_duplicate(src: ModulationSource, label: String) -> void:
	var copy := cpp_duplicate(src)
	if copy == null or copy == src or copy.get_class() != src.get_class():
		check("%s: duplicate matches original%s" % [src.get_class(), label], false, "no independent copy")
		return
	var lost: Array[String] = []
	for info in ClassDB.class_get_property_list(src.get_class(), true):
		if src.get(info.name) != copy.get(info.name):
			lost.append(String(info.name))
	var same := sweep(src) == sweep(copy)
	check("%s: duplicate matches original%s" % [src.get_class(), label], lost.is_empty() and same,
			"properties that differ: %s; values %s" % [str(lost), "equal" if same else "differ"])

func check_modulation_sources() -> void:
	var classes := concrete_classes("ModulationSource")
	check("modulation sources found", classes.size() >= 6, ", ".join(classes))
	for cls in classes:
		var plain: ModulationSource = ClassDB.instantiate(cls)
		check_range(plain, " at defaults")
		check_source_duplicate(plain, "")
		var custom: ModulationSource = ClassDB.instantiate(cls)
		configure(custom)
		# An LFO set to noise is random by design; wave_type is covered one by one below.
		check_range(custom, " when configured")
		check_source_duplicate(custom, " when configured")

	# Every LFO wave. NOISE (7) is random, so it has no duplicate comparison.
	for wave in 14:
		var lfo := LFO.new()
		lfo.wave_type = wave
		check_range(lfo, " with wave %d" % wave)
		if wave != NOISE:
			check_source_duplicate(lfo, " with wave %d" % wave)

	# LFO rate is in Hz: 5 Hz gives 10 cycles in 2 s of note time.
	var lfo := LFO.new()
	lfo.rate = 5.0
	var ctx := context()
	var last := 0.0
	var cycles := 0
	for i in 2000:
		ctx.update_time((float(i) + 0.5) * 0.001)
		var v := lfo.get_value(ctx)
		if i > 0 and last < 0.0 and v >= 0.0:
			cycles += 1
		last = v
	check("LFO: rate acts in Hz", cycles >= 9 and cycles <= 10, "%d upward crossings in 2 s at 5 Hz" % cycles)

# --- run -------------------------------------------------------------------

func _initialize() -> void:
	var effects := concrete_classes("SynthAudioEffect")
	check("effects found", effects.size() >= 24, "%d: %s" % [effects.size(), ", ".join(effects)])
	for cls in effects:
		var probe: Object = ClassDB.instantiate(cls)
		var is_filter := probe.is_class("FilterEffect")
		if is_filter and not FILTER_KIND.has(cls):
			check("%s: has a filter expectation" % cls, false, "add the class to FILTER_KIND")
		for sr in RATES:
			check_bounded(cls, sr)
			check_tail(cls, sr)
			check_duplicate(cls, sr)
			check_runtime_change(cls, sr)
			if is_filter and FILTER_KIND.has(cls):
				check_filter_sides(cls, sr)
				check_filter_hz(cls, sr)
				check_filter_stability(cls, sr)
			check_delay_late_input(cls, sr)
			check_delay_time(cls, sr)
			check_specific(cls, sr)

	check_modulation_sources()

	for name: String in KNOWN_FAILURES:
		if not ran.has(name):
			print("FAIL %s: listed as a known failure but never ran" % name)
			failures.append(name)

	for line in xfails:
		print(line)
	print("%d checks, %d known failures" % [ran.size(), xfails.size()])
	print("ALL PASS" if failures.is_empty() else "FAILED: %d checks" % failures.size())
	finished = true
	quit(0 if failures.is_empty() else 1)

# Only reached without `finished` if a script error cut _initialize() short.
func _process(_delta: float) -> bool:
	if not finished:
		print("FAIL test_effects: stopped by a script error")
		quit(1)
	return true
