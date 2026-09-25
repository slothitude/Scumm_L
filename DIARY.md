# SCULMM Engine — DIARY

Build ledger for the SCULMM engine. Phases 1–6 were logged in session notes;
this file starts as the Phase 7 ledger and carries the project forward.

---

## Phase 7 — THE PROOF GAME: "The Rusty Key" (2026-09-26)

**Verdict: GREEN. 2x-clear gates passed. Web build exported.**

The proof game: a complete 2-room point-and-click adventure that exercises every
engine system built in Phases 1–6 — LLM narration + NPC control (P4), verb coin
(P3), click-to-walk with navmesh pathfinding (P2), TTS cast voices (P5), toon cel
rendering + spring camera (P6).

### What was built

- **World data (JSON, loaded at runtime)**
  - `data/rooms/tavern.json` — The Rusty Anchor Tavern. Hotspots: bar_counter,
    door_back (exit → village), fireplace, keg, mysterious_stranger, innkeeper.
    One convex walkbox over the tavern floor; player spawn (0, 0.55, 3).
  - `data/rooms/village.json` — Village Square. Hotspots: fountain,
    merchant_stall, well, guard, alley, tavern_door (exit → tavern). Walkbox
    over the square; player spawn (0, 0.55, 4).
  - `data/characters/cast.json` — 4 characters with voice + personality:
    stranger (am_adam, riddles), innkeeper (am_onyx, friendly), merchant
    (am_puck, eager), guard (am_michael, bored). Personalities are seeded into
    `GameState.npc_states` so they reach the LLM through the prompt's world
    context.
  - `data/items/items.json` — rusty_key, coin, lantern (labels + descriptions).
- **`scripts/game_data.gd`** — RefCounted. Loads the world, converts JSON to
  engine types (arrays → Vector3, degrees → radians, walkboxes →
  PackedVector3Array), populates `GameState.rooms` / `npc_states`, registers
  puzzle handlers + exits with the event system, merges cast voices into the
  TTS client. Every mutation goes through `GameState.apply_state_changes()`
  (engine law #1) — nothing bypasses validation.
- **`core/game_manager.gd`** — on startup: loads the game data, then builds the
  first room; from there the engine handles everything (verb coin → event
  system → scripted puzzle or LLM → state change → render/room transition).
  New wiring: `game_data.narration_line` (canned mechanic lines) and
  `game_data.room_mutated` (rebuilds the 3D view when puzzle scripting reveals
  room content). `_show_room` split into `_build_room_view` +
  `_rebuild_room_view` so a reveal refreshes the scene without re-printing the
  room intro.
- **`core/tts_client.gd`** — added `merge_voicecast()`: cast.json layers over
  voicecast.json; the narrator entry is never overwritten.
- **`data/characters/voicecast.json`** — added `guard` → am_michael.
- **`export_presets.cfg`** — Web preset, portrait (540x960 from project.godot),
  threads off, JSON data files included via export filter.

### The puzzle chain (scripted mechanics + LLM narration)

| Step | Interaction | Mechanic (scripted, deterministic) | Narration |
|------|-------------|-------------------------------------|-----------|
| 1 | LOOK at keg | flag `keg_looked` | LLM narrates the glint (mock-verified) |
| 2 | TAKE from keg | `rusty_key` given, flag `keg_taken` | canned line, no LLM |
| 3 | TALK to stranger | flag `met_stranger` | LLM dialog: "The old well remembers what the fountain forgets..." in am_adam (mock-verified) |
| 4 | USE rusty_key on well | flag `well_unlocked`, `coin` given | canned line |
| 5 | GIVE coin to merchant (armed coin + USE on stall) | `coin` taken, `lantern` given, flag `merchant_paid` | canned line |
| 6a | USE (nothing) on alley, no lantern | — | "The alley is too dark without a light source." |
| 6b | USE lantern on alley | flags `alley_lit` + `demo_complete`; hidden_door hotspot added to the village room; 3D view rebuilds | canned reveal — end of demo |

Wrong-item paths (well, merchant, alley), repeat-interaction guards (no item
duplication, no double reveal), and the owning-the-lantern-without-arming-it
hint are all handled and tested.

### Test evidence (2x-clear gate)

All six batteries, two consecutive full passes, zero failures — **316 checks
per pass**:

| Suite | Checks |
|-------|--------|
| engine_tests.gd (P1) | 17 |
| gm_tests.gd (P4) | 59 |
| ui_tests.gd (P3) | 41 |
| walkbox_tests.gd (P2) | 38 |
| cinematic_tests.gd (P6) | 65 |
| **game_tests.gd (P7, new)** | **96** |

`tts_client_test.gd` (P5) also fully green, 14/14, against the live Kokoro
service on Lappy.

`tests/game_tests.gd` covers: both rooms load with the correct hotspots, exits
and cast bridges; walkboxes bake into navmeshes from the JSON polygons (snap
valid inside, rejected off-walkbox); the full puzzle chain via scripted
verb+object triggers with a mock LLM (`MockLLM` queue → Game Master → parser →
validated state apply); tavern ↔ village room transitions; unknown-room
proposals still rejected by the engine; unscripted objects (fireplace,
fountain) still fall through to the LLM via `unhandled_event`; cast voices
resolve (stranger→am_adam, innkeeper→am_onyx, merchant→am_puck,
guard→am_michael); the main scene boots the world end-to-end.

### Export

- `--export-release "Web" build/web/index.html` — DONE.
- Artifacts: `build/web/index.html`, `index.pck` (758 KB), `index.wasm`
  (37.7 MB), `index.js`, audio worklets, icons.
- Verified the .pck packages all five world JSON files
  (`data/rooms/tavern.json`, `data/rooms/village.json`,
  `data/characters/cast.json`, `data/items/items.json`,
  `data/characters/voicecast.json`).
- Verified the exported pack boots headless with zero errors
  (`--headless --main-pack build/web/index.pck --quit-after 120`, exit 0).

### Deviations / notes

1. **ui_tests.gd touched (3 assertions)**: the world is now data-driven, so
   the tavern exit hotspot is `door_back` (label kept "Door to Village"). The
   sentence-line test now clicks `door_back`; assertions and their meaning are
   unchanged. All other suites untouched.
2. **`innkeeper` added as a tavern hotspot** beyond the five objects listed in
   the work order — cast.json defines him (am_onyx) and leaving him
   unclickable would make the cast entry dead content.
3. **`tavern_door` added to the village** hotspot list — "Exit back to the
   tavern" requires an exit hotspot; the village object list in the work order
   did not name one.
4. **Mechanics scripted, riddle beats LLM-narrated**: puzzle mechanics are
   deterministic so the demo can always be finished even with the LLM down;
   LOOK-keg and TALK-stranger go through the Game Master (canned fallbacks if
   the LLM is unavailable/busy/failing). Free interactions (bar, fireplace,
   fountain, guard, doors, free text) remain fully LLM-driven.
5. **`.gitignore` ignores `export_presets.cfg`** — the file exists on disk and
   the export works, but it will not be committed unless the ignore line is
   removed. Left as-is (outside this phase's contract); recommend un-ignoring.
6. Phase 1–6 code remains uncommitted in git (working-tree only) — matching
   the existing house pattern; no commits were requested for this phase.
