## Async client for the SCULMM TTS service (Kokoro on Lappy, port 8011).
## synthesize() returns {audio_data: PackedByteArray (WAV), duration_ms: int,
## word_timings: Array} — {} on any failure so callers can fall back to
## text-only display without crashing.
## play_voice() synthesizes (via cache) and plays the line as AudioStreamWAV,
## then emits voice_complete(word_timings) for lip-sync (Phase 6).

extends Node

signal voice_complete(word_timings: Array)
signal voice_failed(reason: String)
signal _playback_done

const VOICECAST_PATH := "res://data/characters/voicecast.json"
const MEM_CACHE_MAX := 64
const DISABLE_RETRY_MS := 60000  # circuit breaker: retry the service after 60s

var service_url: String = GameConsts.TTS_SERVICE_URL  # overridable (tests)
var request_timeout: float = GameConsts.TTS_TIMEOUT

var _http: HTTPRequest
var _player: AudioStreamPlayer
var _mem_cache: Dictionary = {}
var _voicecast: Dictionary = {}
var _request_in_flight := false
var _disabled_until_ms := 0


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.name = "TTSHTTP"
	_http.timeout = request_timeout
	add_child(_http)

	_player = AudioStreamPlayer.new()
	_player.name = "VoicePlayer"
	add_child(_player)
	_player.finished.connect(_on_player_finished)


## Ask the service for audio. Returns {} when the service is unreachable or the
## payload is unusable — never throws, never blocks the game.
func synthesize(text: String, voice_id: String) -> Dictionary:
	text = text.strip_edges()
	if text == "" or _request_in_flight:
		return {}

	var key := "%s|%s" % [voice_id, text]
	if _mem_cache.has(key):
		var hit: Dictionary = _mem_cache[key].duplicate()
		hit["cached"] = true
		return hit

	# Circuit breaker — after a failure, skip the network and let the caller
	# fall back to text-only instantly until the service gets another chance.
	if Time.get_ticks_msec() < _disabled_until_ms:
		return {}

	var body := JSON.stringify({"text": text, "voice_id": voice_id, "speed": 1.0})
	var headers := PackedStringArray(["Content-Type: application/json"])
	_request_in_flight = true
	var err := _http.request(service_url + "/synthesize", headers, HTTPClient.METHOD_POST, body)
	if err != OK:
		_request_in_flight = false
		_trip_breaker()
		var reason := "request rejected (err=%d)" % err
		push_warning("[TTSClient] " + reason)
		voice_failed.emit(reason)
		return {}

	var res: Array = await _http.request_completed
	_request_in_flight = false
	var result: int = res[0]
	var code: int = res[1]
	var resp_body: PackedByteArray = res[3]
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		_trip_breaker()
		var reason := "service unavailable (result=%d code=%d)" % [result, code]
		push_warning("[TTSClient] " + reason)
		voice_failed.emit(reason)
		return {}

	var json := JSON.new()
	if json.parse(resp_body.get_string_from_utf8()) != OK:
		_trip_breaker()
		voice_failed.emit("TTS service returned invalid JSON")
		return {}
	var data: Dictionary = json.data
	var b64: String = str(data.get("audio_base64", ""))
	if b64 == "":
		_trip_breaker()
		voice_failed.emit("TTS service returned no audio")
		return {}

	var out := {
		"audio_data": Marshalls.base64_to_raw(b64),
		"duration_ms": int(data.get("duration_ms", 0)),
		"word_timings": data.get("word_timings", []),
	}
	if _mem_cache.size() >= MEM_CACHE_MAX:
		_mem_cache.erase(_mem_cache.keys()[0])
	_mem_cache[key] = out.duplicate(true)
	_disabled_until_ms = 0  # service is back
	return out


## Synthesize (usually a cache hit) and speak. Emits voice_complete once the
## line finishes — or immediately in headless/dummy-audio situations.
func play_voice(text: String, voice_id: String) -> void:
	var result: Dictionary = await synthesize(text, voice_id)
	if result.is_empty():
		return  # voice_failed already emitted by synthesize

	var stream := _make_stream(result["audio_data"])
	if stream == null:
		voice_failed.emit("undecodable WAV payload")
		return

	_player.stop()
	_player.stream = stream
	_player.play()
	if _player.playing:
		# `finished` (wired in _ready) normally ends the wait; the timer guards
		# against a driver that never fires it (headless/dummy audio).
		var guard := get_tree().create_timer(stream.get_length() + 5.0)
		guard.timeout.connect(_on_player_finished, CONNECT_ONE_SHOT)
		await _playback_done
	voice_complete.emit(result["word_timings"])


## Merge character voices from game data (data/characters/cast.json) into the
## cast, on top of voicecast.json. The narrator entry is never overwritten.
## Returns the number of speakers added or updated.
func merge_voicecast(extra: Dictionary) -> int:
	var added := 0
	var cast := get_voicecast()
	for speaker in extra:
		if str(speaker) == "narrator":
			continue
		var entry = extra[speaker]
		if entry is Dictionary and str(entry.get("voice", "")) != "":
			cast[str(speaker)] = {"voice": str(entry["voice"])}
			added += 1
	return added


## Look up a speaker's Kokoro voice ID from voicecast.json, falling back to the
## narrator entry, then to GameConsts.TTS_DEFAULT_VOICE.
func voice_for(speaker: String) -> String:
	var cast := get_voicecast()
	var entry: Dictionary = cast.get(speaker.to_lower().strip_edges(), {})
	if entry.is_empty():
		entry = cast.get("narrator", {})
	return str(entry.get("voice", GameConsts.TTS_DEFAULT_VOICE))


func get_voicecast() -> Dictionary:
	if _voicecast.is_empty() and FileAccess.file_exists(VOICECAST_PATH):
		var f := FileAccess.open(VOICECAST_PATH, FileAccess.READ)
		if f:
			var parsed = JSON.parse_string(f.get_as_text())
			if parsed is Dictionary:
				_voicecast = parsed
	return _voicecast


func stop_voice() -> void:
	_player.stop()


# --- internals -------------------------------------------------------------

func _trip_breaker() -> void:
	_disabled_until_ms = Time.get_ticks_msec() + DISABLE_RETRY_MS


func _on_player_finished() -> void:
	_playback_done.emit()


## Minimal RIFF/WAV reader for the PCM16 mono streams the service emits —
## builds an AudioStreamWAV without depending on engine version specifics.
func _make_stream(wav: PackedByteArray) -> AudioStreamWAV:
	if wav.size() < 44 or wav.slice(0, 4).get_string_from_ascii() != "RIFF":
		return null
	var channels := 1
	var rate := 24000
	var bits := 16
	var data := PackedByteArray()
	var pos := 12  # skip "RIFF" header + "WAVE"
	while pos + 8 <= wav.size():
		var chunk_id := wav.slice(pos, pos + 4).get_string_from_ascii()
		var chunk_size := wav.decode_u32(pos + 4)
		var body := wav.slice(pos + 8, mini(pos + 8 + chunk_size, wav.size()))
		if chunk_id == "fmt " and body.size() >= 16:
			channels = body.decode_u16(2)
			rate = body.decode_u32(4)
			bits = body.decode_u16(14)
		elif chunk_id == "data":
			data = body
		pos += 8 + chunk_size + (chunk_size & 1)  # chunks are word-aligned
	if data.is_empty() or bits != 16:
		return null
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = rate
	stream.stereo = channels == 2
	stream.data = data
	return stream
