"""mlx_vlm_lib — state, keys, ports, and launch for the mlx-vlm wrapper.

One owner for everything stateful; the CLI entry points (mlx-vlm-ctl /
mlx-vlm-up) are thin. File-backed, no database, no IPC.

State layout:

  ~/Library/Logs/mlxvlm/serve-<port>.log      server output (append)
  ~/Library/Logs/mlxvlm/serve-<port>.pid       engine pid
  ~/Library/Application Support/MlxVlm/api-keys/<port>       per-port key (0600)
  ~/Library/Application Support/MlxVlm/runtime/serve-<port>.lock
                                               the model this port serves
"""
from __future__ import annotations

import json
import os
import re
import secrets
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

DEFAULT_PORT = 8300
DEFAULT_HOST = "127.0.0.1"
STOCK_MODEL = "mlx-community/NVIDIA-Nemotron-3.5-Lightning-30B-A3B-OptiQ-4bit"

REPO_DIR = Path(__file__).resolve().parent
LOGS = Path.home() / "Library/Logs/mlxvlm"
SUPPORT = Path.home() / "Library/Application Support/MlxVlm"
KEY_DIR = SUPPORT / "api-keys"
RUNTIME = SUPPORT / "runtime"
TUNE_FILE = Path(os.environ.get("TUNE_FILE", REPO_DIR / "tune.local"))
MODEL_LIST = Path(os.environ.get("MODEL_LIST", REPO_DIR / "models.list"))

STOP_GRACE = int(os.environ.get("STOP_GRACE", "20"))
WAIT_TIMEOUT = int(os.environ.get("WAIT_TIMEOUT", "900"))

# KV-quant dials: env/tune name -> engine flag. The engine defaults to NO KV
# quantization (full-precision cache); every flag here only matters with
# KV_BITS set. Passed through untouched — the engine validates the values.
KV_KNOBS = [
    ("KV_BITS", "--kv-bits"),
    ("KV_KEY_BITS", "--kv-key-bits"),
    ("KV_VALUE_BITS", "--kv-value-bits"),
    ("KV_KEY_SCHEME", "--kv-key-scheme"),
    ("KV_VALUE_SCHEME", "--kv-value-scheme"),
    ("KV_QUANT_SCHEME", "--kv-quant-scheme"),
    ("KV_GROUP_SIZE", "--kv-group-size"),
    ("QUANTIZED_KV_START", "--quantized-kv-start"),
]


def kv_config() -> dict:
    """The KV dials actually set, as a dict — the launch fingerprint's KV part."""
    return {name: tune_get(name) for name, _ in KV_KNOBS if tune_get(name)}


def kv_flags() -> list:
    """The set KV dials as engine argv."""
    flags = []
    for name, flag in KV_KNOBS:
        value = tune_get(name)
        if value:
            flags += [flag, value]
    return flags
def default_launcher_argv():
    """argv prefix for the engine launcher: the venv's python + shim when a
    repo venv exists (the recommended install), else the shim with any
    python on PATH. The wrapper's tests override by setting MLX_VLM_CMD
    explicitly (a fake engine launcher), never by this path."""
    explicit = os.environ.get("MLX_VLM_CMD")
    if explicit:
        return [explicit]
    venv_python = REPO_DIR / ".venv" / "bin" / "python3"
    shim = REPO_DIR / "mlx-vlm-exec"
    if venv_python.exists():
        return [str(venv_python), str(shim)]
    return [str(shim)]


def port_of(value) -> int:
    try:
        return int(value) if value is not None else DEFAULT_PORT
    except (TypeError, ValueError):
        return DEFAULT_PORT


def host_of() -> str:
    return os.environ.get("HOST", DEFAULT_HOST)


def read_tune() -> dict:
    out = {}
    if not TUNE_FILE.exists():
        return out
    for raw in TUNE_FILE.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$", line)
        if m:
            out[m.group(1)] = m.group(2).strip()
    return out


def tune_get(name) -> str:
    """The ladder: a non-empty export is this run's ask and beats the
    tune.local line; the file fills in what nothing asked."""
    env = os.environ.get(name, "")
    if env:
        return env
    return read_tune().get(name, "")


def parse_size(raw: str, label: str = "CTX") -> int:
    """A context size in the engine's dialect: '500k'/'128K' -> *1024,
    '1M' -> *1048576, bare number = tokens. ValueError on garbage or <= 0."""
    raw = raw.strip()
    m = re.fullmatch(r"(\d+(?:\.\d+)?)\s*([kKmM])?", raw)
    if not m:
        raise ValueError(f"{label} is not a size: {raw!r} (try 128K, 500k, 1M, or raw tokens)")
    mult = {"k": 1024, "m": 1024 * 1024}[m.group(2).lower()] if m.group(2) else 1
    value = int(float(m.group(1)) * mult)
    if value <= 0:
        raise ValueError(f"{label} must be positive: {raw!r}")
    return value


def ctx_tokens():
    """CTX (alias MAX_CONTEXT, env wins over tune.local) as raw tokens.
    None when unset; ValueError on garbage. This is the engine's
    --max-kv-size cap — the shape splash-up gives CTX. The env tier is
    checked across both names before the file tier, so an exported alias
    beats a file line under either spelling."""
    tune = read_tune()
    raw = (os.environ.get("CTX") or os.environ.get("MAX_CONTEXT")
           or tune.get("CTX") or tune.get("MAX_CONTEXT") or "").strip()
    if not raw:
        return None
    return parse_size(raw)


def menu_entries() -> list:
    """models.list (gitignored, per box): `entry | label [| ctx]` per line,
    blank lines and # comments skipped. The optional third column is the
    box's per-model context table: the window this entry is served at, in the
    engine's dialect (192K, 1m). A two-column entry declares no ctx."""
    out = []
    if not MODEL_LIST.exists():
        return out
    for raw in MODEL_LIST.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = [part.strip() for part in line.split("|")]
        if not parts[0]:
            continue
        out.append((parts[0], parts[1] if len(parts) > 1 else "",
                    parts[2] if len(parts) > 2 else ""))
    return out


def read_models_list() -> list:
    return [entry for entry, _label, _ctx in menu_entries()]


def lock_file(port):
    return RUNTIME / f"serve-{port}.lock"


def launch_file(port):
    return RUNTIME / f"serve-{port}.launch"


def write_launch(port, config: dict):
    """Record what `up` launched this port with — /health reports neither the
    KV dials nor which knobs a hand-launched server got, so a running server's
    config can only be known from the launch that started it."""
    launch_file(port).write_text(json.dumps(config, sort_keys=True) + "\n")


def launch_config(mtp, draft_block, max_kv) -> dict:
    """The launch fingerprint — built in ONE place, used for both the
    comparison and the record, so the two cannot drift apart. draft_block is
    normalized here (raw value in, int-spelled out); pass it raw."""
    try:
        block = str(int(draft_block or 3))
    except (TypeError, ValueError):
        block = str(draft_block)
    return {"mtp": bool(mtp), "draft_block": block,
            "ctx": str(max_kv) if max_kv else "", **kv_config()}


def read_launch(port):
    try:
        return json.loads(launch_file(port).read_text())
    except Exception:
        return None


def lock_model(port) -> str:
    try:
        return lock_file(port).read_text().strip().splitlines()[0].strip()
    except Exception:
        return ""


def model_resolve(port):
    if os.environ.get("MODEL"):
        return os.environ["MODEL"], "env"
    locked = lock_model(port)
    if locked:
        return locked, "lock"
    menu = read_models_list()
    if menu:
        return menu[0], "models.list"
    return STOCK_MODEL, "stock"


def model_ctx(model: str) -> str:
    """The ctx column of the models.list entry naming `model` (exact match on
    the entry column), '' when the model is not in the menu or its entry
    declares no ctx."""
    for entry, _label, ctx in menu_entries():
        if entry == model:
            return ctx
    return ""


def resolved_context(model: str):
    """The context window to REQUEST for `model`: explicit CTX wins, then the
    models.list ctx column (the box's per-model table), then nothing — the
    engine's own default. Returns an int or None; ValueError on garbage."""
    ctx = ctx_tokens()
    if ctx:
        return ctx
    column = model_ctx(model)
    if column:
        return parse_size(column, "models.list ctx")
    return None


def api_key(port, mint=True) -> str:
    f = KEY_DIR / str(port)
    if f.exists():
        return f.read_text().strip()
    if not mint:
        raise KeyError(f"no key configured for :{port}")
    KEY_DIR.mkdir(parents=True, exist_ok=True)
    f.write_text(secrets.token_hex(24))
    f.chmod(0o600)
    KEY_DIR.chmod(0o700)
    return f.read_text().strip()


def keys_dir():
    return KEY_DIR


def log_file(port):
    return LOGS / f"serve-{port}.log"


def pid_file(port):
    return LOGS / f"serve-{port}.pid"


def server_process(port):
    try:
        pid = int(pid_file(port).read_text().strip().splitlines()[0])
    except Exception:
        return None
    try:
        os.kill(pid, 0)
        return pid
    except OSError:
        return None


def startup_failure(host, port, key, timeout=5.0):
    """Return the engine's reported pre-load failure detail, or '' if none.

    The engine reports preload_failures on /health once a pre-load attempt has
    failed (e.g. a drafter extraction that finds no MTP tensors). While the
    engine is dead/loading, the /v1/models row stays loaded:false forever —
    without this check the wrapper waits the full timeout."""
    import json
    req = urllib.request.Request(
        f"http://{host}:{port}/health",
        headers={"Authorization": "Bearer " + key},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            payload = json.loads(resp.read())
        failures = payload.get("preload_failures") or {}
        if isinstance(failures, dict) and failures:
            for detail in failures.values():
                if isinstance(detail, dict):
                    return str(detail.get("error") or detail.get("label") or detail)
                return str(detail)
        return ""
    except Exception:
        return ""


def served_model(host, port, key, timeout=5.0):
    """The id of the model this port is actually serving.

    /v1/models answers with EVERY candidate in the HF cache (loaded=false),
    plus the row loaded=true for the one actually in memory. Returning the
    first row (the obvious reading) picks a random unloaded id and the
    verification never succeeds — so prefer the loaded row, fall back to the
    first row for shape-only answers (e.g. bare fake servers)."""
    req = urllib.request.Request(
        f"http://{host}:{port}/v1/models",
        headers={"Authorization": "Bearer " + key},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            data = json.loads(resp.read())
        rows = data.get("data", []) if isinstance(data, dict) else []
        rows = [r for r in rows if isinstance(r, dict) and r.get("id")]
        if any("loaded" in r for r in rows):
            # the engine answers with a loaded flag — only a loaded:true row
            # is a served model; anything else is not ready yet
            loaded = [str(r["id"]) for r in rows if r.get("loaded") is True]
            return loaded[0] if loaded else ""
        # bare shape (no loaded flag): first row, e.g. a shape-only fake
        for row in rows:
            return str(row["id"])
        return ""
    except Exception:
        return ""


def build_argv(port, host, model, key, mtp, draft_block, max_kv=None, kv=None):
    argv = default_launcher_argv() + ["--model", model, "--host", host, "--port", str(port),
            "--api-key", key, "--trust-remote-code"]
    if mtp:
        argv += ["--draft-kind", "mtp", "--draft-block-size", str(draft_block),
                 "--draft-model", model]
    if max_kv:
        argv += ["--max-kv-size", str(max_kv)]
    if kv:
        argv += list(kv)
    return argv


def effective_context(host, port, timeout=5.0):
    """The engine's own effective context limit from /health, or None.
    /health answers with no key — same source the tel dashboard reads."""
    try:
        with urllib.request.urlopen(
                urllib.request.Request(f"http://{host}:{port}/health"),
                timeout=timeout) as resp:
            payload = json.loads(resp.read())
        value = payload.get("effective_context_limit")
        return int(value) if isinstance(value, (int, float)) else None
    except Exception:
        return None


def start_server(port, host, model, key, mtp, draft_block, max_kv=None, kv=None):
    LOGS.mkdir(parents=True, exist_ok=True)
    RUNTIME.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    env["MLX_TRUST_REMOTE_CODE"] = "true"
    # APC is ON by default (the wrapper's deliberate default). This engine
    # enables prefix caching via the APC_ENABLED env var; APC=0 disables.
    if tune_get("APC") != "0":
        env["APC_ENABLED"] = "1"
    log = open(log_file(port), "a")
    proc = subprocess.Popen(
        build_argv(port, host, model, key, mtp, draft_block, max_kv, kv),
        stdout=log, stderr=subprocess.STDOUT,
        start_new_session=True, env=env,
    )
    pid_file(port).write_text(str(proc.pid))
    lock_file(port).write_text(model + "\n")
    write_launch(port, launch_config(mtp, draft_block, max_kv))
    return proc


def wait_for_serving(host, port, expected, key, timeout):
    """Returns the verified model id,
    or 'DEAD' (engine exited during start), or 'FAILED:<detail>'
    (pre-load reported a failure), or '' (timeout)."""
    deadline = time.time() + timeout
    iterations = 0
    while time.time() < deadline:
        served = served_model(host, port, key)
        if served and served == expected:
            return served
        iterations += 1
        if iterations % 5 == 0:
            failure = startup_failure(host, port, key)
            if failure:
                return "FAILED:" + failure
        try:
            pid = int(pid_file(port).read_text().strip().splitlines()[0])
            os.kill(pid, 0)
        except Exception:
            return "DEAD"
        time.sleep(2)
    return ""


def stop_server(port, grace=STOP_GRACE):
    pid = server_process(port)
    if pid is None:
        try:
            pid_file(port).unlink()
            lock_file(port).unlink()
            launch_file(port).unlink()
        except FileNotFoundError:
            pass
        return False
    try:
        os.kill(pid, 15)
    except OSError:
        pass
    deadline = time.time() + grace
    alive = True
    while time.time() < deadline:
        try:
            os.kill(pid, 0)
            time.sleep(0.5)
        except OSError:
            alive = False
            break
    if alive:
        try:
            os.kill(pid, 9)
        except OSError:
            pass
    try:
        pid_file(port).unlink()
    except FileNotFoundError:
        pass
    try:
        launch_file(port).unlink()
    except FileNotFoundError:
        pass
    return True
