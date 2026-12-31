<!-- budget: ≤ 160 lines / 8 KB — read whole by whoever adopts this on a box. At 140 / 7.9 KB → ok.
     Check: ~/.pi/scripts/doc-budget -->

# mlxvlm-tel

The mlx-vlm + pi toolchain for Apple silicon: the Neywa-Labs/mlx-vlm engine (the fork
with native `nemotron_h` + MTP support), managed by two small scripts and a
telemetry dashboard, wired into pi.

Built to serve the Nemotron 3.5 family — e.g. the 30B-A3B Lightning checkpoint
(`mlx-community/NVIDIA-Nemotron-3.5-Lightning-30B-A3B-OptiQ-4bit`, 22.8 GB, mixed
4/8-bit, MTP preserved in `optiq/mtp.safetensors`) on a 64 GB-class box. Text-only
checkpoint — do not plan around it as a VL model.

**This wrapper is a thin shell layer over `mlx_vlm.server`. It never runs an
engine by itself beyond what `up` does, and it never execs pi without arguments.
Nothing here starts an engine against the real weights on this box without\dykzei's keystroke — real runs are the box owner's call.**

## Install

Python 3.10+ (this box has 3.9 via CLT — check before the first real run), mlx via pip:

```sh
pip install -U mlx-vlm  # or the exact rev the target box runs
```

Then `./setup.sh`: it symlinks every shipped script (the trio plus
`mlx-vlm-exec`) into `$PIBAR_CTL` (default `~/.local/bin`) with `ln -sfn`
and prints the next step. Idempotent — re-run after a `git pull`. Links,
not copies: the scripts resolve their own directory
(`Path(__file__).resolve().parent`) for `mlx_vlm_lib.py`, `tune.local`,
and the `mlx-vlm-exec` shim — a copy would orphan all three.

The scripts are executable and self-contained. State is entirely per-user:

| Path | What |
| --- | --- |
| `~/Library/Logs/mlxvlm/serve-<port>.log` | server output (append) |
| `~/Library/Logs/mlxvlm/serve-<port>.pid` | server pid (removed by `stop`) |
| `~/Library/Application Support/MlxVlm/api-keys/<port>` | per-port API key (`0600`) |
| `~/Library/Application Support/MlxVlm/runtime/serve-<port>.lock` | the model this port serves |
| `~/.pi/agent/models.json` | the `MlxVlm` provider entry — `id` only, sampling untouched |

## Daily use

```sh
mlx-vlm-up                # engine up + verified; prints the pi line, stops
mlx-vlm-up --continue     # ANY argument also execs pi, with your args
mlx-vlm-ctl status        # is the server up? (default port 8300)
mlx-vlm-ctl stop          # graceful: SIGTERM, KILL after $STOP_GRACE (20s)
mlx-vlm-ctl restart       # stop + up (the only safe way to switch models)
mlx-vlm-ctl logs          # tail the serve log
mlx-vlm-ctl key           # print the per-port API key (generates it if missing)
mlx-vlm-ctl key --show    # print the key WITHOUT generating it (exit 1 if absent)
mlx-vlm-ctl tuning        # env + tune.local in effect
mlx-vlm-ctl model         # what `up` would serve and where it comes from
mlx-vlm-tel               # live dashboard
mlx-vlm-tel --once        # single snapshot
mlx-vlm-tel --prometheus  # raw /metrics
python3 tel_schema.py     # the spine: which fields this engine answers, which it cannot
```

## Config

| Var | Default | Meaning |
| --- | --- | --- |
| `MODEL` | — | HF id or local path; unset → lock, else first `models.list`, else the stock default (Lightning OptiQ-4bit) |
| `MODEL_DIR` | — | absolute directory of local weights to serve instead of the Hub copy |
| `PORT` / `MLX_VLM_PORT` | 8300 | server port |
| `HOST` | 127.0.0.1 | bind address |
| `MODEL_LIST` | `<repo>/models.list` | per-box menu (gitignored); one `owner/repo[:variant] \| label [\| ctx]` per line |
| `TUNE_FILE` | `<repo>/tune.local` | per-box values, read after env (a non-empty export wins) |
| `MTP` | 1 | `0` → no draft flags; unset/`1` → `--draft-model $MODEL --draft-kind mtp --draft-block-size $DRAFT_BLOCK_SIZE` (bundled extraction from the same checkpoint) |
| `APC` | 1 | `0` → no prefix caching; unset/`1` → `APC_ENABLED=1` (the engine's prefix-cache flag) |
| `DRAFT_BLOCK_SIZE` | 3 | draft block |
| `KV_BITS` & friends | none | KV-quant dials (`KV_BITS`, `KV_KEY_BITS`, `KV_VALUE_BITS`, `KV_KEY_SCHEME`, `KV_VALUE_SCHEME`, `KV_QUANT_SCHEME`, `KV_GROUP_SIZE`, `QUANTIZED_KV_START`) → engine flags, passed untouched. The engine defaults to NO KV quantization (full-precision cache); integer `KV_BITS` → uniform, fractional (e.g. `3.5`) → TurboQuant. A dial changed while the server runs restarts it |
| `CTX` / `MAX_CONTEXT` | — | context cap, e.g. `500k` (`k`/`m` suffix or raw tokens): the engine's `--max-kv-size`. Unset, the answering `models.list` entry's `ctx` column, else the engine's own default; a live server at another limit is restarted |
| `STOP_GRACE` | 20 | seconds of SIGTERM before KILL |
| `WAIT_TIMEOUT` | 900 | seconds `up` waits for the model to answer |
| `MLX_VLM_CMD` | `mlx-vlm-exec` (the repo's shim, run by the repo venv's python when present) | engine launch override — tests only, a fake launcher |
| `PI_PROVIDER_NAME` | `MlxVlm` | pi provider entry name |
| `PI_CMD` | `pi` | pi executable (tests only) |

`mlx-vlm-up` writes one models.json row per provider, only its `id` is ever
re-pointed, and the key is a reference (`!…/mlx-vlm-ctl key --show <port>`),
never a copy. Sampling stays hand-authored in models.json — this wrapper never
writes `samplingParams`.

## What `up` verifies (and why)

`mlx-vlm-ctl up` treats success as `GET /v1/models`, with the per-port bearer
key, answering for the model this port was told to serve. `/health` answers
with no key for whoever holds the port — it says nothing about which weights
are behind it, so it is never the success signal. A port answering for a
different model is refused, never restarted silently: that is the one dangerous
case. Use `restart` for that — the only safe way to switch models.

## Model menu (`models.list`, gitignored)

```
# owner/repo[:variant] | label [| ctx]
mlx-community/NVIDIA-Nemotron-3.5-Lightning-30B-A3B-OptiQ-4bit | Lightning 30B-A3B (MTP head) | 1024K
```

First entry is the default. Anything else may be pasted under `MODEL=`. The
optional `ctx` column is this box's per-model context table — the window served
at, in the engine's dialect (`192K`, `1m`). Precedence: `CTX`, then this
column, then the engine's own default.

## Tests

Fake engine (`tests/fake_engine.py`) — a real server on a real port that answers
`/health`, `/v1/models` and `/metrics` over HTTP, with the loading window and
the foreign-model refusal modeled exactly. Suite: `npm test` — a `tests/_*.sh`
file is a sourced library, not a suite. Nothing in the suite touches the real
engine, the real key store, `~/Library` or `~/.pi/agent/models.json`.

`tests/tel-schema.sh` needs no port: `fixtures/` holds the recorded doors
(`/health` ready and in pre-load failure, `/metrics`), and the validator
resolves every spine field against them — or proves a field ABSENT by scanning
the recordings for the keys that would replace it. Re-record by running
`tests/fake_engine.py` on a free port and dumping the doors into `fixtures/`.

## Honest caveats

- Text-only checkpoint — do not plan around it as a VL model.
- Text-only loading needs `strict=False`, which the server CLI does not expose
  (issue #1958; see `mlx-vlm-exec` for the shim the wrapper defaults to). The
  wrapper defaults MTP on; the first real run is dykzei's verification.
- MTP is on by default. Watch it in the serve log — `Loading speculative drafter`
  then `Drafter ready; speculative decoding enabled.` — and per-request in the
  response `timings` (`draft_kind`/`draft_rounds`/`draft_n`/`draft_n_accepted`).
  The bundled loader extracts the head from `mtp.safetensors` in the checkpoint;
  the OptiQ-4bit ships it at `optiq/mtp.safetensors`, which is NOT that layout —
  so whether the drafter actually loads is the first run's question, not
  assumed. The honest fallback is `MTP=0`.
- The context request resolves down: `CTX`, then the `models.list` `ctx`
  column, then the engine's own default. The row-write lands the window the
  engine actually serves, so the compaction threshold never disagrees with the
  engine's cap. `CTX=500k` is the everyday answer to KV-growth OOM.
- Do not commit weights, API keys, or `tune.local`/`models.list`.
