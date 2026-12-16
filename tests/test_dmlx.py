"""Tests for first-class local dmlx integration (planner, decider, STT, realtime)."""

from __future__ import annotations

from freefall.audio.stt import LocalWhisper, make_stt
from freefall.cli import _key_vendor
from freefall.config import Config
from freefall.decide import get_decider
from freefall.live import make_backend
from freefall.providers import Message, get_provider


def test_dmlx_default_config_and_keyless():
    cfg = Config()
    assert cfg.base_url("dmlx") == "http://127.0.0.1:8080/v1"
    assert _key_vendor("dmlx:qwen4-35b-a3b-4bit") is None
    assert _key_vendor("dmlx-realtime:qwen4-35b-a3b-4bit") is None
    assert _key_vendor("structured:dmlx:qwen4-35b-a3b-4bit") is None


def test_dmlx_planner_provider_disables_thinking_by_default(monkeypatch):
    monkeypatch.delenv("FREEFALL_DMLX_THINK", raising=False)
    p = get_provider("dmlx:qwen4-35b-a3b-4bit", Config())
    assert p.vendor == "dmlx"
    assert p.name == "dmlx:qwen4-35b-a3b-4bit"
    assert p.base_url == "http://127.0.0.1:8080/v1"
    payload = p.payload([Message("user", "click Search")], images=(), max_tokens=128)
    assert payload["enable_thinking"] is False
    assert payload["reasoning_effort"] == "none"


def test_dmlx_stt_uses_loopback_local_whisper():
    stt = make_stt("dmlx:whisper-large-v3-turbo", Config())
    assert isinstance(stt, LocalWhisper)
    assert stt.name == "dmlx:whisper-large-v3-turbo"
    assert stt.base_url == "http://127.0.0.1:8080/v1"


def test_dmlx_live_backend_uses_local_ws_without_api_key():
    backend = make_backend("dmlx:qwen4-35b-a3b-4bit", Config())
    assert backend.vendor == "dmlx"
    assert backend.url().startswith("ws://127.0.0.1:8080/v1/realtime?")
    assert "model=qwen4-35b-a3b-4bit" in backend.url()


def test_dmlx_realtime_provider_and_structured_decider():
    rt = get_provider("dmlx-realtime:qwen4-35b-a3b-4bit", Config())
    assert rt.vendor == "dmlx-realtime"
    assert rt.base_url == "http://127.0.0.1:8080/v1"

    dec = get_decider("structured:dmlx:qwen4-35b-a3b-4bit", Config())
    assert "dmlx:qwen4-35b-a3b-4bit" in dec.name


def test_dmlx_live_backend_session_update_audio_and_vad():
    from freefall.live.agent import TOOLS

    backend = make_backend("dmlx:qwen4-35b-a3b-4bit", Config(), speak=True)
    upd = backend.session_update("You are Freefall.", TOOLS)
    sess = upd["session"]
    assert sess["output_modalities"] == ["audio"]
    assert sess["audio"]["input"]["turn_detection"]["type"] == "server_vad"
    assert any(t["name"] == "act" for t in sess["tools"])
