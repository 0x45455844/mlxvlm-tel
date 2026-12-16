#!/usr/bin/env python3
"""tel_schema.py — the common telemetry spine, and this engine's map onto it.

The spine is the small set of numbers every engine in the family is asked to
report: decode and prefill rates, TTFT, prefix-cache hits and reused tokens,
memory now and its ceiling, queue depth, lifetime request counts, lifetime
decode tokens, and draft/accepted draft tokens. This file states, per field,
where THIS engine's value comes from — a path into its own surface, a
derivation, or ABSENT with the reason the surface cannot answer. A gap is a
fact about the surface, recorded here; it is never a request to the engine.

One engine per file: `ENGINES` has exactly one key, and this file reads nothing
outside its own repo.

Surfaces recorded in fixtures/ (the validator's only inputs):
  GET /health   the ready shape (mlx_vlm_health.json) and the pre-load failure
                shape (mlx_vlm_health_failed.json, `--health-fail`: no rates,
                no counters, `model_ready` false forever)
  GET /metrics  the JSON snapshot the server answers once the load gate opens
                (mlx_vlm_metrics.json): `latest` for the last request,
                `summary` for lifetime counts, `server` for the served window
  Recorded by running tests/fake_engine.py on a free port and dumping the two
  doors; the failure shape by the same route with --health-fail. Re-record the
  same way after a server change — the fixtures are the contract, so a stale
  recording hides a moved surface.

Validator: every spine field either resolves on the primary fixture or is
declared ABSENT — and an ABSENT is checked, not trusted: the key names listed
with it are scanned across every recorded fixture, so an engine that grows the
metric turns this gate red instead of quietly widening the gap.
Run: python3 tel_schema.py            (report + exit 0/1; gate: tests/tel-schema.sh)

The dashboard (mlx-vlm-tel) renders this engine's own fields natively; the
spine here is the conformance claim, not the render path. Where the two read
the same number, they read the same key: `latest.decode_tok_s` is the spine's
`decode_tok_s`, and `summary.avg_decode_tok_s` is a lifetime average that the
spine deliberately does NOT accept as "now".
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent

# The spine: (name, unit, meaning).
FIELDS = [
    ("decode_tok_s", "tok/s", "decode throughput now — the in-flight or last request's rate"),
    ("prefill_tok_s", "tok/s", "prefill throughput now"),
    ("ttft_ms", "ms", "time to first token"),
    ("cache_hits", "count", "prefix-cache hits, lifetime"),
    ("cache_reused_tokens", "tokens", "prompt tokens served from cache instead of compute, lifetime"),
    ("memory_current_bytes", "bytes", "engine memory in use now"),
    ("memory_limit_bytes", "bytes", "the engine's memory ceiling"),
    ("queue_waiting", "count", "requests waiting for a slot, now"),
    ("requests_submitted", "count", "requests accepted, lifetime"),
    ("requests_completed", "count", "requests finished, lifetime"),
    ("requests_failed", "count", "requests that died, lifetime"),
    ("decode_tokens_total", "tokens", "decode output tokens, lifetime"),
    ("drafted_tokens", "count", "draft tokens offered, lifetime"),
    ("accepted_draft_tokens", "count", "draft tokens accepted, lifetime"),
]

FIELD_NAMES = [f[0] for f in FIELDS]


# --- specs -------------------------------------------------------------------
# {"path": "a.b.c"}                direct path into the fixture JSON
# {"derive": fn, "src": "what"}    fn(fixture) -> value; src names it for the report
# {"absent": reason, "near": [k]}  not on the surface; k is scanned for (lowercased
#                                  substring of any key) so a grown engine fails here

def _ttft_ms(fixture):
    """The server reports seconds; the spine's unit is milliseconds."""
    seconds = (fixture.get("latest") or {}).get("ttft_s")
    if isinstance(seconds, (int, float)) and not isinstance(seconds, bool):
        return seconds * 1000.0
    return None


ENGINES = {
    "mlx-vlm": {
        "surface": "GET /health + GET /metrics (JSON snapshot)",
        "primary": "fixtures/mlx_vlm_metrics.json",
        "also": ["fixtures/mlx_vlm_health.json", "fixtures/mlx_vlm_health_failed.json"],
        "recorded": "all three: tests/fake_engine.py on a free port, doors dumped "
                    "as served (failure shape via --health-fail)",
        "map": {
            "decode_tok_s": {"path": "latest.decode_tok_s"},
            "prefill_tok_s": {"path": "latest.prefill_tok_s"},
            "ttft_ms": {"derive": _ttft_ms, "src": "latest.ttft_s * 1000"},
            "cache_hits": {"absent": "prefix caching is a switch, not a counter: /health answers "
                                      "apc_enabled and neither door counts hits",
                           "near": ["cache_hit", "hits", "hit_count"]},
            "cache_reused_tokens": {"absent": "no reused/saved token counter on either door",
                                    "near": ["hit_tokens", "reused", "cached_tokens"]},
            "memory_current_bytes": {"absent": "the only memory reading is latest.peak_memory_gb, "
                                               "a peak over the last request, not a current value",
                                     "near": ["memory_current", "memory_bytes", "allocated", "rss"]},
            "memory_limit_bytes": {"absent": "the server states no memory ceiling",
                                   "near": ["memory_limit", "limit_bytes", "budget", "working_set"]},
            "queue_waiting": {"absent": "summary.in_flight counts occupied slots; nothing on this "
                                        "surface reports a waiting queue",
                              "near": ["queue", "queued", "waiting"]},
            "requests_submitted": {"path": "summary.requests_started"},
            "requests_completed": {"path": "summary.requests_completed"},
            "requests_failed": {"path": "summary.requests_failed"},
            "decode_tokens_total": {"path": "summary.generated_tokens_total"},
            "drafted_tokens": {"absent": "no draft/speculative counters on either door",
                               "near": ["draft", "speculat", "drafted"]},
            "accepted_draft_tokens": {"absent": "no acceptance counters on either door",
                                      "near": ["accepted", "acceptance"]},
        },
    },
}


# --- validation --------------------------------------------------------------

def _walk_keys(node, out):
    if isinstance(node, dict):
        for key, value in node.items():
            out.add(key.lower())
            _walk_keys(value, out)
    elif isinstance(node, list):
        for item in node:
            _walk_keys(item, out)
    return out


def _resolve(fixture, spec):
    """Returns (value, description) or raises LookupError."""
    if "path" in spec:
        node = fixture
        for part in spec["path"].split("."):
            if not isinstance(node, dict) or part not in node:
                raise LookupError(spec["path"])
            node = node[part]
        return node, spec["path"]
    if "derive" in spec:
        value = spec["derive"](fixture)
        if value is None:
            raise LookupError(spec["src"])
        return value, spec["src"]
    raise LookupError("malformed spec")


def check(engine: str, root: Path = HERE) -> list[str]:
    """Findings for one engine: a field with no mapping, a mapped field whose
    source is gone, or an ABSENT whose near-keys the engine now serves."""
    findings = []
    config = ENGINES[engine]
    fixtures = {}
    for rel in [config["primary"], *config["also"]]:
        path = root / rel
        if not path.exists():
            findings.append(f"{engine}: fixture missing: {rel}")
            return findings
        if rel.endswith(".txt"):
            continue  # companion surface, not parsed as JSON
        fixtures[rel] = json.loads(path.read_text())

    keys = set()
    for fixture in fixtures.values():
        _walk_keys(fixture, keys)

    for name in FIELD_NAMES:
        spec = config["map"].get(name)
        if spec is None:
            findings.append(f"{engine}.{name}: no mapping at all")
            continue
        if "absent" in spec:
            for near in spec["near"]:
                hit = next((k for k in keys if near in k), None)
                if hit:
                    findings.append(
                        f"{engine}.{name}: stale ABSENT — the surface now shows key {hit!r}; "
                        f"move the field off ABSENT")
            continue
        try:
            _resolve(fixtures[config["primary"]], spec)
        except LookupError as error:
            findings.append(f"{engine}.{name}: does not resolve on {config['primary']} ({error})")
    return findings


def main(argv: list[str]) -> int:
    engines = argv[1:] or list(ENGINES)
    bad = 0
    for engine in engines:
        config = ENGINES[engine]
        print(f"== {engine} — {config['surface']}")
        print(f"   recorded: {config['recorded']}")
        for name, unit, meaning in FIELDS:
            spec = config["map"].get(name, {})
            if "absent" in spec:
                source = f"ABSENT — {spec['absent']}"
            elif "path" in spec:
                source = spec["path"]
            else:
                source = spec.get("src", "?")
            print(f"   {name:<22} [{unit:<7}] {source}")
        findings = check(engine)
        for finding in findings:
            print(f"   FINDING: {finding}", file=sys.stderr)
        bad += len(findings)
        print(f"   -> {'OK' if not findings else f'{len(findings)} finding(s)'}")
    print("validator green" if not bad else f"validator RED ({bad} finding(s))")
    return 0 if not bad else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
