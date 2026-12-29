"""Hook points for traces, logs and monitors.

Every workflow step, model call, tool call, approval and AWS command goes through span(). A span
always writes one JSON log line when it ends (CloudWatch Logs keeps those). When OpenTelemetry is on
(telemetry.py), each span is also an OpenTelemetry span in the run's trace, with metrics and logs
next to it. Listeners (add_listener) see every span start and end, for monitors.

Never put secrets, keys, or the full text of prompts and answers in a span's attributes.
"""
import contextlib
import json
import sys
import time
import uuid

_listeners = []
_tracer = {}


def add_listener(fn):
    """fn(event: dict) is called when a span starts ("start") and ends ("end")."""
    _listeners.append(fn)


def set_tracer(start, end, log_fn):
    """Called by telemetry.setup(): start(span) -> handle, end(handle, span), log_fn(record)."""
    _tracer.update(start=start, end=end, log=log_fn)


def _emit(event):
    for fn in _listeners:
        try:
            fn(event)
        except Exception as e:  # a broken listener must never break the workflow
            print(json.dumps({"msg": "listener failed", "error": str(e)}), file=sys.stderr)


def _ids():
    if not _tracer:
        return {}
    from . import telemetry
    return telemetry.current_ids()


def log(msg, **fields):
    record = {"ts": round(time.time(), 3), "msg": msg, **fields, **_ids()}
    print(json.dumps(record, default=str), flush=True)
    if _tracer:
        try:
            _tracer["log"](record)
        except Exception as e:
            print(json.dumps({"msg": "otel log failed", "error": str(e)}), file=sys.stderr)


@contextlib.contextmanager
def span(kind, name, **attrs):
    """kind: step, model_call, tool_call, approval or aws. Set more attributes with s["key"] = value."""
    s = {"span_id": uuid.uuid4().hex[:16], "kind": kind, "name": name, **attrs}
    started = time.time()
    handle = None
    if _tracer:
        try:
            handle = _tracer["start"](s)
        except Exception as e:
            print(json.dumps({"msg": "otel span failed", "error": str(e)}), file=sys.stderr)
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
        if handle is not None:
            try:
                _tracer["end"](handle, s)
            except Exception as e:
                print(json.dumps({"msg": "otel span end failed", "error": str(e)}), file=sys.stderr)
