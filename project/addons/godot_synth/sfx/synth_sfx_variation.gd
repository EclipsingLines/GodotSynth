@tool
class_name SynthSfxVariation
extends Resource
## How one setting of an [SynthSfxRecipe] differs from shot to shot.
##
## [member parameter] is one of:
## [br]- [code]pitch[/code]: semitones.
## [br]- [code]volume_db[/code]: decibels.
## [br]- [code]length[/code]: seconds.
## [br]- any other parameter of the recipe's configuration, as
## [method AudioSynthPlayer.has_parameter] names them: [code]pulse_width[/code],
## [code]decay[/code], [code]fx0.cutoff[/code].
## [br][br]
## Each shot draws a value from [member low] to [member high] and adds it to what
## the recipe and its configuration are set to, so 0 is the sound as designed.
## The [code]variation[/code] amount of [method SynthSfxPlayer.play] scales it.

## How the drawn values are spread over the range.
enum Spread {
	EVEN, ## Every value is as likely as any other.
	MIDDLE, ## Mostly near the middle of the range, rarely at its ends.
}

## The setting to vary (see the class description).
@export var parameter: String = "pitch"
## The lowest offset, in the parameter's own units.
@export var low: float = -1.0
## The highest offset, in the parameter's own units.
@export var high: float = 1.0
## How the offsets are spread between [member low] and [member high].
@export var spread: Spread = Spread.EVEN


## A variation in one line of code.
static func make(name: String, from: float, to: float, distribution: Spread = Spread.EVEN) -> SynthSfxVariation:
	var out := SynthSfxVariation.new()
	out.parameter = name
	out.low = from
	out.high = to
	out.spread = distribution
	return out


## Draws one offset at full variation. Always takes the same number of values
## from [param rng], whatever the range is.
func draw(rng: RandomNumberGenerator) -> float:
	var first := rng.randf()
	var second := rng.randf()
	var at := first if spread == Spread.EVEN else 0.5 * (first + second)
	var from := low if is_finite(low) else 0.0
	var to := high if is_finite(high) else 0.0
	return lerpf(from, to, at)
