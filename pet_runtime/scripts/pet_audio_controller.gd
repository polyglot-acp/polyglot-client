extends Node

## Optional, strictly opt-in audio & notification chime controller for Polyglot Pet Runtime.
## - Off by default (`enabled = false`); respects `mute_when_focused` and a per-chime cooldown
##   so background agents feel helpful without ever becoming noisy.
## - Plays pack-bundled .ogg / .wav / .mp3 clips declared in `pet.json["audio"]` if present,
##   or falls back to a warm procedural bell/marimba chime synthesized in memory (zero bundled
##   binary assets required in the public repository).

var enabled: bool = false
var volume: float = 0.6
var mute_when_focused: bool = true
var host_window_focused: bool = false
var cooldown_sec: float = 6.5

var _player: AudioStreamPlayer
var _pack_dir: String = ""
var _audio_map: Dictionary = {} # event_key -> Array[String] (resolved file paths)
var _stream_cache: Dictionary = {} # path -> AudioStream
var _procedural_cache: Dictionary = {} # event_key -> AudioStreamWAV
var _last_clip_idx: Dictionary = {} # event_key -> int
var _last_play_msec: int = -100000
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	_rng.randomize()
	_player = AudioStreamPlayer.new()
	_player.name = "PetAudioPlayer"
	add_child(_player)


func setup(cfg, pack_dir: String, manifest: Dictionary) -> void:
	_pack_dir = pack_dir
	_audio_map.clear()
	_stream_cache.clear()
	_last_clip_idx.clear()
	if cfg != null:
		enabled = bool(cfg.audio_enabled)
		volume = clampf(float(cfg.audio_volume), 0.0, 1.0)
		mute_when_focused = bool(cfg.audio_mute_when_focused)

	var raw_audio: Variant = manifest.get("audio", null)
	if raw_audio is Dictionary:
		for k_v in (raw_audio as Dictionary).keys():
			var key: String = String(k_v).strip_edges().to_lower()
			var val: Variant = (raw_audio as Dictionary)[k_v]
			var resolved_list: Array[String] = []
			if val is String:
				var rp := _resolve_clip_path(String(val))
				if rp != "":
					resolved_list.append(rp)
			elif val is Array:
				for item in (val as Array):
					var rp := _resolve_clip_path(String(item))
					if rp != "":
						resolved_list.append(rp)
			if not resolved_list.is_empty():
				_audio_map[key] = resolved_list


func has_pack_audio() -> bool:
	return not _audio_map.is_empty()


func apply_config_patch(patch: Dictionary) -> void:
	if patch.has("enabled"):
		enabled = bool(patch["enabled"])
	if patch.has("volume"):
		volume = clampf(float(patch["volume"]), 0.0, 1.0)
	if patch.has("mute_when_focused"):
		mute_when_focused = bool(patch["mute_when_focused"])
	if bool(patch.get("test_chime", false)):
		play_event("done_long", true)


func play_event(event_key: String, force_preview: bool = false) -> bool:
	if _player == null:
		return false
	if not force_preview:
		if not enabled:
			return false
		if mute_when_focused and host_window_focused:
			return false
		var now_ms: int = Time.get_ticks_msec()
		if float(now_ms - _last_play_msec) * 0.001 < cooldown_sec:
			return false

	var key: String = event_key.strip_edges().to_lower()
	var stream: AudioStream = _pick_pack_stream(key)
	if stream == null and key == "done_long":
		stream = _pick_pack_stream("done")
	if stream == null:
		stream = _get_procedural_chime(key)
	if stream == null:
		return false

	var vol: float = clampf(volume, 0.02, 1.0)
	_player.volume_db = linear_to_db(vol)
	_player.stream = stream
	_player.play()
	if not force_preview:
		_last_play_msec = Time.get_ticks_msec()
	return true


func _resolve_clip_path(raw_path: String) -> String:
	var clean: String = raw_path.strip_edges().replace("\\", "/")
	if clean == "":
		return ""
	if FileAccess.file_exists(clean):
		return clean
	if _pack_dir != "":
		var joined: String = _pack_dir.path_join(clean).simplify_path()
		if FileAccess.file_exists(joined):
			return joined
	return ""


func _pick_pack_stream(key: String) -> AudioStream:
	if not _audio_map.has(key):
		return null
	var list: Array = _audio_map[key] as Array
	if list.is_empty():
		return null
	var idx: int = 0
	if list.size() > 1:
		var prev_i: int = int(_last_clip_idx.get(key, -1))
		idx = _rng.randi() % list.size()
		if idx == prev_i:
			idx = (idx + 1) % list.size()
	_last_clip_idx[key] = idx
	var path: String = String(list[idx])
	if _stream_cache.has(path):
		return _stream_cache[path] as AudioStream
	var loaded: AudioStream = _load_audio_file(path)
	if loaded != null:
		_stream_cache[path] = loaded
	return loaded


static func _load_audio_file(path: String) -> AudioStream:
	var low: String = path.to_lower()
	if low.ends_with(".ogg"):
		return AudioStreamOggVorbis.load_from_file(path)
	elif low.ends_with(".mp3"):
		var bytes: PackedByteArray = FileAccess.get_file_as_bytes(path)
		if bytes.is_empty():
			return null
		var mp3 := AudioStreamMP3.new()
		mp3.data = bytes
		return mp3
	elif low.ends_with(".wav"):
		return AudioStreamWAV.load_from_file(path)
	return null


func _get_procedural_chime(key: String) -> AudioStreamWAV:
	if _procedural_cache.has(key):
		return _procedural_cache[key] as AudioStreamWAV
	var notes: Array[Array] = [] # [freq_hz, start_sec, dur_sec, amp]
	match key:
		"needs_permission":
			notes = [[659.25, 0.0, 0.14, 0.24], [880.0, 0.11, 0.22, 0.26]] # E5 -> A5 attentive chime
		"done_long":
			notes = [[523.25, 0.0, 0.14, 0.20], [659.25, 0.09, 0.16, 0.22], [783.99, 0.18, 0.28, 0.24]] # C5-E5-G5
		"error":
			notes = [[392.0, 0.0, 0.13, 0.22], [329.63, 0.12, 0.22, 0.20]] # G4 -> E4 soft alert
		"wake":
			notes = [[587.33, 0.0, 0.12, 0.16], [783.99, 0.08, 0.20, 0.18]] # D5 -> G5
		"drop_files":
			notes = [[740.0, 0.0, 0.11, 0.18]] # F#5 soft tactile pop
		_:
			notes = [[698.46, 0.0, 0.20, 0.18]] # F5 single soft bell

	var wav := _synthesize_chime_wav(notes)
	_procedural_cache[key] = wav
	return wav


static func _synthesize_chime_wav(notes: Array[Array]) -> AudioStreamWAV:
	const SAMPLE_RATE := 22050
	var max_t: float = 0.25
	for n in notes:
		max_t = maxf(max_t, float(n[1]) + float(n[2]) + 0.04)
	var sample_count: int = int(ceil(max_t * float(SAMPLE_RATE)))
	var data := PackedByteArray()
	data.resize(sample_count * 2)

	for i in range(sample_count):
		var t: float = float(i) / float(SAMPLE_RATE)
		var acc: float = 0.0
		for n in notes:
			var freq: float = float(n[0])
			var t0: float = float(n[1])
			var dur: float = float(n[2])
			var amp: float = float(n[3])
			if t < t0 or t > t0 + dur:
				continue
			var lt: float = t - t0
			var attack: float = minf(lt / 0.010, 1.0)
			var decay: float = exp(-lt / maxf(dur * 0.36, 0.03))
			var env: float = attack * decay
			# Soft marimba/bell voice: fundamental + gentle 2nd harmonic
			var wave: float = sin(TAU * freq * lt) * 0.82 + sin(TAU * freq * 2.0 * lt) * 0.18
			acc += wave * env * amp
		var s16: int = clampi(int(round(acc * 32767.0)), -32767, 32767)
		data[i * 2] = s16 & 0xFF
		data[i * 2 + 1] = (s16 >> 8) & 0xFF

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = SAMPLE_RATE
	wav.stereo = false
	wav.data = data
	return wav
