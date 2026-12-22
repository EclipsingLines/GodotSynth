extends SceneTree
# Conformance suite for every concrete SynthAudioEffect and ModulationSource.
# Classes come from ClassDB, so a new one is covered without editing the generic checks.
# Run: Godot --headless --audio-driver Dummy --path project -s ../tests/test_effects.gd

# Checks that fail today, as "check name": "reason; evidence". A listed check that fails
# prints XFAIL. One that passes, or never runs, fails the run: remove it from this table.
# XFAIL lines are printed last, so that verify.sh's first 40 matching lines show real failures.
# A listed check also has to fail no worse than it does today, by the number it measures (a peak,
# a count of bad cutoffs, a loss in dB). An entry is either
#   "reason; evidence"            the output must stay finite, or
#   ["reason; evidence", max]     that number must not exceed max; only INF allows NaN or infinity
#                                 (a count of bad cutoffs includes the ones that went non-finite).
# NotchFilter's numbers change with the compiler's rounding (fused multiply-add), so its ceilings
# have more room than the others.
const KNOWN_FAILURES := {
	"ArticulationModSource: bipolar maps the middle input to 0": "min_value, max_value and bipolar are ignored; inputs 0, 0.5, 1 give 0.000, 0.500, 1.000, expected 0.200, 0.000, 0.700",
	"ArticulationModSource: within range when configured": "min_value, max_value and bipolar are ignored; finite values 0.000..1.000, range 0.000..0.700",
	"BandPassFilter: bounded with cutoff at mod_max @44100": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite", INF],
	"BandPassFilter: does not grow with cutoff at mod_max @44100": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"BandPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @44100": ["Chamberlin SVF is unstable at high cutoff; 6 of 13 cutoffs grow, the lowest 7777.7 Hz", 6.0],
	"BandPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": ["Chamberlin SVF is unstable at high cutoff; 1 of 13 cutoffs grow, the lowest 20000.0 Hz", 1.0],
	"BandPassFilter: bounded with cutoff at mod_max @48000": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite", INF],
	"BandPassFilter: does not grow with cutoff at mod_max @48000": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"BandPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @48000": ["Chamberlin SVF is unstable at high cutoff; 4 of 13 cutoffs grow, the lowest 10000.0 Hz", 4.0],
	"BandPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": ["Chamberlin SVF is unstable at high cutoff; 1 of 13 cutoffs grow, the lowest 20000.0 Hz", 1.0],
	"FormantFilter: runtime change of vowel_position is heard @44100": "coefficients are only rebuilt from, and compared with, base_value; 0.0 -> 4.0: output unchanged for 3.9 s",
	"FormantFilter: moves to the new vowel after a change @44100": "coefficients are only rebuilt from, and compared with, base_value; 270 Hz: -34.2 dB as vowel A, -34.2 dB after changing to I",
	"FormantFilter: vowel_position 4 is vowel U @44100": "the blend factor is computed before the vowel index is clamped, so 4.0 gives O; 325 Hz -20.5 dB, 450 Hz -6.0 dB",
	"FormantFilter: runtime change of vowel_position is heard @48000": "coefficients are only rebuilt from, and compared with, base_value; 0.0 -> 4.0: output unchanged for 3.9 s",
	"FormantFilter: moves to the new vowel after a change @48000": "coefficients are only rebuilt from, and compared with, base_value; 270 Hz: -34.2 dB as vowel A, -34.2 dB after changing to I",
	"FormantFilter: vowel_position 4 is vowel U @48000": "the blend factor is computed before the vowel index is clamped, so 4.0 gives O; 325 Hz -20.5 dB, 450 Hz -6.0 dB",
	"HighPassFilter: bounded with cutoff at mod_max @44100": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite", INF],
	"HighPassFilter: does not grow with cutoff at mod_max @44100": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"HighPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @44100": ["Chamberlin SVF is unstable at high cutoff; 6 of 13 cutoffs grow, the lowest 7777.7 Hz", 6.0],
	"HighPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": ["Chamberlin SVF is unstable at high cutoff; 1 of 13 cutoffs grow, the lowest 20000.0 Hz", 1.0],
	"HighPassFilter: bounded with cutoff at mod_max @48000": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite", INF],
	"HighPassFilter: does not grow with cutoff at mod_max @48000": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"HighPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @48000": ["Chamberlin SVF is unstable at high cutoff; 4 of 13 cutoffs grow, the lowest 10000.0 Hz", 4.0],
	"HighPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": ["Chamberlin SVF is unstable at high cutoff; 1 of 13 cutoffs grow, the lowest 20000.0 Hz", 1.0],
	"LowPassFilter: bounded with cutoff at mod_max @44100": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite", INF],
	"LowPassFilter: does not grow with cutoff at mod_max @44100": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"LowPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @44100": ["Chamberlin SVF is unstable at high cutoff; 6 of 13 cutoffs grow, the lowest 7777.7 Hz", 6.0],
	"LowPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": ["Chamberlin SVF is unstable at high cutoff; 1 of 13 cutoffs grow, the lowest 20000.0 Hz", 1.0],
	"LowPassFilter: bounded with cutoff at mod_max @48000": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, peak non-finite", INF],
	"LowPassFilter: does not grow with cutoff at mod_max @48000": ["Chamberlin SVF is unstable at high cutoff; cutoff = 20000.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"LowPassFilter: stable over cutoff 20-20000 Hz at resonance 0 @48000": ["Chamberlin SVF is unstable at high cutoff; 4 of 13 cutoffs grow, the lowest 10000.0 Hz", 4.0],
	"LowPassFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": ["Chamberlin SVF is unstable at high cutoff; 1 of 13 cutoffs grow, the lowest 20000.0 Hz", 1.0],
	"MS20Filter: bounded at defaults @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); peak process_sample / render: impulse non-finite / non-finite, sine non-finite / non-finite, noise non-finite / non-finite", INF],
	"MS20Filter: bounded with cutoff at mod_min @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); cutoff = 20.0, peak non-finite", INF],
	"MS20Filter: bounded with cutoff at mod_max @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); cutoff = 20000.0, peak non-finite", INF],
	"MS20Filter: bounded with gain at mod_min @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); gain = -24.0, peak non-finite", INF],
	"MS20Filter: bounded with gain at mod_max @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); gain = 24.0, peak non-finite", INF],
	"MS20Filter: bounded with resonance at mod_min @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); resonance = 0.0, peak non-finite", INF],
	"MS20Filter: bounded with resonance at mod_max @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); resonance = 1.0, peak non-finite", INF],
	"MS20Filter: bounded with saturation at mod_min @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); saturation = 0.0, peak non-finite", INF],
	"MS20Filter: bounded with saturation at mod_max @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); saturation = 1.0, peak non-finite", INF],
	"MS20Filter: does not grow with cutoff at mod_min @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); cutoff = 20.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with cutoff at mod_max @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); cutoff = 20000.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with gain at mod_min @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); gain = -24.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with gain at mod_max @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); gain = 24.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with resonance at mod_min @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); resonance = 0.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with resonance at mod_max @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); resonance = 1.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with saturation at mod_min @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); saturation = 0.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with saturation at mod_max @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); saturation = 1.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: silent after tail @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); tail 0.000 s + 0.1 s margin, then peak: render non-finite, process_sample non-finite", INF],
	"MS20Filter: runtime change of cutoff is heard @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 1000.0 -> 20000.0: non-finite output", INF],
	"MS20Filter: runtime change of resonance is heard @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 0.69999998807907 -> 0.0: non-finite output", INF],
	"MS20Filter: runtime change of saturation is heard @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 0.5 -> 1.0: non-finite output", INF],
	"MS20Filter: attenuates the correct side @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); low filter: 100.0 Hz nan dB, 1000.0 Hz nan dB, 8000.0 Hz nan dB", INF],
	"MS20Filter: passband within 3 dB @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 100.0 Hz at nan dB", INF],
	"MS20Filter: cutoff 250 Hz acts in Hz @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 62.5 Hz nan dB, 250.0 Hz nan dB, 1000.0 Hz nan dB", INF],
	"MS20Filter: cutoff 1500 Hz acts in Hz @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 375.0 Hz nan dB, 1500.0 Hz nan dB, 6000.0 Hz nan dB", INF],
	"MS20Filter: stable over cutoff 20-20000 Hz at resonance 0 @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 13 of 13 cutoffs grow, the lowest 20.0 Hz", 13.0],
	"MS20Filter: stable over cutoff 20-20000 Hz at resonance 1 @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 6 of 13 cutoffs grow, the lowest 20.0 Hz", 6.0],
	"MS20Filter: rings out at resonance 0.25 @44100": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 0.6 s after the input stops: non-finite", INF],
	"MS20Filter: bounded at defaults @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); peak process_sample / render: impulse non-finite / non-finite, sine non-finite / non-finite, noise non-finite / non-finite", INF],
	"MS20Filter: bounded with cutoff at mod_min @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); cutoff = 20.0, peak non-finite", INF],
	"MS20Filter: bounded with cutoff at mod_max @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); cutoff = 20000.0, peak non-finite", INF],
	"MS20Filter: bounded with gain at mod_min @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); gain = -24.0, peak non-finite", INF],
	"MS20Filter: bounded with gain at mod_max @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); gain = 24.0, peak non-finite", INF],
	"MS20Filter: bounded with resonance at mod_min @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); resonance = 0.0, peak non-finite", INF],
	"MS20Filter: bounded with resonance at mod_max @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); resonance = 1.0, peak non-finite", INF],
	"MS20Filter: bounded with saturation at mod_min @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); saturation = 0.0, peak non-finite", INF],
	"MS20Filter: bounded with saturation at mod_max @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); saturation = 1.0, peak non-finite", INF],
	"MS20Filter: does not grow with cutoff at mod_min @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); cutoff = 20.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with cutoff at mod_max @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); cutoff = 20000.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with gain at mod_min @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); gain = -24.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with gain at mod_max @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); gain = 24.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with resonance at mod_min @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); resonance = 0.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with resonance at mod_max @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); resonance = 1.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with saturation at mod_min @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); saturation = 0.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: does not grow with saturation at mod_max @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); saturation = 1.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MS20Filter: silent after tail @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); tail 0.000 s + 0.1 s margin, then peak: render non-finite, process_sample non-finite", INF],
	"MS20Filter: runtime change of cutoff is heard @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 1000.0 -> 20000.0: non-finite output", INF],
	"MS20Filter: runtime change of resonance is heard @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 0.69999998807907 -> 0.0: non-finite output", INF],
	"MS20Filter: runtime change of saturation is heard @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 0.5 -> 1.0: non-finite output", INF],
	"MS20Filter: attenuates the correct side @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); low filter: 100.0 Hz nan dB, 1000.0 Hz nan dB, 8000.0 Hz nan dB", INF],
	"MS20Filter: passband within 3 dB @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 100.0 Hz at nan dB", INF],
	"MS20Filter: cutoff 250 Hz acts in Hz @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 62.5 Hz nan dB, 250.0 Hz nan dB, 1000.0 Hz nan dB", INF],
	"MS20Filter: cutoff 1500 Hz acts in Hz @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 375.0 Hz nan dB, 1500.0 Hz nan dB, 6000.0 Hz nan dB", INF],
	"MS20Filter: stable over cutoff 20-20000 Hz at resonance 0 @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 13 of 13 cutoffs grow, the lowest 20.0 Hz", 13.0],
	"MS20Filter: stable over cutoff 20-20000 Hz at resonance 1 @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 5 of 13 cutoffs grow, the lowest 20.0 Hz", 5.0],
	"MS20Filter: rings out at resonance 0.25 @48000": ["biquad not divided by a0 = 1 + alpha, so unstable (and alpha is infinite at resonance 0); 0.6 s after the input stops: non-finite", INF],
	"MoogFilter: bounded with resonance at mod_max @44100": ["feedback changes sign at resonance 0.139: latches from 0.25, grows without limit from 0.3; resonance = 1.0, peak non-finite", INF],
	"MoogFilter: does not grow with resonance at mod_max @44100": ["feedback changes sign at resonance 0.139: latches from 0.25, grows without limit from 0.3; resonance = 1.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MoogFilter: passband within 3 dB @44100": ["feedback is at its most negative at resonance 0, and the input is scaled by 0.35; 100.0 Hz at -16.0 dB", 18.0],
	"MoogFilter: cutoff 250 Hz acts in Hz @44100": "stage coefficient is not 1 - exp(-2 PI fc / fs); correcting only that passes thanks to the wrong feedback; 29 dB below the passband at the cutoff; 62.5 Hz -12.5 dB, 250.0 Hz -46.0 dB, 1000.0 Hz -92.1 dB",
	"MoogFilter: cutoff 1500 Hz acts in Hz @44100": "stage coefficient is not 1 - exp(-2 PI fc / fs); correcting only that passes thanks to the wrong feedback; 29 dB below the passband at the cutoff; 375.0 Hz -12.7 dB, 1500.0 Hz -46.0 dB, 6000.0 Hz -92.2 dB",
	"MoogFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": ["feedback changes sign at resonance 0.139: latches from 0.25, grows without limit from 0.3; 13 of 13 cutoffs grow, the lowest 20.0 Hz", 13.0],
	"MoogFilter: rings out at resonance 0.25 @44100": ["feedback changes sign at resonance 0.139: latches from 0.25, grows without limit from 0.3; 0.6 s after the input stops: 2.702267", 3.4],
	"MoogFilter: bounded with resonance at mod_max @48000": ["feedback changes sign at resonance 0.139: latches from 0.25, grows without limit from 0.3; resonance = 1.0, peak non-finite", INF],
	"MoogFilter: does not grow with resonance at mod_max @48000": ["feedback changes sign at resonance 0.139: latches from 0.25, grows without limit from 0.3; resonance = 1.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"MoogFilter: passband within 3 dB @48000": ["feedback is at its most negative at resonance 0, and the input is scaled by 0.35; 100.0 Hz at -16.0 dB", 18.0],
	"MoogFilter: cutoff 250 Hz acts in Hz @48000": "stage coefficient is not 1 - exp(-2 PI fc / fs); correcting only that passes thanks to the wrong feedback; 29 dB below the passband at the cutoff; 62.5 Hz -12.5 dB, 250.0 Hz -46.0 dB, 1000.0 Hz -92.1 dB",
	"MoogFilter: cutoff 1500 Hz acts in Hz @48000": "stage coefficient is not 1 - exp(-2 PI fc / fs); correcting only that passes thanks to the wrong feedback; 29 dB below the passband at the cutoff; 375.0 Hz -12.7 dB, 1500.0 Hz -46.0 dB, 6000.0 Hz -92.2 dB",
	"MoogFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": ["feedback changes sign at resonance 0.139: latches from 0.25, grows without limit from 0.3; 13 of 13 cutoffs grow, the lowest 20.0 Hz", 13.0],
	"MoogFilter: rings out at resonance 0.25 @48000": ["feedback changes sign at resonance 0.139: latches from 0.25, grows without limit from 0.3; 0.6 s after the input stops: 2.702305", 3.4],
	"NotchFilter: does not grow with cutoff at mod_max @44100": ["omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; cutoff = 20000.0, after the input stops: 10.042434, later 6117.733887; peak 6117.733887", 12000.0],
	"NotchFilter: silent after tail @44100": ["omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; tail 0.000 s + 0.1 s margin, then peak: render 0.002454, process_sample 0.003706", 0.05],
	"NotchFilter: runtime change of resonance is heard @44100": "resonance is read into an unused variable; 0.0 -> 1.0: output unchanged for 3.9 s",
	"NotchFilter: attenuates the correct side @44100": "omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; notch filter: 100.0 Hz 0.0 dB, 1000.0 Hz 0.0 dB, 8000.0 Hz 0.0 dB",
	"NotchFilter: cutoff 250 Hz acts in Hz @44100": "omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; 62.5 Hz 0.0 dB, 250.0 Hz -0.0 dB, 1000.0 Hz -0.0 dB",
	"NotchFilter: cutoff 1500 Hz acts in Hz @44100": "omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; 375.0 Hz -0.0 dB, 1500.0 Hz -0.0 dB, 6000.0 Hz -0.0 dB",
	"NotchFilter: stable over cutoff 20-20000 Hz at resonance 0 @44100": ["omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; 7 of 13 cutoffs grow, the lowest 333.3 Hz", 8.0],
	"NotchFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": ["omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; 7 of 13 cutoffs grow, the lowest 333.3 Hz", 8.0],
	"NotchFilter: bounded with cutoff at mod_max @48000": ["omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; cutoff = 20000.0, peak 193.955048", 400.0],
	"NotchFilter: does not grow with cutoff at mod_max @48000": ["omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; cutoff = 20000.0, after the input stops: 10.072802, later 19204.449219; peak 19204.449219", 40000.0],
	"NotchFilter: silent after tail @48000": ["omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; tail 0.000 s + 0.1 s margin, then peak: render 0.001473, process_sample 0.006179", 0.05],
	"NotchFilter: runtime change of resonance is heard @48000": "resonance is read into an unused variable; 0.0 -> 1.0: output unchanged for 3.9 s",
	"NotchFilter: attenuates the correct side @48000": "omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; notch filter: 100.0 Hz 0.0 dB, 1000.0 Hz 0.0 dB, 8000.0 Hz 0.0 dB",
	"NotchFilter: cutoff 250 Hz acts in Hz @48000": "omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; 62.5 Hz 0.0 dB, 250.0 Hz 0.0 dB, 1000.0 Hz -0.0 dB",
	"NotchFilter: cutoff 1500 Hz acts in Hz @48000": "omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; 375.0 Hz -0.0 dB, 1500.0 Hz -0.0 dB, 6000.0 Hz -0.0 dB",
	"NotchFilter: stable over cutoff 20-20000 Hz at resonance 0 @48000": ["omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; 7 of 13 cutoffs grow, the lowest 333.3 Hz", 8.0],
	"NotchFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": ["omega = PI * cutoff with cutoff in Hz: unstable for many cutoffs, close to pass-through at most whole numbers; 7 of 13 cutoffs grow, the lowest 333.3 Hz", 8.0],
	"ShelfFilter: runtime change of resonance is heard @44100": "resonance is never read, the slope is fixed; 0.0 -> 1.0: output unchanged for 3.9 s",
	"ShelfFilter: gain acts in dB @44100": "A should be 10^(gain/40), so the dB gain is doubled; asked for -12 dB, 100 Hz is at -23.7 dB",
	"ShelfFilter: runtime change of resonance is heard @48000": "resonance is never read, the slope is fixed; 0.0 -> 1.0: output unchanged for 3.9 s",
	"ShelfFilter: gain acts in dB @48000": "A should be 10^(gain/40), so the dB gain is doubled; asked for -12 dB, 100 Hz is at -23.7 dB",
	"SteinerParkerFilter: bounded at defaults @44100": ["resonance is used as damping: none at 0, unstable when large; peak process_sample / render: impulse 0.142717 / 1.330317, sine 314.692261 / 720.698608, noise 5.274144 / 8.746044", 910.0],
	"SteinerParkerFilter: bounded with cutoff at mod_max @44100": ["resonance is used as damping: none at 0, unstable when large; cutoff = 20000.0, peak non-finite", INF],
	"SteinerParkerFilter: bounded with resonance at mod_min @44100": ["resonance is used as damping: none at 0, unstable when large; resonance = 0.0, peak 718.072998", 900.0],
	"SteinerParkerFilter: does not grow with cutoff at mod_max @44100": ["resonance is used as damping: none at 0, unstable when large; cutoff = 20000.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"SteinerParkerFilter: silent after tail @44100": ["resonance is used as damping: none at 0, unstable when large; tail 0.000 s + 0.1 s margin, then peak: render 720.697937, process_sample 205.889069", 910.0],
	"SteinerParkerFilter: stable over cutoff 20-20000 Hz at resonance 0 @44100": ["resonance is used as damping: none at 0, unstable when large; 3 of 13 cutoffs grow, the lowest 10000.0 Hz", 3.0],
	"SteinerParkerFilter: stable over cutoff 20-20000 Hz at resonance 1 @44100": ["resonance is used as damping: none at 0, unstable when large; 8 of 13 cutoffs grow, the lowest 4000.0 Hz", 8.0],
	"SteinerParkerFilter: bounded at defaults @48000": ["resonance is used as damping: none at 0, unstable when large; peak process_sample / render: impulse 0.131087 / 1.282243, sine 314.608673 / 700.654602, noise 4.505624 / 11.632848", 880.0],
	"SteinerParkerFilter: bounded with cutoff at mod_max @48000": ["resonance is used as damping: none at 0, unstable when large; cutoff = 20000.0, peak non-finite", INF],
	"SteinerParkerFilter: bounded with resonance at mod_min @48000": ["resonance is used as damping: none at 0, unstable when large; resonance = 0.0, peak 700.403687", 880.0],
	"SteinerParkerFilter: does not grow with cutoff at mod_max @48000": ["resonance is used as damping: none at 0, unstable when large; cutoff = 20000.0, after the input stops: non-finite, later non-finite; peak non-finite", INF],
	"SteinerParkerFilter: silent after tail @48000": ["resonance is used as damping: none at 0, unstable when large; tail 0.000 s + 0.1 s margin, then peak: render 700.654602, process_sample 210.877701", 880.0],
	"SteinerParkerFilter: stable over cutoff 20-20000 Hz at resonance 0 @48000": ["resonance is used as damping: none at 0, unstable when large; 4 of 13 cutoffs grow, the lowest 10000.0 Hz", 4.0],
	"SteinerParkerFilter: stable over cutoff 20-20000 Hz at resonance 1 @48000": ["resonance is used as damping: none at 0, unstable when large; 8 of 13 cutoffs grow, the lowest 4000.0 Hz", 8.0],
}

const RATES: Array[int] = [44100, 48000]
const SEED := 12345
# +32 dB over a full-scale input: twice the largest gain any parameter range asks for by
# design (RectifierDistortion: drive 10 x output_gain 2). An unstable filter goes far past it.
const BOUND := 40.0
# With default parameters. Healthy effects peak at about 2 or less, except foldback and rectifier,
# which make their own level and reach 5. A new effect louder than this needs its own limit here.
const DEFAULTS_BOUND := 3.0
const DEFAULTS_BOUND_BY_CLASS := {"FoldbackDistortion": 8.0, "RectifierDistortion": 8.0}
# Window of the die-away check of effects with a tail. Two of them are longer than any echo period
# in the parameter ranges (see die_away()).
const DECAY_WINDOW := 2.5
const DECAY_WINDOWS := 4
# An effect without a tail that is still getting louder gets this many 1 s windows to level off:
# a self-oscillation at a 20 Hz cutoff takes over ten seconds to reach its steady level.
const LEVEL_WINDOWS := 20
# Levelled off: a window is at most this much louder than the one before.
const LEVEL_OFF := 1.01
# "Class.parameter" of an effect whose loop gain is exactly 1 at that parameter's mod_max (a
# freeze setting): its echoes there only have to stay level. No effect has one today.
const FREEZE: Array[String] = []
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
# FilterEffect gives every filter cutoff, resonance and gain. Each has to be heard, unless the
# filter type has no such quantity: only a shelf has a gain (see filter_effect.h), and the formant
# filter takes its whole response from the vowel table. Resonance is Q or slope, which notch and
# shelf filters both have, so neither is excused.
const UNUSED := {
	"LowPassFilter": ["gain"],
	"HighPassFilter": ["gain"],
	"BandPassFilter": ["gain"],
	"NotchFilter": ["gain"],
	"MoogFilter": ["gain"],
	"MS20Filter": ["gain"],
	"SteinerParkerFilter": ["gain"],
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

# `level` is what the check measured, lower being better; INF if the output was not finite.
func check(name: String, ok: bool, detail: String, level := 0.0) -> void:
	ran[name] = true
	if KNOWN_FAILURES.has(name):
		var entry: Variant = KNOWN_FAILURES[name]
		var limit: float = entry[1] if entry is Array else -1.0
		var worse := level > limit if limit >= 0.0 else level == INF
		if ok:
			print("FAIL " + name + ": unexpectedly passes, remove it from the known failures")
			failures.append(name)
		elif worse:
			print("FAIL %s: worse than its known failure (%s, allowed %s): %s" % [name, level_text(level), "any finite" if limit < 0.0 else str(limit), detail])
			failures.append(name)
		else:
			xfails.append("XFAIL %s: %s" % [name, detail])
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
			"peak process_sample / render: %s; limit %.0f" % [", ".join(parts), limit], worst)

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
					"%s = %s, peak %s, limit %.0f" % [name, value, level_text(worst), BOUND], worst)

# Peak of the output over the next `count` samples of silence.
func silent_peak(fx: SynthAudioEffect, ctx: SynthNoteContext, count: int) -> float:
	var p := 0.0
	for i in count:
		var y := absf(fx.process_sample(0.0, ctx))
		if not is_finite(y):
			return INF
		p = maxf(p, y)
	return p

func noise_burst(fx: SynthAudioEffect, ctx: SynthNoteContext, sr: int, seconds := EXCITE_SECONDS) -> float:
	var n := int(seconds * sr)
	var input := signal_of("noise", sr, n, n)
	var p := 0.0
	for i in n:
		var y := absf(fx.process_sample(input[i], ctx))
		if not is_finite(y):
			return INF
		p = maxf(p, y)
	return p

# No tail: after a 0.1 s burst, 0.2 s after the input stops the output is silent or at least no louder than it
# was at first. Failing that, it may still be building up to a steady self-oscillation: it then has
# to level off within LEVEL_WINDOWS seconds. A held output passes, one that keeps growing does not,
# however small it still is. Returns [ok, early peak, late peak, overall peak].
func growth(fx: SynthAudioEffect, sr: int) -> Array:
	var ctx := context()
	var burst := noise_burst(fx, ctx, sr, 0.1)
	var early := silent_peak(fx, ctx, sr / 10)
	silent_peak(fx, ctx, sr / 10)
	var late := silent_peak(fx, ctx, sr / 10)
	var top := maxf(burst, maxf(early, late))
	var ok := top <= BOUND and (late < SILENCE or late <= early * 1.05)
	if not ok and top <= BOUND:
		var previous := silent_peak(fx, ctx, sr)
		for i in LEVEL_WINDOWS - 1:
			var now := silent_peak(fx, ctx, sr)
			top = maxf(top, maxf(previous, now))
			if top > BOUND:
				break
			if now <= previous * LEVEL_OFF:
				ok = true
				break
			previous = now
	return [ok, early, late, top]

# With a tail: the echoes must get quieter. A loop gain just above 1 stays under BOUND for a long
# time, so the last window has to be silent or below 90% of the loudest earlier one (a long delay
# may first answer after a window of silence). A reverse delay can repeat every 4 s, more than one
# window: an empty last window only counts if the one before it is empty too, else that one is
# judged. `hold` (see FREEZE) allows a level output. Returns [ok, first, last, overall peak].
func die_away(fx: SynthAudioEffect, sr: int, hold := false) -> Array:
	var ctx := context()
	var top := noise_burst(fx, ctx, sr)
	var peaks: Array[float] = []
	for w in DECAY_WINDOWS:
		peaks.append(silent_peak(fx, ctx, int(DECAY_WINDOW * sr)))
		top = maxf(top, peaks[w])
		if top > BOUND or (w > 0 and peaks[w] < SILENCE and peaks[w - 1] < SILENCE):
			break
	var judged := peaks.size() - 1
	if judged > 0 and peaks[judged] < SILENCE:
		judged -= 1
	var earlier := 0.0
	for i in judged:
		earlier = maxf(earlier, peaks[i])
	var ok := top <= BOUND and (peaks[judged] < SILENCE or peaks[judged] <= earlier * (LEVEL_OFF if hold else 0.9))
	return [ok, peaks[0], peaks[-1], top]

# Both ends of every parameter, listening after the input has stopped. Effects with a tail run for
# several echo periods, at 44.1 kHz only for time: their loop gains do not depend on the rate.
func check_settles(cls: String, sr: int) -> void:
	var tail: float = make(cls, sr, {}, true).get_tail_length()
	if tail > 0.0 and sr != RATES[0]:
		return
	for name in param_names(cls):
		for end in ["mod_min", "mod_max"]:
			var probe: SynthAudioEffect = ClassDB.instantiate(cls)
			var p: ModulatedParameter = probe.get_parameter(name)
			var value: float = p.mod_min if end == "mod_min" else p.mod_max
			var fx := make(cls, sr, {name: value})
			var hold: bool = end == "mod_max" and FREEZE.has("%s.%s" % [cls, name])
			var r := die_away(fx, sr, hold) if tail > 0.0 else growth(fx, sr)
			var what := "echoes die away" if tail > 0.0 and not hold else "does not grow"
			check("%s: %s with %s at %s @%d" % [cls, what, name, end, sr], r[0],
					"%s = %s, after the input stops: %s, later %s; peak %s" % [name, value, level_text(r[1]), level_text(r[2]), level_text(r[3])], r[3])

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
			"tail %.3f s + %.1f s margin, then peak: render %s, process_sample %s; limit %s" % [tail, margin, level_text(rendered), level_text(direct), str(SILENCE)], maxf(rendered, direct))

# After reset() a used effect has to behave like a new one.
func check_reset(cls: String, sr: int) -> void:
	var input := signal_of("noise", sr, int(0.2 * sr), int(1.2 * sr))
	var used := make(cls, sr)
	noise_burst(used, context(), sr)
	used.reset()
	var again := process(used, input)
	var fresh := process(make(cls, sr), input)
	var diff := 0.0
	for i in input.size():
		diff = maxf(diff, sample_diff(again[i], fresh[i]))
	check("%s: reset() clears the state @%d" % [cls, sr], diff == 0.0,
			"largest difference from a new effect: %s" % level_text(diff))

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
		check("%s: runtime change of %s is heard @%d" % [cls, name, sr], ok, detail, 0.0 if finite else INF)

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
	var finite := maxf(stereo_peak(a), stereo_peak(b)) != INF
	var diff := 0.0
	for i in mini(a.size(), b.size()):
		diff = maxf(diff, absf((a[i].x - a[i].y) - (b[i].x - b[i].y)))
	check("%s: %s changes the stereo output @%d" % [cls, name, sr], finite and diff > 1.0e-3,
			"%s %s vs %s: side signal differs by %s" % [name, low, high, diff if finite else "a non-finite amount"],
			0.0 if finite else INF)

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

func gain_level(g: Array[float]) -> float:
	for v in g:
		if is_nan(v):
			return INF
	return 0.0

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
	check("%s: attenuates the correct side @%d" % [cls, sr], ok, "%s filter: %s" % [kind, gain_text(freqs, g)], gain_level(g))
	if kind == "low" or kind == "high":
		# Defaults (with BASE_SETUP): a decade into the passband the level is unchanged.
		var pass_index := 0 if kind == "low" else 2
		var loss := absf(g[pass_index]) if not is_nan(g[pass_index]) else INF
		check("%s: passband within 3 dB @%d" % [cls, sr], loss <= 3.0,
				"%s Hz at %.1f dB" % [freqs[pass_index], g[pass_index]], loss)
	if kind == "notch":
		# Same rule on both sides of the notch.
		var loss := maxf(absf(g[0]), absf(g[2])) if gain_level(g) == 0.0 else INF
		check("%s: passband within 3 dB @%d" % [cls, sr], loss <= 3.0, gain_text(freqs, g), loss)
	if kind == "shelf":
		var fx := make(cls, sr)
		fx.call("set_high_shelf")
		var low := gain_db(fx, 100.0, sr)
		fx.reset()
		var high := gain_db(fx, 8000.0, sr)
		check("%s: high shelf attenuates the correct side @%d" % [cls, sr], absf(low) < 2.0 and high <= low - 9.0,
				"100 Hz %.1f dB, 8000 Hz %.1f dB" % [low, high], gain_level([low, high]))
		# gain is in dB: well below the cutoff the low shelf has to sit at BASE_SETUP's -12 dB.
		check("%s: gain acts in dB @%d" % [cls, sr], absf(g[0] + 12.0) < 2.0, "asked for -12 dB, 100 Hz is at %.1f dB" % g[0], gain_level(g))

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
		check("%s: cutoff %d Hz acts in Hz @%d" % [cls, int(fc), sr], ok, gain_text(freqs, g), gain_level(g))

func check_filter_stability(cls: String, sr: int) -> void:
	if cls == "FormantFilter":
		return # no cutoff
	# The fractional values matter: a coefficient built from sin(PI * cutoff) vanishes at whole ones.
	var cutoffs: Array[float] = [20.0, 100.0, 333.3, 1000.0, 1234.5, 4000.0, 7000.0, 7777.7, 8000.0, 10000.0, 12345.6, 14000.0, 20000.0]
	for res: float in [0.0, 1.0]:
		var bad: Array[String] = []
		for fc in cutoffs:
			var r := growth(make(cls, sr, {"cutoff": fc, "resonance": res}), sr)
			if not r[0]:
				bad.append("%s Hz (peak %s)" % [fc, level_text(r[3])])
		check("%s: stable over cutoff 20-20000 Hz at resonance %d @%d" % [cls, int(res), sr], bad.is_empty(),
				"all settle" if bad.is_empty() else "%d of %d cutoffs grow: %s" % [bad.size(), cutoffs.size(), ", ".join(bad)], bad.size())
	# A quarter of the resonance range is nowhere near self-oscillation: a click must not latch.
	# Not at a whole-number cutoff, where the notch coefficient is only a rounding error today.
	var fx := make(cls, sr, {"cutoff": 1000.5, "resonance": 0.25})
	var ctx := context()
	noise_burst(fx, ctx, sr)
	silent_peak(fx, ctx, int(0.6 * sr))
	var left := silent_peak(fx, ctx, sr / 10)
	check("%s: rings out at resonance 0.25 @%d" % [cls, sr], left < SILENCE,
			"0.6 s after the input stops: %s" % level_text(left), left)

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
			"impulse at 1.3 s, delay 0.5 s: echo peak %s in the next 2.5 s" % level_text(p), INF if p == INF else 0.0)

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
			"%s %s s, impulse at %.4f s: echo at %.4f s, expected %.4f s" % [time_name, seconds, float(at) / sr, float(found) / sr, float(expected) / sr],
			INF if loudest == INF else 0.0)

# The echo of a low sine has to lose at least 12 dB when the high-pass is turned up: at these
# settings a one-pole high-pass gives more than that. `low` and `high` are the parameter values.
func check_echo_highpass(cls: String, sr: int, name: String, low: float, high: float, freq: float, extra: Dictionary) -> void:
	var levels: Array[float] = []
	var finite := true
	for v: float in [low, high]:
		var values := extra.duplicate()
		values[name] = v
		values["mix"] = 1.0
		values["feedback"] = 0.0
		values["delay_time"] = 0.01
		var n := int(0.6 * sr)
		var out := process(make(cls, sr, values), signal_of("sine", sr, n, n, freq, 0.25))
		finite = finite and peak(out) != INF
		levels.append(linear_to_db(maxf(tone_level(out, int(0.2 * sr), n, freq, sr), 1.0e-9) / 0.25))
	check("%s: echo high-pass cuts lows @%d" % [cls, sr], finite and levels[1] <= levels[0] - 12.0,
			"%s Hz echo: %.1f dB at %s %s, %.1f dB at %s%s" % [freq, levels[0], name, low, levels[1], high, "" if finite else ", non-finite output"], 0.0 if finite else INF)

# The first echo of a centred signal is on the left, the second on the right.
func check_ping_pong_sides(cls: String, sr: int) -> void:
	var out := render(make(cls, sr, {"delay_time": 0.4, "offset": 0.5, "mix": 1.0}), "impulse", sr, 1.2)
	var left: Array[float] = []
	var right: Array[float] = []
	# The click's echoes: after the first line (0.4 s), then after the second, which is longer by
	# half the offset (0.4 + 0.5 s).
	for at: float in [0.4, 0.9]:
		var from := int((at - 0.05) * sr)
		var to := mini(int((at + 0.05) * sr), out.size())
		var l := 0.0
		var r := 0.0
		for i in range(from, to):
			l = maxf(l, absf(out[i].x))
			r = maxf(r, absf(out[i].y))
		left.append(l)
		right.append(r)
	check("%s: first echo left, second right @%d" % [cls, sr],
			left[0] > SILENCE and left[0] > 10.0 * right[0] and right[1] > SILENCE and right[1] > 10.0 * left[1],
			"first echo left %s right %s, second left %s right %s" % [level_text(left[0]), level_text(right[0]), level_text(left[1]), level_text(right[1])])

# Every setting that feeds the loop or the output at once: the reported tail still covers the
# last echo above -60 dBFS.
func check_long_tail(cls: String, sr: int, values: Dictionary) -> void:
	var fx := make(cls, sr, values)
	var tail := fx.get_tail_length()
	var active := int(EXCITE_SECONDS * sr)
	var from := active + int((tail + TAIL_MARGIN) * sr)
	var left := peak(process(fx, signal_of("noise", sr, active, from + sr / 2, 1000.0, 1.0)), from)
	check("%s: silent after tail at high feedback @%d" % [cls, sr], left < SILENCE,
			"tail %.3f s, then peak %s; limit %s" % [tail, level_text(left), str(SILENCE)], left)

# Every sample that goes in comes out backwards, whenever it arrives: clicks at and around the
# segment edges are all heard, with their full weight shared between at most two echoes.
func check_reverse_any_time(cls: String, sr: int) -> void:
	var segment := int(0.1 * sr)
	var lost: Array[String] = []
	for at: int in [0, 1, segment / 3, segment - 3, segment - 2, segment - 1, segment, segment + 1,
			segment + segment / 20, 2 * segment - 2, 2 * segment - 1, 7 * segment / 2]:
		var fx := make(cls, sr, {"delay_time": 0.1, "feedback": 0.0, "crossfade": 0.25, "mix": 1.0})
		var input := PackedFloat32Array()
		input.resize(at + 4 * segment)
		input[at] = 1.0
		var out := process(fx, input)
		var total := 0.0
		for v in out:
			total += v
		if not is_equal_approx(total, 1.0):
			lost.append("%d: %.3f" % [at, total])
	check("%s: echoes input arriving at any time @%d" % [cls, sr], lost.is_empty(),
			"an impulse at every probed position comes back at weight 1" if lost.is_empty() else "weights: %s" % ", ".join(lost))
	# Backwards: a rising ramp comes back falling.
	var fx := make(cls, sr, {"delay_time": 0.1, "feedback": 0.0, "crossfade": 0.0, "mix": 1.0})
	var ramp := PackedFloat32Array()
	ramp.resize(3 * segment)
	for i in segment:
		ramp[i] = float(i) / segment
	var back := process(fx, ramp)
	var rising := 0
	var heard := 0
	for i in range(segment + segment / 10, 2 * segment - segment / 10):
		heard += 1 if back[i] > 0.05 else 0
		rising += 1 if back[i] > back[i - 1] else 0
	check("%s: plays segments backwards @%d" % [cls, sr], heard > segment / 2 and rising == 0,
			"%d samples above 0.05, %d rising steps" % [heard, rising])

# A steady sine through changing segment lengths: no step larger than the sine itself makes, at
# any crossfade, 0 included.
func check_reverse_no_clicks(cls: String, sr: int) -> void:
	var n := 2 * sr
	var input := signal_of("sine", sr, n, n, 440.0, 0.5)
	for crossfade: float in [0.0, 0.5]:
		var fx := make(cls, sr, {"delay_time": 0.1337, "feedback": 0.0, "crossfade": crossfade, "mix": 1.0})
		var time: ModulatedParameter = fx.get_parameter("delay_time")
		var ctx := context()
		var last := 0.0
		var worst := 0.0
		for i in n:
			# Jumps longer, shorter, to both ends of the range and back, every 90 ms.
			if i % int(0.09 * sr) == 0:
				time.base_value = [0.1337, 0.4, 0.1, 2.0, 0.2113][(i / int(0.09 * sr)) % 5]
			var y: float = fx.process_sample(input[i], ctx)
			worst = maxf(worst, absf(y - last))
			last = y
		# The sine's own largest step, and what a 2 ms fade adds to it.
		var limit := 0.5 * TAU * 440.0 / sr + 0.5 / (0.002 * sr) + 0.001
		check("%s: segments join without a click at crossfade %s @%d" % [cls, crossfade, sr], worst <= limit,
				"largest step %.4f, limit %.4f" % [worst, limit])

# Every tap, feedback and decay at its largest at once: the loop must still die away. And the
# tail reported for long taps counts them at the line's end, where they are read.
func check_multi_tap_loop(cls: String, sr: int) -> void:
	var worst := {"base_delay": 0.05, "spread": 0.1, "taps": 8.0, "decay": 0.95, "feedback": 0.9, "mix": 1.0}
	var r := die_away(make(cls, sr, worst), sr)
	check("%s: dies away with taps, decay and feedback at mod_max @%d" % [cls, sr], r[0],
			"after the input stops: %s, later %s; peak %s" % [level_text(r[1]), level_text(r[2]), level_text(r[3])], r[3])
	check_long_tail(cls, sr, {"base_delay": 0.1, "spread": 0.5, "taps": 8.0, "decay": 0.95, "feedback": 0.9, "mix": 1.0})
	# Taps set to as late as 15 s are read at the 5 s the line holds.
	var long := {"base_delay": 1.0, "spread": 2.0, "taps": 8.0, "feedback": 0.0}
	var tail := make(cls, sr, long).get_tail_length()
	check("%s: tail stops at the line's length @%d" % [cls, sr], tail <= 5.01 and tail >= 4.99, "%.3f s" % tail)

# The wet impulse response of `fx`, `length` samples.
func impulse_response(fx: SynthAudioEffect, length: int) -> PackedFloat32Array:
	var input := PackedFloat32Array()
	input.resize(length)
	input[0] = 1.0
	return process(fx, input)

# pre_delay holds back the late reverb by that long, and nothing else: the difference from the
# response at another pre_delay has to start where the shorter of the two late reverbs does, and
# the late part alone (room_size at its largest) has to move by exactly the difference.
func check_pre_delay(cls: String, sr: int) -> void:
	var length := int(0.4 * sr)
	var base := {"mix": 1.0, "room_size": 1.0, "diffusion": 0.0, "damping": 0.0}
	var starts: Array[int] = []
	for seconds: float in [0.001, 0.02, 0.1]:
		var values := base.duplicate()
		values["pre_delay"] = seconds
		# room_size 1 mutes the early reflections, so the first output is the late reverb.
		var fx: SynthAudioEffect = make(cls, sr)
		(fx.get_parameter("room_size") as ModulatedParameter).mod_max = 1.0
		for k: String in values:
			set_param(fx, k, values[k])
		var out := impulse_response(fx, length)
		var first := -1
		for i in out.size():
			if absf(out[i]) > 1.0e-6:
				first = i
				break
		starts.append(first)
	var expected: Array[int] = [roundi(0.019 * sr), roundi(0.099 * sr)]
	var got: Array[int] = [starts[1] - starts[0], starts[2] - starts[0]]
	check("%s: pre_delay is a delay of that length @%d" % [cls, sr],
			starts[0] > 0 and absi(got[0] - expected[0]) <= 1 and absi(got[1] - expected[1]) <= 1,
			"late reverb starts at %s samples for 1, 20, 100 ms: %s after the first, expected %s" % [starts, got, expected])
	# A sine through changes of pre_delay, to and from 0: no step may be larger than the largest
	# one with pre_delay holding still at any of those values.
	var values: Array[float] = [0.02, 0.0713, 0.0, 0.1, 0.0, 0.001]
	var still := 0.0
	for seconds in values:
		still = maxf(still, largest_step(cls, sr, [seconds]))
	var changing := largest_step(cls, sr, values)
	check("%s: changing pre_delay does not click @%d" % [cls, sr], changing <= 1.5 * still,
			"largest step %.5f while changing, %.5f holding still" % [changing, still])

# Largest step in the wet output of a 440 Hz sine while pre_delay takes `values` in turn, 130 ms
# each.
func largest_step(cls: String, sr: int, values: Array[float]) -> float:
	var n := int(1.5 * sr)
	var input := signal_of("sine", sr, n, n, 440.0, 0.5)
	var fx := make(cls, sr, {"mix": 1.0, "pre_delay": values[0]})
	var time: ModulatedParameter = fx.get_parameter("pre_delay")
	var ctx := context()
	var last := 0.0
	var worst := 0.0
	for i in n:
		time.base_value = values[(i / int(0.13 * sr)) % values.size()]
		var y: float = fx.process_sample(input[i], ctx)
		if i > sr / 10:
			worst = maxf(worst, absf(y - last))
		last = y
	return worst

# --- class-specific checks -------------------------------------------------

func check_specific(cls: String, sr: int) -> void:
	var n := int(0.5 * sr)
	var sine := signal_of("sine", sr, n, n)
	match cls:
		"PingPongDelay":
			check_ping_pong_sides(cls, sr)
		"Reverb":
			check_pre_delay(cls, sr)
		"MultiTapDelay":
			check_multi_tap_loop(cls, sr)
		"ReverseDelay":
			check_reverse_any_time(cls, sr)
			check_reverse_no_clicks(cls, sr)
			check_long_tail(cls, sr, {"delay_time": 0.1, "feedback": 0.9, "crossfade": 0.5, "mix": 1.0})
		"BitcrushDistortion":
			var out := process(make(cls, sr, {}, true), sine)
			var level := linear_to_db(maxf(tone_level(out, 0, n, 1000.0, sr), 1.0e-9) / 0.5)
			var finite := peak(out) != INF
			check("%s: a 1 kHz tone survives the defaults @%d" % [cls, sr], finite and level > -12.0,
					"1 kHz at %.1f dB" % level if finite else "non-finite output", 0.0 if finite else INF)
			# The source documents sample_rate mod_max (1.0) as "No downsampling". At 16 bits
			# without drive, every output sample is then its input times output_gain.
			var fx := make(cls, sr, {"sample_rate": 1.0, "bit_depth": 1.0, "drive": 0.0, "mix": 1.0})
			var gain: float = fx.get_parameter("output_gain").base_value
			out = process(fx, sine)
			var error := 0.0 if peak(out) != INF else INF
			for i in n:
				error = maxf(error, absf(out[i] - sine[i] * gain))
			check("%s: sample_rate 1 means no downsampling @%d" % [cls, sr], error < 1.0e-4,
					"largest difference from input * output_gain: %s" % level_text(error), error)
			# The crush rate is 750 * 64^sample_rate Hz, so a value is held for the same time at
			# every mix rate: count the values taken from a rising ramp in one second.
			for setting: float in [0.0, 0.5, 0.9]:
				var held := make(cls, sr, {"sample_rate": setting, "bit_depth": 1.0, "drive": 0.0, "mix": 1.0})
				var ramp := PackedFloat32Array()
				ramp.resize(sr)
				for i in sr:
					ramp[i] = 0.9 * float(i) / float(sr)
				out = process(held, ramp)
				var values := 1
				var shortest := sr
				var longest := 0
				var last := 0
				for i in range(1, out.size()):
					if out[i] != out[i - 1]:
						if values > 1:
							shortest = mini(shortest, i - last)
							longest = maxi(longest, i - last)
						last = i
						values += 1
				var rate := 750.0 * pow(64.0, setting)
				var length := float(sr) / rate
				check("%s: sample_rate %s holds for 1/%d s @%d" % [cls, setting, roundi(rate), sr],
						absf(values - rate) <= 2.0 and shortest >= floori(length) and longest <= ceili(length),
						"%d values in 1 s (expected %.0f), held %d to %d samples (expected %.2f)" % [values, rate, shortest, longest, length])
		"OverdriveDistortion":
			# tone is documented as 0 = dark, 1 = bright.
			var levels: Array[float] = []
			var finite := true
			for tone: float in [0.0, 1.0]:
				var out := process(make(cls, sr, {"tone": tone}), sine)
				finite = finite and peak(out) != INF
				levels.append(linear_to_db(maxf(tone_level(out, n / 2, n, 1000.0, sr), 1.0e-9) / 0.5))
			check("%s: a 1 kHz tone survives tone 1 @%d" % [cls, sr], finite and levels[1] > -12.0,
					"1 kHz at %.1f dB with tone 0, %.1f dB with tone 1%s" % [levels[0], levels[1], "" if finite else ", non-finite output"],
					0.0 if finite else INF)
			# Dark to bright: the highs rise with tone, the level stays usable and the lows stay.
			var seen: Array[String] = []
			var usable := true
			var highs: Array[float] = []
			for tone: float in [0.0, 0.25, 0.5, 0.75, 1.0]:
				var values := {"tone": tone, "drive": 0.0, "character": 0.0, "output_gain": 1.0}
				var low := gain_db(make(cls, sr, values), 100.0, sr)
				var mid := gain_db(make(cls, sr, values), 1000.0, sr)
				highs.append(gain_db(make(cls, sr, values), 8000.0, sr) - mid)
				# The curve at drive 0 takes about 2 dB off a 0.25 sine.
				usable = usable and low > -6.0 and mid > -8.0
				seen.append("tone %s: 100 Hz %.1f, 1 kHz %.1f, 8 kHz %.1f" % [tone, low, mid, highs[-1] + mid])
			var rising := true
			for i in range(1, highs.size()):
				rising = rising and highs[i] > highs[i - 1]
			check("%s: tone goes from dark to bright @%d" % [cls, sr], rising and highs[-1] - highs[0] > 9.0 and usable,
					"; ".join(seen))
		"FilteredDelay":
			check_echo_highpass(cls, sr, "hp_freq", 0.0, 0.8, 100.0, {"resonance": 0.0, "lp_freq": 1.0})
			check_long_tail(cls, sr, {"delay_time": 0.05, "feedback": 0.95, "resonance": 0.9, "lp_freq": 1.0, "hp_freq": 0.0, "mix": 1.0})
		"TapeDelay":
			check_echo_highpass(cls, sr, "filtering", 0.0, 1.0, 40.0, {"saturation": 0.0, "wow_amount": 0.0})
			check_long_tail(cls, sr, {"delay_time": 0.05, "feedback": 0.95, "saturation": 0.0, "wow_amount": 0.5, "filtering": 0.0, "mix": 1.0})
		"FormantFilter":
			# Vowel I has its first formant at 270 Hz, vowel A at 800 Hz.
			var a := gains(cls, sr, {"vowel_position": 0.0}, [270.0, 800.0])
			var fx := make(cls, sr)
			set_param(fx, "vowel_position", 2.0)
			var low := gain_db(fx, 270.0, sr)
			check("%s: moves to the new vowel after a change @%d" % [cls, sr], low >= a[0] + 12.0,
					"270 Hz: %.1f dB as vowel A, %.1f dB after changing to I" % [a[0], low], gain_level([a[0], low]))
			# The end of the range is U (first formant 325 Hz), not O (450 Hz).
			var u := gains(cls, sr, {"vowel_position": 4.0}, [325.0, 450.0])
			check("%s: vowel_position 4 is vowel U @%d" % [cls, sr], u[0] >= u[1] + 6.0,
					"325 Hz %.1f dB, 450 Hz %.1f dB" % [u[0], u[1]], gain_level(u))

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
			# Bipolar velocity passes through 0 at velocity 0.5 by design, and bipolar articulation
			# means the same (see check_bipolar).
			if src.get_class() in ["VelocityModSource", "ArticulationModSource"] and src.get("bipolar"):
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
			"%s values %.3f..%.3f, range %.3f..%.3f" % ["finite" if finite else "NON-FINITE", lo, hi, want[0], want[1]],
			0.0 if finite else INF)

# What `bipolar` means: inputs 0, 0.5 and 1 give min_value, 0 and max_value. Without this a
# source could ignore the property and still stay within the bipolar range above.
func check_bipolar(cls: String) -> void:
	var src: ModulationSource = ClassDB.instantiate(cls)
	src.set("min_value", 0.2)
	src.set("max_value", 0.7)
	src.set("bipolar", true)
	var got: Array[float] = []
	for input: float in [0.0, 0.5, 1.0]:
		var ctx := SynthNoteContext.new()
		ctx.note_on(60.0, input)
		ctx.articulation = input
		got.append(src.get_value(ctx))
	var ok := absf(got[0] - 0.2) < 0.001 and absf(got[1]) < 0.001 and absf(got[2] - 0.7) < 0.001
	check("%s: bipolar maps the middle input to 0" % cls, ok,
			"inputs 0, 0.5, 1 give %.3f, %.3f, %.3f, expected 0.200, 0.000, 0.700" % got,
			0.0 if is_finite(got[0] + got[1] + got[2]) else INF)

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
		if ClassDB.class_get_property_list(cls, true).any(func(info: Dictionary) -> bool: return info.name == "bipolar"):
			check_bipolar(cls)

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
			check_settles(cls, sr)
			check_tail(cls, sr)
			check_reset(cls, sr)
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
