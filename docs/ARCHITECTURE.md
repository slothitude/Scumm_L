# SCULMM Engine Architecture

Forked from Scumm_L (github.com/slothitude/Scumm_L) — Phase 1 engine foundation.

## core/ — the engine

| File | Summary |
|------|---------|
| `core/game_manager.gd` | Main-scene orchestrator: builds the UI programmatically, wires all signals, and drives the input → prompt → LLM → parse → state-apply → render loop. |
| `core/game_state.gd` | Authoritative mutable state (autoload `GameState`): rooms/hotspots data, inventory, flags, NPC states, action history — every mutator emits a signal and validates LLM-proposed changes before applying. |
| `core/llm_client.gd` | HTTPRequest-based LLM caller with fallback cascade (local Qwen brain → OpenRouter free → error), emitting `response_received` / `request_failed` / `request_status`. |
| `core/constants.gd` | Autoload `GameConsts`: endpoint URLs/models/keys, LLM settings, image-service config, 3D scene defaults, and UI palette. |
| `core/prompt_builder.gd` | Assembles the OpenAI-style message array: system prompt (JSON response contract) + world-state context + recent history + current action. |
| `core/response_parser.gd` | Validates/repairs LLM JSON — strips code fences, brace-extracts embedded JSON, normalizes narration / state_changes / image_requests, falls back to narration-only. |
| `core/room_renderer.gd` | Builds a per-room 3D scene in a SubViewport (camera, lights, floor, GLB hotspots) with raycast click detection that emits `hotspot_clicked`. |
| `core/image_client.gd` | Async 3-slot HTTP pool for the FLUX image service; disk-cache-first, decodes base64 PNG to Texture2D and emits `image_received` / `image_failed`. |
| `core/image_cache.gd` | Disk cache for generated images at `user://image_cache/{type}/{id}.png` with save/load/invalidate. |
| `core/ui_icons.gd` | Semantic path constants mapping verbs/actions to UI icon PNGs in `assets/ui/icons/`. |

## Engine law

See the header of `core/game_manager.gd` — six rules covering engine authority, audio-clock,
walkboxes, verb intents, logic separation, and user-gated art.

## Full-engine layout (Phase 1 skeleton)

```
core/            the engine (above)
scripts/         game-specific logic
scenes/          room scenes
assets/
  backgrounds/   Flux-generated backgrounds
  characters/    Monkey Mesh GLBs
  audio/         music/ sfx/ voice/ (TTS voice lines)
data/
  rooms/         room definitions as JSON
  characters/    character definitions (voice, personality, model)
  items/         inventory item definitions
tests/           engine_tests.gd headless battery
```

## LLM endpoints (fallback cascade)

| Tier | Endpoint | Model |
|------|----------|-------|
| 1 | `http://100.123.86.14:8488/v1/chat/completions` (Lappy llama.cpp via Tailscale) | `Qwen_Qwen3.6-35B-A3B-Q4_K_M.gguf`, thinking disabled via `chat_template_kwargs` |
| 2 | `http://100.123.86.14:4000/v1/chat/completions` (LiteLLM via Tailscale) | `openrouter/free` |
| — | both fail | `request_failed` error |

## Tests

```
C:\Users\aaron\AppData\Local\Godot\Godot_v4.6.1-stable_win64_console.exe --headless \
  --path C:\Users\aaron\sculmm-engine --script res://tests/engine_tests.gd
```
