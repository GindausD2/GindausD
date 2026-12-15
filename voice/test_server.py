import concurrent.futures
import json
import socket
import threading
import time
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen

import uvicorn
from server import create_app


class ControlledVoice:
    def __init__(self):
        self.started = threading.Event()
        self.closed = threading.Event()

    def chunks(self, text):
        if text != "hold":
            yield text.encode().ljust(32, b"\0")
            return
        self.started.set()
        try:
            for _ in range(500):
                yield bytes(3840)
                time.sleep(0.015)
        finally:
            self.closed.set()


class WorkerTests(unittest.TestCase):
    def setUp(self):
        self.engine = ControlledVoice()
        self.key = "test-only-" * 4
        app = create_app(lambda: self.engine, self.key, capacity=2)
        sock = socket.socket()
        sock.bind(("127.0.0.1", 0))
        self.url = f"http://127.0.0.1:{sock.getsockname()[1]}/v1/speech"
        self.server = uvicorn.Server(uvicorn.Config(app, access_log=False, log_level="critical"))
        self.thread = threading.Thread(target=self.server.run, kwargs={"sockets": [sock]})
        self.thread.start()
        for _ in range(100):
            if self.server.started:
                break
            time.sleep(0.02)
        self.assertTrue(self.server.started)
        self.addCleanup(self.shutdown)

    def shutdown(self):
        self.server.should_exit = True
        self.thread.join(timeout=5)
        self.assertFalse(self.thread.is_alive())

    def request(self, body, key=None):
        return urlopen(Request(self.url, data=json.dumps(body).encode(), headers={
            "Content-Type": "application/json", "Authorization": "Bearer " + (key or self.key),
        }), timeout=6)

    def test_authentication_and_fixed_voice(self):
        for body, key, status in [({"text":"Hi"}, "incorrect", 401), ({"text":" "}, None, 400),
                                   ({"text":"Hi", "ref_audio":"elsewhere"}, None, 400),
                                   ({"text":"x"*9000}, None, 413)]:
            with self.assertRaises(HTTPError) as error:
                self.request(body, key)
            self.assertEqual(error.exception.code, status)
            error.exception.close()
        with self.request({"text":"Hello"}) as result:
            self.assertEqual(result.headers["X-Max-Audio-Format"], "s16le;rate=24000;channels=1")
            self.assertEqual(result.headers["Cache-Control"], "no-store")
            self.assertEqual(result.read().rstrip(b"\0"), b"Hello")

    def test_concurrent_clients_queue_and_cancel_independently(self):
        def waiting():
            with self.request({"text":"second"}) as response:
                return response.read().rstrip(b"\0")
        with concurrent.futures.ThreadPoolExecutor(1) as pool:
            with self.request({"text":"hold"}) as first:
                self.assertEqual(len(first.read(16)), 16)
                second = pool.submit(waiting)
                limit = time.monotonic() + 2
                while len(self.server.config.app.state.jobs) < 2 and time.monotonic() < limit:
                    time.sleep(0.01)
                with self.assertRaises(HTTPError) as error:
                    self.request({"text":"third"})
                self.assertEqual(error.exception.code, 429)
                error.exception.close()
            self.assertTrue(self.engine.closed.wait(3))
            self.assertEqual(second.result(timeout=3), b"second")


if __name__ == "__main__":
    unittest.main()
