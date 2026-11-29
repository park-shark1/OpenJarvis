"""Edge TTS backend — Microsoft Edge "Read aloud" neural voices.

Free and key-less, with natural voices for languages Kokoro does not cover
(Korean in particular: ``ko-KR-SunHiNeural``, ``ko-KR-InJoonNeural``).

This is a *cloud* backend: the text is sent to Microsoft's speech service.
For that reason it is deliberately absent from the automatic fallback order
in ``_tts_discovery.TTS_BACKEND_ORDER`` and is used only when configured as
``speech.tts_backend = "edge_tts"`` (or requested by name).

Requires the optional ``edge-tts`` package (``uv sync --extra speech-edge``).
"""

from __future__ import annotations

import asyncio
import io
import os
import threading
from typing import Any, List, Optional

from openjarvis.core.registry import TTSRegistry
from openjarvis.speech.tts import TTSBackend, TTSResult

DEFAULT_VOICE = "ko-KR-SunHiNeural"

# A small curated list; ``edge-tts --list-voices`` prints the full catalog.
_KNOWN_VOICES = [
    "ko-KR-SunHiNeural",  # Korean, female
    "ko-KR-InJoonNeural",  # Korean, male
    "ko-KR-HyunsuMultilingualNeural",  # Korean, male, multilingual
    "en-US-AriaNeural",
    "en-US-GuyNeural",
    "ja-JP-NanamiNeural",
]


def _rate_from_speed(speed: float) -> str:
    """Map a playback multiplier (1.0 = normal) to Edge's ``rate`` string."""
    try:
        value = float(speed)
    except (TypeError, ValueError):
        value = 1.0
    # Edge accepts roughly -50%..+100%; clamp so a bad config cannot 400.
    percent = max(-50, min(100, round((value - 1.0) * 100)))
    return f"{percent:+d}%"


def _proxy_from_env() -> Optional[str]:
    """aiohttp ignores proxy env vars by default; honor them explicitly."""
    for key in ("HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy"):
        value = os.environ.get(key, "").strip()
        if value:
            return value
    return None


async def _stream_mp3(text: str, voice: str, rate: str) -> bytes:
    import edge_tts

    kwargs: dict[str, Any] = {"rate": rate}
    proxy = _proxy_from_env()
    if proxy:
        kwargs["proxy"] = proxy
    communicate = edge_tts.Communicate(text, voice, **kwargs)
    chunks: list[bytes] = []
    async for chunk in communicate.stream():
        if chunk.get("type") == "audio" and chunk.get("data"):
            chunks.append(chunk["data"])
    return b"".join(chunks)


def _run_coroutine(coro: Any) -> Any:
    """Run *coro* to completion from sync code, even inside a running loop."""
    try:
        asyncio.get_running_loop()
    except RuntimeError:
        return asyncio.run(coro)

    # Called from async code (e.g. the API server): asyncio.run() would fail
    # in this thread, so run the coroutine on a private loop in a worker.
    box: dict[str, Any] = {}

    def _worker() -> None:
        try:
            box["value"] = asyncio.run(coro)
        except BaseException as exc:  # noqa: BLE001 -- re-raised below
            box["error"] = exc

    thread = threading.Thread(target=_worker, name="edge-tts", daemon=True)
    thread.start()
    thread.join()
    if "error" in box:
        raise box["error"]
    return box.get("value")


def _mp3_to_wav(mp3: bytes) -> Optional[bytes]:
    """Decode MP3 to WAV with soundfile; ``None`` if decoding is unavailable."""
    try:
        import soundfile as sf

        data, sample_rate = sf.read(io.BytesIO(mp3), dtype="float32")
        out = io.BytesIO()
        sf.write(out, data, sample_rate, format="WAV", subtype="PCM_16")
        return out.getvalue()
    except Exception:  # noqa: BLE001 -- fall back to returning MP3
        return None


@TTSRegistry.register("edge_tts")
class EdgeTTSBackend(TTSBackend):
    """Microsoft Edge neural voices — free, no API key, cloud synthesis."""

    backend_id = "edge_tts"

    def synthesize(
        self,
        text: str,
        *,
        voice_id: str = DEFAULT_VOICE,
        speed: float = 1.0,
        output_format: str = "mp3",
    ) -> TTSResult:
        if not text or not text.strip():
            raise ValueError("No text to synthesize")
        voice = voice_id or DEFAULT_VOICE
        mp3 = _run_coroutine(_stream_mp3(text, voice, _rate_from_speed(speed)))
        if not mp3:
            raise RuntimeError(f"Edge TTS returned no audio for voice {voice!r}")

        audio, fmt = mp3, "mp3"
        if output_format == "wav":
            wav = _mp3_to_wav(mp3)
            if wav is not None:
                audio, fmt = wav, "wav"

        return TTSResult(
            audio=audio,
            format=fmt,
            voice_id=voice,
            metadata={"backend": "edge_tts"},
        )

    def available_voices(self) -> List[str]:
        return list(_KNOWN_VOICES)

    def health(self) -> bool:
        try:
            import edge_tts  # noqa: F401
        except ImportError:
            return False
        return True
