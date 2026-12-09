extends RefCounted
class_name Sfx

## Small sound effects synthesized at startup, so the game ships no audio files.
## Each stream is built once and shared.

const MIX_RATE := 22050

static var _cache := {}


## A short, punchy gunshot: a low thump under a burst of filtered noise.
static func gunshot() -> AudioStreamWAV:
	return _cached("gunshot", func() -> PackedFloat32Array:
		var samples := PackedFloat32Array()
		var length := int(MIX_RATE * 0.22)
		samples.resize(length)
		var rng := RandomNumberGenerator.new()
		rng.seed = 7
		var low := 0.0
		var phase := 0.0
		for i in length:
			var t := float(i) / MIX_RATE
			var noise := rng.randf_range(-1.0, 1.0)
			low += (noise - low) * 0.35
			var crack := (noise * 0.35 + low * 0.65) * exp(-t * 32.0)
			phase += TAU * lerpf(150.0, 55.0, minf(t / 0.12, 1.0)) / MIX_RATE
			var thump := sin(phase) * exp(-t * 18.0)
			samples[i] = clampf(crack * 0.9 + thump * 0.75, -1.0, 1.0)
		return samples
	)


## A bright tick for a confirmed hit.
static func hit_tick() -> AudioStreamWAV:
	return _cached("hit_tick", func() -> PackedFloat32Array:
		var samples := PackedFloat32Array()
		var length := int(MIX_RATE * 0.07)
		samples.resize(length)
		for i in length:
			var t := float(i) / MIX_RATE
			samples[i] = (sin(TAU * 1950.0 * t) * 0.6 + sin(TAU * 2900.0 * t) * 0.25) * exp(-t * 55.0)
		return samples
	)


## A lower, two-note chime for a kill.
static func kill_chime() -> AudioStreamWAV:
	return _cached("kill_chime", func() -> PackedFloat32Array:
		var samples := PackedFloat32Array()
		var length := int(MIX_RATE * 0.32)
		samples.resize(length)
		for i in length:
			var t := float(i) / MIX_RATE
			var freq := 880.0 if t < 0.09 else 1318.5
			var start := 0.0 if t < 0.09 else 0.09
			samples[i] = sin(TAU * freq * t) * 0.45 * exp(-(t - start) * 14.0)
		return samples
	)


## A muffled thud for taking damage.
static func hurt() -> AudioStreamWAV:
	return _cached("hurt", func() -> PackedFloat32Array:
		var samples := PackedFloat32Array()
		var length := int(MIX_RATE * 0.16)
		samples.resize(length)
		var phase := 0.0
		for i in length:
			var t := float(i) / MIX_RATE
			phase += TAU * lerpf(120.0, 70.0, t / 0.16) / MIX_RATE
			samples[i] = sin(phase) * 0.8 * exp(-t * 22.0)
		return samples
	)


static func _cached(key: String, build: Callable) -> AudioStreamWAV:
	if _cache.has(key):
		return _cache[key]
	var samples: PackedFloat32Array = build.call()
	var data := PackedByteArray()
	data.resize(samples.size() * 2)
	for i in samples.size():
		data.encode_s16(i * 2, int(clampf(samples[i], -1.0, 1.0) * 32767.0))
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = MIX_RATE
	stream.stereo = false
	stream.data = data
	_cache[key] = stream
	return stream
