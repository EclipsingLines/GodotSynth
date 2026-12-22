#ifndef NOTE_ENDING_H
#define NOTE_ENDING_H

namespace godot {

class SynthNoteContext;
class ModulatedParameter;

// When a note is over, judged from the amplitude an engine really multiplies its
// output with. One per engine (and so per voice). Audio thread: allocates nothing.
//
// - A released note ends once its envelope (if any) has finished the release
//   and that amplitude is silent.
// - A released note whose amplitude does not fall by itself (no envelope, or an
//   envelope that comes to rest above silence) is faded out over FADE_SECONDS.
// - A held note ends when its envelope has come to rest at zero (sustain 0), or
//   when it was started silent (velocity 0).
class NoteEnding {
public:
	static constexpr float SILENT_AMPLITUDE = 0.001f;
	static constexpr float FADE_SECONDS = 0.008f;

	// A new note.
	void reset() {
		ended = false;
		held_audible = false;
		fade_length = 0;
		fade_left = 0;
	}

	// Call whenever the amplitude has been evaluated, with the value of
	// `p_amplitude` (null if the engine has none). The source of that parameter
	// is the only modulation source that has a say in the note's life.
	void judge(SynthNoteContext *p_context, const ModulatedParameter *p_amplitude, float p_value, float p_sample_rate);

	// Call once per sample: the gain of the note-off fade (1 outside it). Ends
	// the note when the fade is through.
	float next_gain(SynthNoteContext *p_context) {
		if (fade_length == 0 || ended) {
			return 1.0f;
		}
		fade_left--;
		if (fade_left <= 0) {
			finish(p_context);
			return 0.0f;
		}
		return (float)fade_left / (float)fade_length;
	}

	// True once the note is over: the engine has nothing more to play for it
	// (but still runs its effects).
	bool is_ended() const { return ended; }
	// Also for a note ended from outside (stolen voice, safety limit).
	void set_ended() { ended = true; }

private:
	bool ended = false;
	bool held_audible = false; // The envelope was at rest and the note could still be heard
	int fade_length = 0; // 0 = not fading
	int fade_left = 0;

	void finish(SynthNoteContext *p_context);
};

} // namespace godot

#endif // NOTE_ENDING_H
