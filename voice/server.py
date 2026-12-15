"""Private MLX inference worker. The Max gateway authenticates and meters each user."""

import asyncio
import concurrent.futures
from contextlib import asynccontextmanager
import hmac
import json
import os
import threading
import time

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import StreamingResponse

FORMAT = "s16le;rate=24000;channels=1"
END = object()
FAILED = object()


class VoiceStream(StreamingResponse):
    def __init__(self, body, stop):
        super().__init__(body, media_type="audio/pcm", headers={
            "X-Max-Audio-Format": FORMAT, "Cache-Control": "no-store", "X-Accel-Buffering": "no",
        })
        self.stop = stop

    async def __call__(self, scope, receive, send):
        try:
            await super().__call__(scope, receive, send)
        finally:
            self.stop()


def load_voice():
    from engine import SignatureVoice

    return SignatureVoice(os.environ["MAX_QWEN_MODEL"])


def create_app(engine_factory=None, token=None, capacity=4):
    @asynccontextmanager
    async def lifespan(app):
        key = token if token is not None else os.environ["MAX_QWEN_WORKER_TOKEN"]
        if len(key.encode()) < 32:
            raise ValueError("Set a private worker token of at least 32 bytes")
        app.state.authorization = ("Bearer " + key).encode()
        pool = concurrent.futures.ThreadPoolExecutor(max_workers=1, thread_name_prefix="max-voice")
        app.state.executor = pool
        try:
            factory = engine_factory or load_voice
            app.state.engine = await asyncio.get_running_loop().run_in_executor(pool, factory)
            app.state.jobs = set()
            yield
        finally:
            for event in getattr(app.state, "jobs", ()):
                event.set()
            await asyncio.to_thread(pool.shutdown, wait=True, cancel_futures=True)

    app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)

    @app.post("/v1/speech")
    async def speech(request: Request):
        supplied = request.headers.get("authorization", "").encode()
        if not hmac.compare_digest(supplied, app.state.authorization):
            raise HTTPException(401, "Unauthorized")
        if request.headers.get("content-type", "").split(";")[0] != "application/json":
            raise HTTPException(415, "Use JSON")
        raw = bytearray()
        async for chunk in request.stream():
            if len(raw) + len(chunk) > 8192:
                raise HTTPException(413, "Request too large")
            raw.extend(chunk)
        try:
            data = json.loads(raw)
            if not isinstance(data, dict) or set(data) != {"text"}:
                raise ValueError()
            text = data["text"]
            if not isinstance(text, str) or not text.strip() or len(text) > 1000:
                raise ValueError()
        except (ValueError, UnicodeError):
            raise HTTPException(400, "Expected up to 1,000 characters") from None
        if len(app.state.jobs) >= capacity:
            raise HTTPException(429, "Voice is busy", headers={"Retry-After": "2"})

        # All model calls stay on one thread. Concurrent callers have independent
        # bounded queues, and disconnecting one caller never stops another.
        loop = asyncio.get_running_loop()
        output = asyncio.Queue(maxsize=4)
        cancelled = threading.Event()
        deadline = time.monotonic() + 120
        app.state.jobs.add(cancelled)

        def offer(item):
            write = asyncio.run_coroutine_threadsafe(output.put(item), loop)
            while not cancelled.is_set() and time.monotonic() < deadline:
                try:
                    write.result(timeout=0.1)
                    return True
                except concurrent.futures.TimeoutError:
                    continue
            write.cancel()
            return False

        def run():
            if cancelled.is_set() or time.monotonic() >= deadline:
                return
            chunks = app.state.engine.chunks(text)
            try:
                for pcm in chunks:
                    if cancelled.is_set() or not offer(pcm):
                        return
                offer(END)
            except Exception:
                offer(FAILED)
            finally:
                chunks.close()

        future = app.state.executor.submit(run)
        future.add_done_callback(lambda _: loop.call_soon_threadsafe(app.state.jobs.discard, cancelled))

        def stop():
            cancelled.set()
            future.cancel()

        async def next_item(before_headers=False):
            while time.monotonic() < deadline:
                try:
                    return await asyncio.wait_for(output.get(), timeout=0.25)
                except asyncio.TimeoutError:
                    if before_headers and await request.is_disconnected():
                        raise HTTPException(499, "Playback stopped")
            raise HTTPException(504, "Voice timed out")

        try:
            first = await next_item(before_headers=True)
            if first is END or first is FAILED:
                raise HTTPException(503, "Voice unavailable")
        except BaseException:
            stop()
            raise

        async def body():
            yield first
            while True:
                chunk = await next_item()
                if chunk is END:
                    return
                if chunk is FAILED:
                    # Terminate the transfer as incomplete. A normal HTTP EOF means success.
                    raise RuntimeError("Voice stream interrupted")
                yield chunk

        return VoiceStream(body(), stop)

    return app


app = create_app()
