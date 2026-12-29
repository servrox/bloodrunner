"""Run an installed Pi against a local synthetic OpenAI-compatible stream."""
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import runpy
import threading
import time
from pathlib import Path

client = runpy.run_path(str(Path(__file__).with_name("client-smoke.py")))
model = client["MODEL"]


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        body = {"data": [{"id": model}]} if self.path == "/v1/models" else {
            "default_generation_settings": {"n_ctx": 32768}}
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert self.path == "/v1/chat/completions" and request["stream"] and request["model"] == model
        assert [tool["function"]["name"] for tool in request["tools"]] == ["ping"]
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def emit(delta, finish=None):
            data = dict(id="fixture", object="chat.completion.chunk", model=model, created=1,
                        choices=[dict(index=0, delta=delta, finish_reason=finish)])
            self.wfile.write(b"data: " + json.dumps(data).encode() + b"\n\n")

        emit({"role": "assistant"})
        message = request["messages"][-1]
        finish = "stop"
        if message["role"] == "tool":
            assert "PONG_7" in str(message)
            emit({"content": "PONG_7"})
        elif "Call ping" in str(message):
            finish = "tool_calls"
            emit({"tool_calls": [{"index": 0, "id": "call_1", "type": "function",
                                  "function": {"name": "ping", "arguments": '{"value":7}'}}]})
        elif "numbers 1 to 200" in str(message):
            emit({"content": "one"})
            time.sleep(2)
            return
        else:
            emit({"content": "BLOODRUNNER_"})
            emit({"content": "OK"})
        emit({}, finish)
        self.wfile.write(b"data: [DONE]\n\n")


with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        url = client["validate_endpoint"](f"http://127.0.0.1:{server.server_port}/v1")
        client["run_client"]("pi", url, 32768)
    finally:
        server.shutdown()
