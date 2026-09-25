"""SCULMM TTS Service — Kokoro text-to-speech for the SCULMM engine.

Runs on Lappy port 8011 in the audiobook venv (which has kokoro 0.9.4):
  cd ~/audiobook && ~/audiobook/venv/bin/python -m uvicorn tts_service:app \
      --host 0.0.0.0 --port 8011

Endpoints:
  POST /synthesize  — {text, voice_id, speed} -> {audio_base64, duration_ms, word_timings}
  GET  /voices      — available Kokoro voice IDs with descriptions
  GET  /health      — {ok: true}

audio_base64 is a 16-bit PCM mono WAV at 24 kHz (Kokoro native rate), ready for
Godot's AudioStreamWAV.load_from_buffer().

Word timings: Kokoro yields per-chunk audio without token timestamps, so word
boundaries are approximated by splitting the chunk text on spaces and
proportionally allocating the chunk duration weighted by word length.

Cache: identical text + voice + speed is served from a WAV file on disk
(TTS_CACHE_DIR, default ~/audiobook/tts_cache) to avoid regenerating repeats.
"""

import base64
import hashlib
import io
import logging
import os
import threading
import time
from typing import List, Optional

import soundfile as sf
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s")
log = logging.getLogger("tts_service")

app = FastAPI(title="SCULMM TTS Service")

SAMPLE_RATE = 24000
MAX_TEXT_CHARS = 1200
CACHE_DIR = os.environ.get("TTS_CACHE_DIR", os.path.expanduser("~/audiobook/tts_cache"))

# Voice catalog — all verified present in the Kokoro-82M voice set on Lappy.
VOICES = {
    "af_heart":   {"description": "warm female narrator", "lang": "en-us"},
    "af_sky":     {"description": "young female, bright", "lang": "en-us"},
    "af_bella":   {"description": "warm female, expressive", "lang": "en-us"},
    "af_nicole":  {"description": "soft female, quiet", "lang": "en-us"},
    "am_adam":    {"description": "neutral male, mysterious", "lang": "en-us"},
    "am_michael": {"description": "casual male, relaxed", "lang": "en-us"},
    "am_onyx":    {"description": "deep male, friendly", "lang": "en-us"},
    "am_puck":    {"description": "young male, eager", "lang": "en-us"},
}

_pipeline = None
_pipeline_lock = threading.Lock()


def _get_pipeline():
    """Lazy-load KPipeline once (heavy model load on first call)."""
    global _pipeline
    if _pipeline is None:
        from kokoro import KPipeline
        t0 = time.time()
        _pipeline = KPipeline(lang_code="a")
        log.info("KPipeline loaded in %.1fs", time.time() - t0)
    return _pipeline


class SynthesizeRequest(BaseModel):
    text: str
    voice_id: str = "af_heart"
    speed: float = 1.0


@app.get("/health")
def health():
    return {"ok": True, "service": "sculmm-tts", "port": 8011}


@app.get("/voices")
def voices():
    return {"voices": [
        {"id": vid, "description": meta["description"], "lang": meta["lang"]}
        for vid, meta in sorted(VOICES.items())
    ]}


@app.post("/synthesize")
def synthesize(req: SynthesizeRequest):
    text = (req.text or "").strip()
    if not text:
        raise HTTPException(status_code=400, detail="text is empty")
    if len(text) > MAX_TEXT_CHARS:
        text = text[:MAX_TEXT_CHARS]

    voice_id = req.voice_id if req.voice_id in VOICES else "af_heart"
    speed = min(max(req.speed, 0.5), 2.0)

    cache_path = _cache_path(text, voice_id, speed)
    cached = os.path.exists(cache_path)

    t0 = time.time()
    if cached:
        audio, sr = sf.read(cache_path, dtype="float32")
        chunks = [_Chunk(text, audio)]
    else:
        chunks = _generate(text, voice_id, speed)

    # Concatenate chunk audio; allocate word timings per chunk proportionally.
    offset_ms = 0.0
    timings: List[dict] = []
    import numpy as np
    parts = []
    for ch in chunks:
        dur_ms = len(ch.audio) / SAMPLE_RATE * 1000.0
        timings.extend(_word_timings(ch.text, dur_ms, offset_ms))
        offset_ms += dur_ms
        parts.append(ch.audio)
    audio = np.concatenate(parts) if len(parts) > 1 else parts[0]
    duration_ms = int(len(audio) / SAMPLE_RATE * 1000.0)

    if not cached:
        try:
            os.makedirs(CACHE_DIR, exist_ok=True)
            sf.write(cache_path, audio, SAMPLE_RATE, subtype="PCM_16")
        except OSError as exc:
            log.warning("cache write failed (%s): %s", cache_path, exc)

    wav_bytes = _to_wav_bytes(audio)
    log.info("synth voice=%s chars=%d %s %.2fs -> %dms",
             voice_id, len(text), "CACHE" if cached else "GEN", time.time() - t0, duration_ms)

    return {
        "audio_base64": base64.b64encode(wav_bytes).decode("ascii"),
        "duration_ms": duration_ms,
        "word_timings": timings,
        "voice_id": voice_id,
        "sample_rate": SAMPLE_RATE,
        "cached": cached,
    }


class _Chunk:
    __slots__ = ("text", "audio")

    def __init__(self, text: str, audio) -> None:
        self.text = text
        self.audio = audio


def _generate(text: str, voice_id: str, speed: float) -> List[_Chunk]:
    """Run Kokoro. Serialized by a lock — one CPU generation at a time."""
    with _pipeline_lock:
        pipeline = _get_pipeline()
        chunks: List[_Chunk] = []
        for gs, _ps, audio in pipeline(text, voice=voice_id, speed=speed):
            if audio is not None and len(audio) > 0:
                chunks.append(_Chunk(str(gs or text), audio))
    if not chunks:
        raise HTTPException(status_code=500, detail="Kokoro produced no audio")
    return chunks


def _cache_path(text: str, voice_id: str, speed: float) -> str:
    key = hashlib.sha256(f"{text}|{voice_id}|{speed:.2f}".encode("utf-8")).hexdigest()
    return os.path.join(CACHE_DIR, f"{voice_id}_{key}.wav")


def _word_timings(text: str, duration_ms: float, offset_ms: float) -> List[dict]:
    """Approximate word boundaries: proportional allocation weighted by word length."""
    words = [w for w in text.split() if w]
    if not words or duration_ms <= 0:
        return []
    weights = [max(len(w), 1) + 1 for w in words]  # +1 for the trailing space/pause
    total = float(sum(weights))
    out: List[dict] = []
    t = offset_ms
    for w, wt in zip(words, weights):
        span = duration_ms * (wt / total)
        out.append({"word": w, "start_ms": int(round(t)), "end_ms": int(round(t + span))})
        t += span
    out[-1]["end_ms"] = int(round(offset_ms + duration_ms))
    return out


def _to_wav_bytes(audio) -> bytes:
    buf = io.BytesIO()
    sf.write(buf, audio, SAMPLE_RATE, format="WAV", subtype="PCM_16")
    return buf.getvalue()
