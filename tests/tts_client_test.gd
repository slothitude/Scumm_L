extends SceneTree

## Phase 5 TTS integration test.
## Synthesizes "hello" against the live Kokoro service and verifies the client
## degrades gracefully when the service is unreachable.
## Run headless:
##   Godot_v4.6.1-stable_win64_console.exe --headless --path <project> \
##     --script res://tests/tts_client_test.gd
## Exits 0 when all checks pass, 1 otherwise. Online checks need the TTS
## service live at GameConsts.TTS_SERVICE_URL; the offline check passes always.

var _passed: int = 0
var _failed: int = 0
var _ran: bool = false
var _finished: bool = false


func _process(_delta: float) -> bool:
	# Returning true ends the SceneTree loop — keep it alive until _run() is done.
	if _finished:
		return true
	if not _ran:
		_ran = true
		_run()
	return false


func _run() -> void:
	print("=== SCULMM TTS CLIENT TEST ===")
	await process_frame  # let autoloads settle

	# 1. Voicecast loads and maps speakers
	var tts := _make_client("")
	var cast: Dictionary = tts.get_voicecast()
	_check("voicecast loaded", cast.size() >= 5, "entries=%d" % cast.size())
	_check("narrator voice is af_heart",
			str(cast.get("narrator", {}).get("voice", "")) == "af_heart")
	_check("voice_for innkeeper -> am_onyx", tts.voice_for("innkeeper") == "am_onyx")
	_check("voice_for unknown speaker falls back to narrator",
			tts.voice_for("mysterious_cloaked_figure") == "af_heart")

	# 2. Live synthesis of "hello"
	var result: Dictionary = await tts.synthesize("hello", "am_onyx")
	_check("synthesize returned audio", not result.is_empty())
	if not result.is_empty():
		var audio: PackedByteArray = result.get("audio_data", PackedByteArray())
		_check("audio_data is a WAV payload", audio.size() > 1000, "bytes=%d" % audio.size())
		_check("duration_ms > 0", int(result.get("duration_ms", 0)) > 0,
				"duration_ms=%s" % str(result.get("duration_ms")))
		_check("word_timings present", (result.get("word_timings", []) as Array).size() > 0)

	# 3. Repeat request hits the client-side cache
	var again: Dictionary = await tts.synthesize("hello", "am_onyx")
	_check("repeat synthesize served from cache",
			bool(again.get("cached", false)) and not again.is_empty())

	# 4. play_voice completes and emits voice_complete(word_timings)
	var complete := [false, []]  # [fired, timings]
	tts.voice_complete.connect(func(t: Array) -> void:
		complete[0] = true
		complete[1] = t)
	tts.play_voice("hello there traveler", "am_onyx")
	var finished := await _await_signal_or_timeout(tts.voice_complete, 30.0)
	_check("play_voice emitted voice_complete", finished and complete[0])
	_check("voice_complete carried word timings",
			(complete[1] as Array).size() > 0, "timings=%d" % (complete[1] as Array).size())

	# 5. Service unreachable — must return {} without crashing, then fast-fail
	var offline := _make_client("http://127.0.0.1:9")
	var t0 := Time.get_ticks_msec()
	var dead: Dictionary = await offline.synthesize("nobody home", "af_heart")
	var first_ms := Time.get_ticks_msec() - t0
	_check("offline synthesize degrades to {}", dead.is_empty(), "keys=%s" % str(dead.keys()))
	_check("offline failure bounded (no hang)", first_ms < 65000, "ms=%d" % first_ms)

	# 6. Circuit breaker — repeat calls fail instantly instead of hanging
	t0 = Time.get_ticks_msec()
	dead = await offline.synthesize("nobody home", "af_heart")
	var second_ms := Time.get_ticks_msec() - t0
	_check("breaker fast-fails repeat offline calls",
			dead.is_empty() and second_ms < 1000, "ms=%d" % second_ms)

	print("=== RESULTS: %d passed, %d failed ===" % [_passed, _failed])
	_finished = true
	quit(1 if _failed > 0 else 0)


func _make_client(url: String) -> Node:
	var tts := Node.new()
	tts.name = "TTSClientTest"
	tts.set_script(load("res://core/tts_client.gd"))
	if url != "":
		tts.service_url = url
	root.add_child(tts)
	return tts


func _check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		_passed += 1
		print("PASS: %s" % name)
	else:
		_failed += 1
		print("FAIL: %s %s" % [name, ("— " + detail) if detail != "" else ""])


func _await_signal_or_timeout(sig: Signal, seconds: float) -> bool:
	var fired := {"v": false}
	var cb := func(_a = null) -> void: fired["v"] = true
	sig.connect(cb)
	var elapsed := 0.0
	while not fired["v"] and elapsed < seconds:
		await create_timer(0.1).timeout
		elapsed += 0.1
	if not fired["v"]:
		sig.disconnect(cb)
	return fired["v"]
