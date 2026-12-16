"""One explicit turn per WebSocket. Audio chunks are raw mono PCM16LE at 24 kHz."""

import asyncio
import base64
import json
import os
import ssl
from dataclasses import asdict
from urllib.parse import urlencode

import certifi
from websockets.asyncio.client import connect

from ..config import ws_proxy
from .base import ProviderError, StreamTiming
from .openai_responses import image_part


class OpenAIRealtime:
    supports_images = True
    supports_audio_in = True

    def __init__(
        self,
        model="gpt-realtime-2.1",
        *,
        api_key=None,
        base_url="https://api.openai.com/v1",
        vendor="openai-realtime",
    ):
        self.model = model
        self.vendor = vendor
        self.name = f"{vendor}:{model}"
        self.api_key = api_key
        self.base_url = base_url.rstrip("/")

    async def stream(self, messages, *, images=(), tools=(), max_tokens=800, audio=None):
        """Supply a finite async iterable of PCM chunks via audio to stream an utterance."""
        self.timing = StreamTiming()
        if self.base_url.startswith("https://"):
            ws_base = "wss://" + self.base_url[len("https://") :]
        elif self.base_url.startswith("http://"):
            ws_base = "ws://" + self.base_url[len("http://") :]
        else:
            ws_base = self.base_url
        url = ws_base + "/realtime?" + urlencode({"model": self.model})
        is_local = self.vendor == "dmlx-realtime" or ws_base.startswith("ws://")
        key = self.api_key or (os.environ.get("OPENAI_API_KEY") if not is_local else None)
        if not key and not is_local:
            raise KeyError("OPENAI_API_KEY")
        headers = {"Authorization": f"Bearer {key}"} if key else {}
        ssl_ctx = ssl.create_default_context(cafile=certifi.where()) if url.startswith("wss://") else None
        async with connect(
            url,
            ssl=ssl_ctx,
            additional_headers=headers,
            proxy=ws_proxy(url),
        ) as ws:
            self.timing.mark_headers()

            async def send(kind, **fields):
                await ws.send(json.dumps({"type": kind, **fields}))

            session = {
                "type": "realtime",
                "output_modalities": ["text"],
                "max_output_tokens": max_tokens,
                "audio": {
                    "input": {
                        "turn_detection": None,
                        "format": {"type": "audio/pcm", "rate": 24000},
                    }
                },
            }
            if tools:
                session["tools"] = [{"type": "function", **asdict(t)} for t in tools]
            instructions = [m.content for m in messages if m.role in ("system", "developer")]
            if instructions:
                session["instructions"] = "\n".join(instructions)
            await send("session.update", session=session)
            for message in messages:
                if message.role in ("system", "developer"):
                    continue
                kind = "output_text" if message.role == "assistant" else "input_text"
                await send(
                    "conversation.item.create",
                    item={
                        "type": "message",
                        "role": message.role,
                        "content": [{"type": kind, "text": message.content}],
                    },
                )
            for frame in images:
                await send(
                    "conversation.item.create",
                    item={
                        "type": "message",
                        "role": "user",
                        "content": [image_part(frame)],
                    },
                )
            size = 0
            if audio is not None:
                async for chunk in audio:
                    if chunk:
                        size += len(chunk)
                        await send(
                            "input_audio_buffer.append",
                            audio=base64.b64encode(chunk).decode("ascii"),
                        )
            if size:
                await send("input_audio_buffer.commit")
            await send("response.create")
            while True:
                # asyncio.timeout around the read only (never the yield), not
                # wait_for: on Python 3.11 wait_for drops a cancel that lands
                # as a message arrives.
                async with asyncio.timeout(60):
                    raw = await ws.recv()
                event = json.loads(raw)
                if event["type"] in ("response.output_text.delta", "response.text.delta"):
                    self.timing.mark_token()
                    yield event["delta"]
                elif event["type"] == "error":
                    raise ProviderError(f"Realtime error: {event['error'].get('code')}")
                elif event["type"] == "response.done":
                    self.timing.mark_done()
                    status = event["response"]["status"]
                    if status != "completed":
                        raise ProviderError(f"Realtime response: {status}")
                    return


def create(model, config, vendor="openai-realtime"):
    if vendor == "dmlx-realtime":
        return OpenAIRealtime(
            model or "qwen4-35b-a3b-4bit",
            api_key=config.api_key("dmlx"),
            base_url=config.base_url("dmlx") or "http://127.0.0.1:8080/v1",
            vendor="dmlx-realtime",
        )
    return OpenAIRealtime(
        model,
        api_key=config.api_key("openai"),
        base_url=config.base_url("openai") or "https://api.openai.com/v1",
        vendor=vendor,
    )
