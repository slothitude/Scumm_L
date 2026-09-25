## LLM endpoint configuration and game constants.
## Registered as autoload in project.godot — access globally via GameConsts.CONSTANT_NAME.

extends Node

# --- LLM Endpoints (2-tier fallback cascade, then error) ---

# Tier 1: Local Qwen brain (llama.cpp on Lappy, via Tailscale) — ~20.6 tok/s
const BRAIN_URL: String = "http://100.123.86.14:8488/v1/chat/completions"
const BRAIN_MODEL: String = "Qwen_Qwen3.6-35B-A3B-Q4_K_M.gguf"
const BRAIN_KEY: String = ""
# Qwen3.6 is a thinking model — disable thinking so replies are raw JSON.
const BRAIN_EXTRA_BODY: Dictionary = {"chat_template_kwargs": {"enable_thinking": false}}

# Tier 2: OpenRouter free tier (LiteLLM alias on Lappy, via Tailscale)
const OPENROUTER_URL: String = "http://100.123.86.14:4000/v1/chat/completions"
const OPENROUTER_MODEL: String = "openrouter/free"
const OPENROUTER_KEY: String = "sk-litellm-b15241627ba17201797f1446b25d82a9"

# --- LLM Settings ---
const LLM_TIMEOUT: float = 120.0
const MAX_HISTORY_MESSAGES: int = 10  # Recent messages sent to LLM
const LLM_TEMPERATURE: float = 0.8

# --- Image Generation ---
const IMAGE_URL: String = "http://192.168.0.33:4000/v1/images/generations"
const IMAGE_MODEL: String = "schnell"

# --- Image Service (Bonsai FLUX pipeline) ---
const IMAGE_SERVICE_URL: String = "http://100.84.161.63:8010"
const IMAGE_CACHE_DIR: String = "user://image_cache"
const IMAGE_GENERATION_TIMEOUT: float = 300.0

# --- TTS Service (Kokoro on Lappy, port 8011) ---
# Tailnet address is http://100.123.86.14:8011 — switch to it when Tailscale is
# up on Rog; the LAN address below is verified reachable from Rog.
const TTS_SERVICE_URL: String = "http://192.168.0.33:8011"
const TTS_TIMEOUT: float = 60.0
const TTS_DEFAULT_VOICE: String = "af_heart"
const TTS_ENABLED: bool = true

# --- Asset Paths ---
const ASSETS_MODELS: String = "res://assets/models/"

# --- 3D Scene Defaults ---
const CAMERA_OFFSET: Vector3 = Vector3(0, 4, 7)
const CAMERA_SIZE: float = 6.0
const LIGHT_DIRECTION: Vector3 = Vector3(-0.5, -1, -0.3)
const LIGHT_ENERGY: float = 1.2
const AMBIENT_COLOR: Color = Color(0.3, 0.25, 0.35)
const CLICK_LAYER: int = 2  # Physics layer for hotspot click detection
const FLOOR_COLOR: Color = Color(0.15, 0.12, 0.1)

# --- UI Colors ---
const COLOR_BG: Color = Color(0.08, 0.06, 0.12)
const COLOR_TEXT: Color = Color(0.9, 0.85, 0.75)
const COLOR_ACCENT: Color = Color(1.0, 0.9, 0.7)
const COLOR_INPUT: Color = Color(0.12, 0.1, 0.18)
const COLOR_NARRATION_BG: Color = Color(0.05, 0.04, 0.08, 0.9)
const COLOR_HOTSPOT_BORDER: Color = Color(1, 1, 1, 0.3)
const COLOR_HOTSPOT_HOVER: Color = Color(1, 1, 0.5, 0.6)
