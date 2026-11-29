"""Tests for the Edge TTS backend, with the ``edge_tts`` package faked."""

from __future__ import annotations

import asyncio
import io
import sys
import types

import pytest

from openjarvis.speech import _tts_discovery
from openjarvis.speech import edge_tts_backend as mod


def _fake_edge_module(calls: list, payload: bytes = b"MP3DATA") -> types.ModuleType:
    fake = types.ModuleType("edge_tts")

    class Communicate:
        def __init__(self, text, voice, **kwargs):
            calls.append({"text": text, "voice": voice, **kwargs})

        async def stream(self):
            yield {"type": "WordBoundary", "offset": 0}
            yield {"type": "audio", "data": payload[:3]}
            yield {"type": "audio", "data": payload[3:]}

    fake.Communicate = Communicate
    return fake


@pytest.fixture
def fake_edge(monkeypatch):
    calls: list = []
    monkeypatch.setitem(sys.modules, "edge_tts", _fake_edge_module(calls))
    for key in ("HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy"):
        monkeypatch.delenv(key, raising=False)
    return calls


@pytest.mark.parametrize(
    ("speed", "rate"),
    [(1.0, "+0%"), (1.2, "+20%"), (0.8, "-20%"), (5.0, "+100%"), (0.1, "-50%")],
)
def test_rate_from_speed(speed, rate) -> None:
    assert mod._rate_from_speed(speed) == rate


def test_rate_from_bad_speed_is_normal() -> None:
    assert mod._rate_from_speed("fast") == "+0%"


def test_synthesize_collects_audio_chunks(fake_edge) -> None:
    result = mod.EdgeTTSBackend().synthesize("안녕하세요", speed=1.1)
    assert result.audio == b"MP3DATA"
    assert result.format == "mp3"
    assert result.voice_id == mod.DEFAULT_VOICE
    assert fake_edge == [
        {"text": "안녕하세요", "voice": "ko-KR-SunHiNeural", "rate": "+10%"}
    ]


def test_synthesize_honors_voice_and_proxy(fake_edge, monkeypatch) -> None:
    monkeypatch.setenv("HTTPS_PROXY", "http://proxy:3128")
    mod.EdgeTTSBackend().synthesize("hi", voice_id="ko-KR-InJoonNeural")
    assert fake_edge[0]["voice"] == "ko-KR-InJoonNeural"
    assert fake_edge[0]["proxy"] == "http://proxy:3128"


def test_wav_requested_falls_back_to_mp3_when_undecodable(fake_edge) -> None:
    # b"MP3DATA" is not decodable audio, so the backend must not claim WAV.
    result = mod.EdgeTTSBackend().synthesize("hi", output_format="wav")
    assert result.format == "mp3"
    assert result.audio == b"MP3DATA"


def test_wav_requested_is_converted_when_decodable(fake_edge, monkeypatch) -> None:
    monkeypatch.setattr(mod, "_mp3_to_wav", lambda mp3: b"RIFFwav")
    result = mod.EdgeTTSBackend().synthesize("hi", output_format="wav")
    assert (result.format, result.audio) == ("wav", b"RIFFwav")


def test_mp3_to_wav_roundtrip() -> None:
    np = pytest.importorskip("numpy")
    sf = pytest.importorskip("soundfile")
    buf = io.BytesIO()
    sf.write(buf, np.zeros(2400, dtype="float32"), 24000, format="WAV")
    # A WAV input decodes too, which is enough to exercise the conversion path.
    wav = mod._mp3_to_wav(buf.getvalue())
    assert wav is not None and wav[:4] == b"RIFF"


def test_empty_text_rejected(fake_edge) -> None:
    with pytest.raises(ValueError):
        mod.EdgeTTSBackend().synthesize("   ")


def test_no_audio_raises(monkeypatch) -> None:
    calls: list = []
    monkeypatch.setitem(sys.modules, "edge_tts", _fake_edge_module(calls, b""))
    with pytest.raises(RuntimeError, match="no audio"):
        mod.EdgeTTSBackend().synthesize("hi")


def test_synthesize_works_inside_running_loop(fake_edge) -> None:
    async def main():
        return mod.EdgeTTSBackend().synthesize("hi")

    assert asyncio.run(main()).audio == b"MP3DATA"


def test_health_reflects_package_presence(monkeypatch) -> None:
    monkeypatch.setitem(sys.modules, "edge_tts", types.ModuleType("edge_tts"))
    assert mod.EdgeTTSBackend().health() is True
    monkeypatch.setitem(sys.modules, "edge_tts", None)
    assert mod.EdgeTTSBackend().health() is False


def test_not_in_automatic_fallback_order() -> None:
    # Cloud synthesis without an opted-in key must never be picked implicitly.
    assert "edge_tts" not in _tts_discovery.TTS_BACKEND_ORDER
    assert _tts_discovery.default_voice_for("edge_tts") == "ko-KR-SunHiNeural"
