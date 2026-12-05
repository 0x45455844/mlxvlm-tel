#!/usr/bin/env python3
"""tests/fake_engine.py — an mlx-vlm-shaped server for the test suite.

The shape that matters (mirrors the real server, verified by the wrapper):

  GET /health     200 with NO key. It answers for whoever holds the port —
                  it says nothing about which weights are behind it.
  GET /v1/models  401 unless the bearer is --key; otherwise a row whose id is
                  --model. This is the only route that names the weights.
  GET /metrics    200 unless the bearer is --key; otherwise a small prometheus
                  text body (the dashboard renders from these fields).

Flags:
  --port P --key K --model M
  --gate FILE     /v1/models AND /metrics answer 503 until FILE exists (the
                  "still loading" window); /health stays 200 — the two
                  questions have two different answers, which is the bug the
                  wrapper is shaped to survive
  --models WHAT   what /v1/models answers with the right key:
                  "200"          (default) one row with id == --model
                  "multi"        multiple rows, one loaded:true == --model
                  "empty"        {"data": []}          — unanswerable
                  "badrow"       {"data": ["a string"]} — unexpectedly shaped
                  "FOREIGN"      a row whose id is DIFFERENT from --model
                    (use --model for the wrapper's expected id; the fake
                     always answers for --wrongid when WHAT=FOREIGN)
                  "<code>"       an HTTP error code (e.g. 500)
  --signal-log F  install REAL SIGINT/SIGTERM handlers that append
                  "sig <num>" to F and exit — the stop test's proof that a
                  stop signal landed, since a child launched from a NON-
                  INTERACTIVE shell inherits SIGINT as SIG_IGN and would
                  otherwise sit out the whole stop grace window

Usage: python3 fake_engine.py --port 8399 --key K --model owner/repo
"""
import argparse
import json
import os
import signal
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ap = argparse.ArgumentParser()
ap.add_argument("--port", type=int, required=True)
ap.add_argument("--key", default="")
ap.add_argument("--model", default="")
ap.add_argument("--wrongid", default="", help="id answered when WHAT=FOREIGN")
ap.add_argument("--gate", default="")
ap.add_argument("--models", default="200")
ap.add_argument("--health-fail", action="store_true",
                help="report a pre-load failure: /health returns preload_failures, /v1/models stays loaded:false forever")
ap.add_argument("--max-kv-size", type=int, default=None,
                help="like the real engine: cap /health's effective_context_limit at this many tokens")
ap.add_argument("--signal-log", default="")
a = ap.parse_args()
STARTED = time.time()


def ctx_limits():
    """The native and effective context limits — ONE source for both /health
    and /metrics, so the fake's two doors cannot disagree about a cap."""
    native = 1048576
    return native, (min(native, a.max_kv_size) if a.max_kv_size else native)

if a.signal_log:
    def _signed(num, _frame):
        with open(a.signal_log, "a") as fh:
            fh.write(f"sig {num} {time.strftime('%H:%M:%S')}\n")
        os._exit(0)

    for _num in (signal.SIGINT, signal.SIGTERM):
        signal.signal(_num, _signed)


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body, content_type="application/json"):
        if isinstance(body, dict) or isinstance(body, list):
            body = json.dumps(body).encode()
        elif isinstance(body, str):
            body = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            gate_open = not a.gate or os.path.exists(a.gate)
            if not gate_open:
                self._send(503, {"status": "loading"})
                return
            # /health answers with NO key (the real engine's shape — the
            # docstring above and the README's "what up verifies" say so);
            # only /v1/models and /metrics gate on the bearer
            if a.health_fail:
                self._send(200, {
                    "status": "failed",
                    "loaded_model": None,
                    "model_ready": False,
                    "preload_failures": {
                        "text_generation": {
                            "model": a.model,
                            "label": "language model",
                            "error": "No MTP tensors found in fake-checkpoint",
                        }
                    },
                    "model_load_progress": {"stage": "failed", "stage_percent": None},
                    "loaded_adapter": None,
                    "loaded_models": {},
                    "loaded_context_size": None,
                    "configured_context_limit": None,
                    "effective_context_limit": None,
                    "loaded_tool_parser": None,
                    "continuous_batching_enabled": False,
                    "apc_enabled": False,
                })
                return
            native, effective = ctx_limits()
            self._send(200, {
                "status": "healthy",
                "loaded_model": a.model,
                "model_ready": True,
                "loaded_context_size": native,
                "configured_context_limit": a.max_kv_size,
                "effective_context_limit": effective,
                "apc_enabled": False,
            })
            return
        if self.path.startswith("/v1/models") or self.path.startswith("/metrics"):
            gate_open = not a.gate or os.path.exists(a.gate)
            if not gate_open:
                self._send(503, {"error": "loading"})
                return
            if a.key and self.headers.get("Authorization") != "Bearer " + a.key:
                self._send(401, {"error": "invalid api key"})
                return
            if self.path.startswith("/v1/models"):
                if a.health_fail:
                    self._send(200, {"object": "list", "data": [{"id": a.model, "object": "model", "loaded": False}]})
                    return
                if a.models == "200":
                    self._send(200, {"object": "list", "data": [{"id": a.model}]})
                elif a.models == "multi":
                    # shape-faithful to the real server: many unloaded rows,
                    # one loaded row. Wrongid (with --wrongid) makes the loaded
                    # row a DIFFERENT model — the foreign-refusal path.
                    loaded_id = a.wrongid if a.wrongid else a.model
                    rows = [
                        {"id": "unrelated/other-model", "object": "model", "loaded": False},
                        {"id": loaded_id, "object": "model", "loaded": True},
                    ]
                    self._send(200, {"object": "list", "data": rows})
                elif a.models == "empty":
                    self._send(200, {"object": "list", "data": []})
                elif a.models == "badrow":
                    self._send(200, {"object": "list", "data": ["not-a-model-row"]})
                elif a.models == "FOREIGN":
                    self._send(200, {"object": "list", "data": [{"id": a.wrongid or "foreign/model"}]})
                else:
                    try:
                        self._send(int(a.models), {"error": "engine says no"})
                    except ValueError:
                        # not a code, not a keyword: treat as an error code
                        self._send(500, {"error": "engine says no"})
                return
            # /metrics — the real server returns a JSON snapshot + server block
            self._send(200, {
                "latest": {
                    "model": a.model,
                    "prompt_tokens": 1000,
                    "completion_tokens": 500,
                    "total_tokens": 1500,
                    "decode_tok_s": 42.5,
                    "prefill_tok_s": 180.0,
                    "ttft_s": 0.21,
                    "peak_memory_gb": 12.5,
                    "finish_reason": "stop",
                },
                "recent": [],
                "summary": {
                    "uptime_s": 60.0,
                    "requests_started": 4,
                    "requests_completed": 3,
                    "requests_failed": 0,
                    "in_flight": 0,
                    "prompt_tokens_total": 4000,
                    "generated_tokens_total": 1600,
                    "avg_decode_tok_s": 42.5,
                },
                "server": {
                    "loaded_model": a.model,
                    "model_ready": True,
                    "loaded_context_size": ctx_limits()[0],
                    "effective_context_limit": ctx_limits()[1],
                },
            })
            return
        self._send(404, {"error": "no route"})

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", a.port), Handler)
    server.serve_forever()
