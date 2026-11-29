"""Channel and memory tools get their backends on the ask / chat paths."""

from __future__ import annotations

import importlib
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

from openjarvis.core.config import JarvisConfig
from openjarvis.tools.channel_tools import ChannelSendTool
from openjarvis.tools.storage_tools import MemoryStoreTool
from openjarvis.tools.think import ThinkTool

# ``openjarvis.cli.ask`` is shadowed by the click command of the same name.
ask_mod = importlib.import_module("openjarvis.cli.ask")


def _config(enabled: bool = True, default_channel: str = "telegram"):
    cfg = JarvisConfig()
    cfg.channel.enabled = enabled
    cfg.channel.default_channel = default_channel
    return cfg


def test_no_channel_when_no_channel_tool_requested() -> None:
    with patch("openjarvis.system.builder.SystemBuilder") as sb:
        assert ask_mod._resolve_channel_for_tools(["think"], _config()) is None
        sb.assert_not_called()


def test_no_channel_when_disabled() -> None:
    cfg = _config(enabled=False)
    assert ask_mod._resolve_channel_for_tools(["channel_send"], cfg) is None


def test_no_channel_without_default_channel() -> None:
    cfg = _config(default_channel="")
    assert ask_mod._resolve_channel_for_tools(["channel_send"], cfg) is None


def test_channel_resolved_for_channel_tool() -> None:
    sentinel = object()
    with patch("openjarvis.system.builder.SystemBuilder") as sb:
        sb.return_value._resolve_channel.return_value = sentinel
        got = ask_mod._resolve_channel_for_tools([" channel_send "], _config())
    assert got is sentinel


def test_channel_resolution_failure_returns_none() -> None:
    with patch("openjarvis.system.builder.SystemBuilder", side_effect=RuntimeError):
        assert ask_mod._resolve_channel_for_tools(["channel_send"], _config()) is None


def test_inject_runtime_deps_fills_missing_backends() -> None:
    send = ChannelSendTool()
    store = MemoryStoreTool()
    think = ThinkTool()
    channel, backend = object(), MagicMock()
    with (
        patch.object(ask_mod, "_get_memory_backend", return_value=backend),
        patch.object(ask_mod, "_resolve_channel_for_tools", return_value=channel),
    ):
        ask_mod._inject_runtime_deps([send, store, think], SimpleNamespace())
    assert send._channel is channel
    assert store._backend is backend


def test_inject_runtime_deps_keeps_existing_backends() -> None:
    existing = object()
    send = ChannelSendTool(channel=existing)
    with (
        patch.object(ask_mod, "_get_memory_backend", return_value=None),
        patch.object(ask_mod, "_resolve_channel_for_tools", return_value=object()),
    ):
        ask_mod._inject_runtime_deps([send], SimpleNamespace())
    assert send._channel is existing
