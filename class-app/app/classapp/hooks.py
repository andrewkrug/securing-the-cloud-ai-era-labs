"""Hook points for traces, logs and monitors.

Every workflow step, model call, tool call, approval and AWS command goes through span(). Today a
span writes one JSON log line when it ends. Build step 3 adds OpenTelemetry by registering a listener
here; no other file has to change.

Never put secrets, keys, or the full text of prompts and answers in a span's attributes.
"""
import contextlib
import json
import sys
import time
import uuid

_listeners = []


def add_listener(fn):
    """fn(event: dict) is called when a span starts ("start") and ends ("end")."""
    _listeners.append(fn)


def _emit(event):
    for fn in _listeners:
        try:
            fn(event)
        except Exception as e:  # a broken listener must never break the workflow
            print(json.dumps({"msg": "listener failed", "error": str(e)}), file=sys.stderr)


def log(msg, **fields):
    print(json.dumps({"ts": round(time.time(), 3), "msg": msg, **fields}, default=str), flush=True)


@contextlib.contextmanager
def span(kind, name, **attrs):
    """kind: step, model_call, tool_call, approval or aws. Set more attributes with s["key"] = value."""
    s = {"span_id": uuid.uuid4().hex[:16], "kind": kind, "name": name, **attrs}
    started = time.time()
    _emit({"phase": "start", **s})
    try:
        yield s
        s.setdefault("status", "ok")
    except Exception as e:
        s["status"] = "error"
        s["error"] = f"{type(e).__name__}: {e}"[:500]
        raise
    finally:
        s["duration_ms"] = round((time.time() - started) * 1000)
        _emit({"phase": "end", **s})
        log("span", **s)
